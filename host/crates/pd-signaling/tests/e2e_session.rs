use std::sync::Arc;
use std::time::Duration;

use pd_protocol::auth::{
    random_nonce_b64, sha256_hex, verify_auth_host, verify_sdp_envelope, PROTOCOL_VERSION,
};
use pd_protocol::{DeviceIdentity, ReplayGuard, SignalingMessage};
use pd_signaling::framing::{read_msg, write_msg};
use pd_signaling::{build_ephemeral_tls, run_signaling_listener, SignalingState};
use pd_system::PeerStore;
use pd_webrtc::extract_dtls_fingerprint;
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{DigitallySignedStruct, SignatureScheme};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{Mutex, RwLock};
use tokio_rustls::TlsConnector;
use uuid::Uuid;
use webrtc::api::interceptor_registry::register_default_interceptors;
use webrtc::api::media_engine::MediaEngine;
use webrtc::api::APIBuilder;
use webrtc::data_channel::data_channel_init::RTCDataChannelInit;
use webrtc::ice_transport::ice_candidate::RTCIceCandidateInit;
use webrtc::interceptor::registry::Registry;
use webrtc::peer_connection::configuration::RTCConfiguration;
use webrtc::peer_connection::sdp::session_description::RTCSessionDescription;
use webrtc::rtp_transceiver::rtp_codec::RTPCodecType;
use webrtc::rtp_transceiver::rtp_transceiver_direction::RTCRtpTransceiverDirection;
use webrtc::rtp_transceiver::RTCRtpTransceiverInit;

#[derive(Debug)]
struct CaptureFingerprintVerifier {
    seen_fp: Arc<Mutex<Option<String>>>,
}

impl ServerCertVerifier for CaptureFingerprintVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        let fp = sha256_hex(end_entity.as_ref());
        if let Ok(mut g) = self.seen_fp.try_lock() {
            *g = Some(fp);
        }
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        _message: &[u8],
        _cert: &CertificateDer<'_>,
        _dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        Ok(HandshakeSignatureValid::assertion())
    }

    fn verify_tls13_signature(
        &self,
        _message: &[u8],
        _cert: &CertificateDer<'_>,
        _dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        Ok(HandshakeSignatureValid::assertion())
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        vec![
            SignatureScheme::ECDSA_NISTP256_SHA256,
            SignatureScheme::ED25519,
            SignatureScheme::RSA_PSS_SHA256,
        ]
    }
}

async fn connect_tls(
    addr: std::net::SocketAddr,
) -> (
    tokio_rustls::client::TlsStream<TcpStream>,
    String,
) {
    let seen_fp = Arc::new(Mutex::new(None));
    let verifier = Arc::new(CaptureFingerprintVerifier {
        seen_fp: Arc::clone(&seen_fp),
    });
    let cfg = rustls::ClientConfig::builder()
        .dangerous()
        .with_custom_certificate_verifier(verifier)
        .with_no_client_auth();
    let connector = TlsConnector::from(Arc::new(cfg));
    let tcp = TcpStream::connect(addr).await.unwrap();
    let sni = ServerName::try_from("pocketdesk.local").unwrap();
    let tls = connector.connect(sni, tcp).await.unwrap();
    let fp = seen_fp.lock().await.clone().unwrap();
    (tls, fp)
}

