use pd_protocol::auth::{
    random_nonce_b64, sha256_hex, verify_auth_client, verify_auth_host, verify_pair_request,
    verify_sdp_envelope, verify_wol_request, DeviceIdentity, ReplayGuard, PROTOCOL_VERSION,
};
use pd_protocol::dock::{
    DockEdge, DockItem, DockItemKind, DockLayoutExport, DockProfile, LetterboxConfig, PanelType,
    VideoAlignment,
};
use pd_protocol::messages::{ControlMessage, InputMessage, MouseButtonKind, WakeRequest};
use pd_protocol::pairing::{parse_mac_bytes, HostEndpoints, QrPairingPayload};
use pd_protocol::ProtocolError;
use uuid::Uuid;

#[test]
fn qr_pairing_roundtrip_and_expiry() {
    let host = DeviceIdentity::generate("Workstation");
    let now = 1_700_000_000i64;
    let payload = QrPairingPayload {
        v: PROTOCOL_VERSION,
        host_id: host.device_id,
        name: host.name.clone(),
        ed25519_pub: host.public_key_b64(),
        endpoints: HostEndpoints {
            lan: vec!["192.168.1.50:47989".into()],
            tailscale_ip: Some("100.64.0.12".into()),
            magic_dns: Some("workstation.tailnet.ts.net".into()),
        },
        mac_addrs: vec!["AA:BB:CC:DD:EE:FF".into()],
        pair_token: random_nonce_b64(16),
        exp: now + 300,
    };

    let json = payload.to_qr_json().unwrap();
    let decoded = QrPairingPayload::from_qr_json(&json, now + 10).unwrap();
    assert_eq!(decoded, payload);

    let expired = QrPairingPayload::from_qr_json(&json, now + 301);
    assert!(matches!(expired, Err(ProtocolError::PairingExpired)));
}