#[tokio::test]
async fn e2e_unpaired_rejection_pairing_auth_and_webrtc_stream() {
    let temp_dir = std::env::temp_dir().join(format!("pd_e2e_{}", Uuid::new_v4()));
    let store = PeerStore::open(&temp_dir).unwrap();
    let host_identity = store.load_or_create_identity("E2E-Host").unwrap();

    let state = SignalingState {
        identity: host_identity.clone(),
        store: store.clone(),
        pair_token: Arc::new(RwLock::new(None)),
        replay_guard: Arc::new(Mutex::new(ReplayGuard::default())),
        headless_proxy_only: false,
    };
    let active_tok = state.rotate_pair_token(300);

    let tls = build_ephemeral_tls().unwrap();
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server_handle = tokio::spawn(run_signaling_listener(listener, tls, state));

    let client_identity = DeviceIdentity::generate("E2E-Android");

    // 1. Unpaired device must be rejected immediately.
    {
        let (mut tls_stream, _) = connect_tls(addr).await;
        write_msg(
            &mut tls_stream,
            &SignalingMessage::AuthHello {
                v: PROTOCOL_VERSION,
                client_id: client_identity.device_id,
                client_nonce: random_nonce_b64(32),
            },
        )
        .await
        .unwrap();
        let resp = read_msg(&mut tls_stream).await.unwrap().unwrap();
        assert!(matches!(resp, SignalingMessage::AuthRejected { .. }));
    }

    // 2. Pair via one-time token over TLS + Ed25519 channel binding.
    {
        let (mut tls_stream, fp) = connect_tls(addr).await;
        let sig = client_identity.sign_pair_request(
            &active_tok.token_b64,
            &fp,
            host_identity.device_id,
        );
        write_msg(
            &mut tls_stream,
            &SignalingMessage::PairRequest {
                v: PROTOCOL_VERSION,
                client_id: client_identity.device_id,
                client_name: client_identity.name.clone(),
                client_pub_b64: client_identity.public_key_b64(),
                pair_token: active_tok.token_b64.clone(),
                signature: sig,
            },
        )
        .await
        .unwrap();
        let resp = read_msg(&mut tls_stream).await.unwrap().unwrap();
        assert!(matches!(
            resp,
            SignalingMessage::PairAck { accepted: true, .. }
        ));
    }

    // 3. Authenticate + negotiate WebRTC + receive H.264 RTP video + open DataChannel.
    let (mut tls_stream, fp) = connect_tls(addr).await;
    let c_nonce = random_nonce_b64(32);
    write_msg(
        &mut tls_stream,
        &SignalingMessage::AuthHello {
            v: PROTOCOL_VERSION,
            client_id: client_identity.device_id,
            client_nonce: c_nonce.clone(),
        },
    )
    .await
    .unwrap();

    let SignalingMessage::AuthChallenge {
        host_nonce,
        signature: host_sig,
        ..
    } = read_msg(&mut tls_stream).await.unwrap().unwrap()
    else {
        panic!("expected auth_challenge");
    };
    verify_auth_host(
        &host_identity.public_key_b64(),
        &c_nonce,
        &host_nonce,
        &fp,
        &host_sig,
    )
    .unwrap();

    let c_sig = client_identity.sign_auth_client(&c_nonce, &host_nonce, &fp);
    write_msg(
        &mut tls_stream,
        &SignalingMessage::AuthVerify { signature: c_sig },
    )
    .await
    .unwrap();
    let ok = read_msg(&mut tls_stream).await.unwrap().unwrap();
    assert!(matches!(ok, SignalingMessage::AuthOk { .. }));

    // Build client PeerConnection
    let mut media_engine = MediaEngine::default();
    media_engine.register_default_codecs().unwrap();
    let registry = register_default_interceptors(Registry::new(), &mut media_engine).unwrap();
    let api = APIBuilder::new()
        .with_media_engine(media_engine)
        .with_interceptor_registry(registry)
        .build();
    let pc = Arc::new(
        api.new_peer_connection(RTCConfiguration::default())
            .await
            .unwrap(),
    );

    let (client_ice_tx, mut client_ice_rx) =
        tokio::sync::mpsc::channel::<(String, Option<String>, Option<u16>)>(32);
    pc.on_ice_candidate(Box::new(move |cand| {
        let tx = client_ice_tx.clone();
        Box::pin(async move {
            if let Some(c) = cand {
                if let Ok(init) = c.to_json() {
                    let _ = tx
                        .send((init.candidate, init.sdp_mid, init.sdp_mline_index))
                        .await;
                }
            }
        })
    }));

    let got_video_track = Arc::new(Mutex::new(false));
    let got_video_flag = Arc::clone(&got_video_track);
    pc.on_track(Box::new(move |_track, _rx, _tr| {
        let flag = Arc::clone(&got_video_flag);
        Box::pin(async move {
            *flag.lock().await = true;
        })
    }));

    let dc_open = Arc::new(Mutex::new(false));
    let dc_open_flag = Arc::clone(&dc_open);
    let dc = pc
        .create_data_channel(
            "input_reliable",
            Some(RTCDataChannelInit {
                ordered: Some(true),
                ..Default::default()
            }),
        )
        .await
        .unwrap();
    dc.on_open(Box::new(move || {
        let flag = Arc::clone(&dc_open_flag);
        Box::pin(async move {
            *flag.lock().await = true;
        })
    }));

    pc.add_transceiver_from_kind(
        RTPCodecType::Video,
        Some(RTCRtpTransceiverInit {
            direction: RTCRtpTransceiverDirection::Recvonly,
            send_encodings: vec![],
        }),
    )
    .await
    .unwrap();

    let offer = pc.create_offer(None).await.unwrap();
    pc.set_local_description(offer.clone()).await.unwrap();
    let offer_fp = extract_dtls_fingerprint(&offer.sdp).unwrap();
    let offer_sig = client_identity.sign_sdp_envelope(&c_nonce, &host_nonce, &offer_fp, &offer.sdp);

    write_msg(
        &mut tls_stream,
        &SignalingMessage::SdpOffer {
            sdp: offer.sdp,
            dtls_fingerprint: offer_fp,
            signature: offer_sig,
        },
    )
    .await
    .unwrap();

    // Receive signed SdpAnswer and exchange ICE candidates safely via split TLS reader.
    let (mut tls_rd, mut tls_wr) = tokio::io::split(tls_stream);
    let (srv_msg_tx, mut srv_msg_rx) = tokio::sync::mpsc::channel(32);
    let srv_reader = tokio::spawn(async move {
        while let Ok(Some(msg)) = read_msg(&mut tls_rd).await {
            if srv_msg_tx.send(msg).await.is_err() {
                break;
            }
        }
    });

    let deadline = tokio::time::Instant::now() + Duration::from_secs(8);
    let mut tick = tokio::time::interval(Duration::from_millis(25));
    while tokio::time::Instant::now() < deadline {
        if *got_video_track.lock().await && *dc_open.lock().await {
            break;
        }
        tokio::select! {
            Some((candidate, sdp_mid, sdp_mline_index)) = client_ice_rx.recv() => {
                write_msg(
                    &mut tls_wr,
                    &SignalingMessage::IceCandidate {
                        candidate,
                        sdp_mid,
                        sdp_mline_index,
                    },
                ).await.unwrap();
            }
            Some(msg) = srv_msg_rx.recv() => {
                match msg {
                    SignalingMessage::SdpAnswer { sdp, dtls_fingerprint, signature } => {
                        verify_sdp_envelope(
                            &host_identity.public_key_b64(),
                            &c_nonce,
                            &host_nonce,
                            &dtls_fingerprint,
                            &sdp,
                            &signature,
                        ).unwrap();
                        let answer = RTCSessionDescription::answer(sdp).unwrap();
                        pc.set_remote_description(answer).await.unwrap();
                    }
                    SignalingMessage::IceCandidate { candidate, sdp_mid, sdp_mline_index } => {
                        let _ = pc.add_ice_candidate(RTCIceCandidateInit {
                            candidate,
                            sdp_mid,
                            sdp_mline_index,
                            username_fragment: None,
                        }).await;
                    }
                    _ => {}
                }
            }
            _ = tick.tick() => {}
        }
    }
    srv_reader.abort();

    assert!(*got_video_track.lock().await, "expected video track over WebRTC (dc_open={:?}, pc_state={:?})", *dc_open.lock().await, pc.connection_state());
    assert!(*dc_open.lock().await, "expected input_reliable DataChannel to open");
    dc.send_text(r#"{"type":"pointer_move","dx":5.0,"dy":-3.0}"#.to_string())
        .await
        .unwrap();

    let _ = pc.close().await;
    server_handle.abort();
    let _ = std::fs::remove_dir_all(&temp_dir);
}

#[tokio::test]
async fn e2e_pair_info_and_six_digit_code_pairing() {
    let temp_dir = std::env::temp_dir().join(format!("pd_e2e_code_{}", Uuid::new_v4()));
    let store = PeerStore::open(&temp_dir).unwrap();
    let host_identity = store.load_or_create_identity("Code-Host").unwrap();

    let state = SignalingState {
        identity: host_identity.clone(),
        store: store.clone(),
        pair_token: Arc::new(RwLock::new(None)),
        replay_guard: Arc::new(Mutex::new(ReplayGuard::default())),
        headless_proxy_only: false,
    };
    let active_tok = state.rotate_pair_token(300);

    let tls = build_ephemeral_tls().unwrap();
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server_handle = tokio::spawn(run_signaling_listener(listener, tls, state));

    // 1. Discover host identity metadata without leaking secret token/code.
    let (mut info_tls, _) = connect_tls(addr).await;
    write_msg(&mut info_tls, &SignalingMessage::PairInfoRequest)
        .await
        .unwrap();
    let info_resp = read_msg(&mut info_tls).await.unwrap().unwrap();
    let (discovered_id, discovered_pub) = match info_resp {
        SignalingMessage::PairInfoResponse {
            host_id,
            ed25519_pub,
            pairing_active,
            host_version,
            ..
        } => {
            assert!(pairing_active);
            assert_eq!(host_version.as_deref(), Some(env!("CARGO_PKG_VERSION")));
            (host_id, ed25519_pub)
        }
        other => panic!("unexpected response: {other:?}"),
    };
    assert_eq!(discovered_id, host_identity.device_id);
    assert_eq!(discovered_pub, host_identity.public_key_b64());

    // 2. Wrong 6-digit code is rejected.
    let client_identity = DeviceIdentity::generate("Desktop-NoCam");
    {
        let (mut bad_tls, fp) = connect_tls(addr).await;
        let wrong_code = if active_tok.short_code == "000000" {
            "111111"
        } else {
            "000000"
        };
        let sig = client_identity.sign_pair_request(wrong_code, &fp, discovered_id);
        write_msg(
            &mut bad_tls,
            &SignalingMessage::PairRequest {
                v: PROTOCOL_VERSION,
                client_id: client_identity.device_id,
                client_name: client_identity.name.clone(),
                client_pub_b64: client_identity.public_key_b64(),
                pair_token: wrong_code.to_string(),
                signature: sig,
            },
        )
        .await
        .unwrap();
        let resp = read_msg(&mut bad_tls).await.unwrap().unwrap();
        assert!(matches!(resp, SignalingMessage::PairRejected { .. }));
    }

    // 3. Correct 6-digit code completes mutual Ed25519 pairing.
    {
        let (mut tls_stream, fp) = connect_tls(addr).await;
        let sig =
            client_identity.sign_pair_request(&active_tok.short_code, &fp, discovered_id);
        write_msg(
            &mut tls_stream,
            &SignalingMessage::PairRequest {
                v: PROTOCOL_VERSION,
                client_id: client_identity.device_id,
                client_name: client_identity.name.clone(),
                client_pub_b64: client_identity.public_key_b64(),
                pair_token: active_tok.short_code.clone(),
                signature: sig,
            },
        )
        .await
        .unwrap();
        let resp = read_msg(&mut tls_stream).await.unwrap().unwrap();
        assert!(matches!(
            resp,
            SignalingMessage::PairAck { accepted: true, .. }
        ));
    }

    server_handle.abort();
    let _ = std::fs::remove_dir_all(&temp_dir);
}