#[test]
fn mac_address_parser_handles_formats_and_rejects_bad() {
    assert_eq!(
        parse_mac_bytes("aa:bb:cc:dd:ee:ff").unwrap(),
        [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
    );
    assert_eq!(
        parse_mac_bytes("AA-BB-CC-DD-EE-FF").unwrap(),
        [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
    );
    assert!(matches!(
        parse_mac_bytes("not-a-mac"),
        Err(ProtocolError::InvalidMacAddress(_))
    ));
}

#[test]
fn mutual_auth_and_dtls_binding_succeeds_and_rejects_tamper() {
    let host = DeviceIdentity::generate("HostPC");
    let client = DeviceIdentity::generate("Pixel9");
    let tls_fp = sha256_hex(b"ephemeral-tls-cert-der");
    let pair_token = random_nonce_b64(16);

    // Pairing signature
    let pair_sig = client.sign_pair_request(&pair_token, &tls_fp, host.device_id);
    verify_pair_request(
        &client.public_key_b64(),
        &pair_token,
        &tls_fp,
        host.device_id,
        client.device_id,
        &pair_sig,
    )
    .unwrap();

    // Tampered TLS fingerprint must fail (prevents MITM)
    let mitm_fp = sha256_hex(b"attacker-cert");
    assert!(matches!(
        verify_pair_request(
            &client.public_key_b64(),
            &pair_token,
            &mitm_fp,
            host.device_id,
            client.device_id,
            &pair_sig,
        ),
        Err(ProtocolError::InvalidSignature)
    ));

    // Mutual challenge-response
    let c_nonce = random_nonce_b64(32);
    let h_nonce = random_nonce_b64(32);
    let h_sig = host.sign_auth_host(&c_nonce, &h_nonce, &tls_fp);
    verify_auth_host(&host.public_key_b64(), &c_nonce, &h_nonce, &tls_fp, &h_sig).unwrap();

    let c_sig = client.sign_auth_client(&c_nonce, &h_nonce, &tls_fp);
    verify_auth_client(
        &client.public_key_b64(),
        &c_nonce,
        &h_nonce,
        &tls_fp,
        &c_sig,
    )
    .unwrap();

    // Signed SDP DTLS binding
    let dtls_fp = "sha-256 AA:BB:CC";
    let sdp = "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n";
    let sdp_sig = client.sign_sdp_envelope(&c_nonce, &h_nonce, dtls_fp, sdp);
    verify_sdp_envelope(
        &client.public_key_b64(),
        &c_nonce,
        &h_nonce,
        dtls_fp,
        sdp,
        &sdp_sig,
    )
    .unwrap();
    assert!(matches!(
        verify_sdp_envelope(
            &client.public_key_b64(),
            &c_nonce,
            &h_nonce,
            "sha-256 FF:FF:FF",
            sdp,
            &sdp_sig,
        ),
        Err(ProtocolError::InvalidSignature)
    ));
}

#[test]
fn signed_wol_proxy_request_validates_freshness_and_replay() {
    let client = DeviceIdentity::generate("Phone");
    let target_host_id = Uuid::new_v4();
    let now = 1_700_000_000i64;
    let nonce = random_nonce_b64(16);
    let mac = "AA:BB:CC:DD:EE:FF";
    let bcast = "192.168.1.255";
    let sig = client.sign_wol_request(target_host_id, mac, bcast, now, &nonce);

    let req = WakeRequest {
        v: PROTOCOL_VERSION,
        requester_id: client.device_id,
        target_host_id,
        target_mac: mac.into(),
        broadcast_ip: bcast.into(),
        timestamp: now,
        nonce,
        signature: sig,
    };

    let mut guard = ReplayGuard::default();
    verify_wol_request(&req, &client.public_key_b64(), now + 5, &mut guard).unwrap();

    // Replay with same nonce fails
    assert!(matches!(
        verify_wol_request(&req, &client.public_key_b64(), now + 6, &mut guard),
        Err(ProtocolError::ReplayDetected)
    ));

    // Stale timestamp fails
    let mut fresh_guard = ReplayGuard::default();
    assert!(matches!(
        verify_wol_request(&req, &client.public_key_b64(), now + 120, &mut fresh_guard),
        Err(ProtocolError::StaleTimestamp)
    ));
}

#[test]
fn dock_export_and_wire_messages_roundtrip() {
    let export = DockLayoutExport {
        schema_version: PROTOCOL_VERSION,
        profiles: vec![DockProfile {
            id: "default".into(),
            host_id: None,
            name: "Default".into(),
            edge: DockEdge::Bottom,
            x_fraction: 0.5,
            auto_hide: true,
            items: vec![DockItem {
                id: "copy".into(),
                label: "Copy".into(),
                icon: "content_copy".into(),
                item: DockItemKind::Shortcut {
                    keys: vec!["ControlLeft".into(), "KeyC".into()],
                },
            }],
        }],
        app_rules: vec![],
        letterbox: LetterboxConfig {
            enabled: true,
            alignment: VideoAlignment::TopOrLeft,
            priority_order: vec![
                PanelType::Trackpad,
                PanelType::ScrollStrip,
                PanelType::ShortcutGrid,
                PanelType::MediaVolume,
                PanelType::ZoomSlider,
            ],
            shortcut_grid_items: vec![],
        },
    };

    let json = export.to_json_pretty().unwrap();
    let parsed = DockLayoutExport::from_json(&json).unwrap();
    assert_eq!(parsed, export);

    let input = InputMessage::MouseButton {
        button: MouseButtonKind::Left,
        down: true,
    };
    let input_json = serde_json::to_string(&input).unwrap();
    let input_back: InputMessage = serde_json::from_str(&input_json).unwrap();
    assert_eq!(input_back, input);

    let ctrl = ControlMessage::SetStreamQuality {
        target_fps: 60,
        max_bitrate_kbps: 15_000,
        max_width: Some(1920),
    };
    let ctrl_json = serde_json::to_string(&ctrl).unwrap();
    let ctrl_back: ControlMessage = serde_json::from_str(&ctrl_json).unwrap();
    assert_eq!(ctrl_back, ctrl);

    let app_cmds = ControlMessage::AppCommandsList {
        executable: "Code.exe".into(),
        commands: vec![pd_protocol::AppCommand {
            id: "palette".into(),
            label: "Cmd Palette".into(),
            keys: vec!["ControlLeft".into(), "ShiftLeft".into(), "KeyP".into()],
        }],
    };
    let app_cmds_json = serde_json::to_string(&app_cmds).unwrap();
    let app_cmds_back: ControlMessage = serde_json::from_str(&app_cmds_json).unwrap();
    assert_eq!(app_cmds_back, app_cmds);

    let stats = ControlMessage::StatsReport {
        fps: 60.0,
        bitrate_kbps: 15_000,
        encode_ms: 4.2,
        codec: "H264".into(),
        host_version: Some("0.1.22".into()),
    };
    let stats_json = serde_json::to_string(&stats).unwrap();
    let stats_back: ControlMessage = serde_json::from_str(&stats_json).unwrap();
    assert_eq!(stats_back, stats);
}

#[test]
fn host_version_optional_backwards_compatibility() {
    use pd_protocol::messages::SignalingMessage;

    let legacy_auth_ok = r#"{"type":"auth_ok","host_name":"WinPC","os":"windows"}"#;
    let parsed_auth: SignalingMessage = serde_json::from_str(legacy_auth_ok).unwrap();
    assert!(matches!(
        parsed_auth,
        SignalingMessage::AuthOk {
            host_version: None,
            ..
        }
    ));

    let legacy_pong = r#"{"type":"health_pong","host_id":"00000000-0000-0000-0000-000000000001","name":"Mac","os":"macos","ts_unix_ms":123}"#;
    let parsed_pong: SignalingMessage = serde_json::from_str(legacy_pong).unwrap();
    assert!(matches!(
        parsed_pong,
        SignalingMessage::HealthPong {
            host_version: None,
            ..
        }
    ));

    let legacy_pair_info = r#"{"type":"pair_info_response","v":1,"host_id":"00000000-0000-0000-0000-000000000001","host_name":"Mac","ed25519_pub":"abc","mac_addrs":[],"lan_addrs":[],"tailscale_ip":null,"magic_dns":null,"pairing_active":true}"#;
    let parsed_info: SignalingMessage = serde_json::from_str(legacy_pair_info).unwrap();
    assert!(matches!(
        parsed_info,
        SignalingMessage::PairInfoResponse {
            host_version: None,
            ..
        }
    ));

    let legacy_stats =
        r#"{"type":"stats_report","fps":60.0,"bitrate_kbps":12000,"encode_ms":3.5,"codec":"H264"}"#;
    let parsed_stats: ControlMessage = serde_json::from_str(legacy_stats).unwrap();
    assert!(matches!(
        parsed_stats,
        ControlMessage::StatsReport {
            host_version: None,
            ..
        }
    ));

    let versioned = SignalingMessage::AuthOk {
        host_name: "Mac".into(),
        os: "macos".into(),
        host_version: Some("0.1.22".into()),
    };
    let json = serde_json::to_string(&versioned).unwrap();
    assert!(json.contains("\"host_version\":\"0.1.22\""));
    let roundtrip: SignalingMessage = serde_json::from_str(&json).unwrap();
    assert_eq!(roundtrip, versioned);
}

#[test]
fn replay_guard_enforces_hard_capacity_and_recovers_after_expiry() {
    use pd_protocol::auth::{MAX_REPLAY_ENTRIES, WOL_TIMESTAMP_WINDOW_SECS};

    let mut guard = ReplayGuard::default();
    let base_ts = 1_700_000_000;
    for i in 0..MAX_REPLAY_ENTRIES {
        assert!(guard.check_and_insert(&format!("nonce-{i}"), base_ts));
    }
    assert_eq!(guard.len(), MAX_REPLAY_ENTRIES);

    // Extra distinct nonce inside the same active window is rejected.
    assert!(!guard.check_and_insert("overflow-nonce", base_ts));

    // After the replay window expires, old entries evict and new ones succeed.
    let after_window = base_ts + WOL_TIMESTAMP_WINDOW_SECS * 2 + 1;
    assert!(guard.check_and_insert("fresh-nonce", after_window));
    assert_eq!(guard.len(), 1);
}
