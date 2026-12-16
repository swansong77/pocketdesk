use std::sync::Arc;
use std::time::Duration;

use base64::Engine as _;
use pd_capture::SyntheticCapturer;
use pd_input::RecordingInjector;
use pd_protocol::auth::sha256_hex;
use pd_protocol::{ControlMessage, PowerAction};
use pd_webrtc::HostWebRtcSession;
use tokio::sync::{mpsc, Mutex};
use uuid::Uuid;
use webrtc::api::interceptor_registry::register_default_interceptors;
use webrtc::api::media_engine::MediaEngine;
use webrtc::api::APIBuilder;
use webrtc::data_channel::data_channel_init::RTCDataChannelInit;
use webrtc::data_channel::data_channel_message::DataChannelMessage;
use webrtc::ice_transport::ice_candidate::RTCIceCandidateInit;
use webrtc::interceptor::registry::Registry;
use webrtc::peer_connection::configuration::RTCConfiguration;
use webrtc::peer_connection::sdp::session_description::RTCSessionDescription;
use webrtc::rtp_transceiver::rtp_codec::RTPCodecType;
use webrtc::rtp_transceiver::rtp_transceiver_direction::RTCRtpTransceiverDirection;
use webrtc::rtp_transceiver::RTCRtpTransceiverInit;

#[tokio::test]
async fn e2e_webrtc_video_audio_controls_file_unlock_and_power_gate() {
    let _ = pd_signaling::build_ephemeral_tls();
    let injector = Arc::new(std::sync::Mutex::new(RecordingInjector::default()));
    // Wrap RecordingInjector cleanly via a thin forwarding injector so we can inspect calls.
    struct SharedRecorder(Arc<std::sync::Mutex<RecordingInjector>>);
    impl pd_input::InputInjector for SharedRecorder {
        fn backend_name(&self) -> &'static str {
            "shared-recorder"
        }

        fn inject(&mut self, msg: &pd_protocol::InputMessage) -> Result<(), pd_input::InputError> {
            self.0.lock().unwrap().inject(msg)
        }
    }

    let (host_ice_tx, mut host_ice_rx) = mpsc::channel(32);
    let host_session = HostWebRtcSession::create(
        Box::new(SyntheticCapturer::new(1280, 720)),
        Box::new(SharedRecorder(Arc::clone(&injector))),
        host_ice_tx,
    )
    .await
    .unwrap();

    // Client PeerConnection
    let mut media_engine = MediaEngine::default();
    media_engine.register_default_codecs().unwrap();
    let registry = register_default_interceptors(Registry::new(), &mut media_engine).unwrap();
    let api = APIBuilder::new()
        .with_media_engine(media_engine)
        .with_interceptor_registry(registry)
        .build();
    let client_pc = Arc::new(
        api.new_peer_connection(RTCConfiguration::default())
            .await
            .unwrap(),
    );

    let (client_ice_tx, mut client_ice_rx) = mpsc::channel(32);
    client_pc.on_ice_candidate(Box::new(move |cand| {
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

    let got_video = Arc::new(Mutex::new(false));
    let got_audio = Arc::new(Mutex::new(false));
    let v_flag = Arc::clone(&got_video);
    let a_flag = Arc::clone(&got_audio);
    client_pc.on_track(Box::new(move |track, _rx, _tr| {
        let v = Arc::clone(&v_flag);
        let a = Arc::clone(&a_flag);
        Box::pin(async move {
            match track.kind().to_string().as_str() {
                "video" => *v.lock().await = true,
                "audio" => *a.lock().await = true,
                _ => {}
            }
        })
    }));

    let ctrl_open = Arc::new(Mutex::new(false));
    let ctrl_open_flag = Arc::clone(&ctrl_open);
    let file_open = Arc::new(Mutex::new(false));
    let file_open_flag = Arc::clone(&file_open);

    let received_ctrls: Arc<Mutex<Vec<ControlMessage>>> = Arc::new(Mutex::new(Vec::new()));
    let rx_ctrl_log = Arc::clone(&received_ctrls);
    let rx_file_log = Arc::clone(&received_ctrls);

    let ctrl_dc = client_pc
        .create_data_channel(
            "control",
            Some(RTCDataChannelInit {
                ordered: Some(true),
                ..Default::default()
            }),
        )
        .await
        .unwrap();
    ctrl_dc.on_open(Box::new(move || {
        let f = Arc::clone(&ctrl_open_flag);
        Box::pin(async move {
            *f.lock().await = true;
        })
    }));
    ctrl_dc.on_message(Box::new(move |msg: DataChannelMessage| {
        let log = Arc::clone(&rx_ctrl_log);
        Box::pin(async move {
            if let Ok(parsed) = serde_json::from_slice::<ControlMessage>(&msg.data) {
                log.lock().await.push(parsed);
            }
        })
    }));

    let file_dc = client_pc
        .create_data_channel(
            "file",
            Some(RTCDataChannelInit {
                ordered: Some(true),
                ..Default::default()
            }),
        )
        .await
        .unwrap();
    file_dc.on_open(Box::new(move || {
        let f = Arc::clone(&file_open_flag);
        Box::pin(async move {
            *f.lock().await = true;
        })
    }));
    file_dc.on_message(Box::new(move |msg: DataChannelMessage| {
        let log = Arc::clone(&rx_file_log);
        Box::pin(async move {
            if let Ok(parsed) = serde_json::from_slice::<ControlMessage>(&msg.data) {
                log.lock().await.push(parsed);
            }
        })
    }));

    // Request both Video (H.264) and Audio (Opus) tracks.
    client_pc
        .add_transceiver_from_kind(
            RTPCodecType::Video,
            Some(RTCRtpTransceiverInit {
                direction: RTCRtpTransceiverDirection::Recvonly,
                send_encodings: vec![],
            }),
        )
        .await
        .unwrap();
    client_pc
        .add_transceiver_from_kind(
            RTPCodecType::Audio,
            Some(RTCRtpTransceiverInit {
                direction: RTCRtpTransceiverDirection::Recvonly,
                send_encodings: vec![],
            }),
        )
        .await
        .unwrap();

    let offer = client_pc.create_offer(None).await.unwrap();
    client_pc.set_local_description(offer.clone()).await.unwrap();

    let (answer_sdp, _fp) = host_session
        .accept_offer_create_answer(&offer.sdp)
        .await
        .unwrap();
    let answer = RTCSessionDescription::answer(answer_sdp).unwrap();
    client_pc.set_remote_description(answer).await.unwrap();

    // Pump ICE candidates until Video + Audio + DataChannels open.
    let deadline = tokio::time::Instant::now() + Duration::from_secs(8);
    while tokio::time::Instant::now() < deadline {
        if *got_video.lock().await
            && *got_audio.lock().await
            && *ctrl_open.lock().await
            && *file_open.lock().await
        {
            break;
        }
        tokio::select! {
            Some((cand, mid, idx)) = client_ice_rx.recv() => {
                let _ = host_session.add_ice_candidate(cand, mid, idx).await;
            }
            Some((cand, mid, idx)) = host_ice_rx.recv() => {
                let _ = client_pc.add_ice_candidate(RTCIceCandidateInit {
                    candidate: cand,
                    sdp_mid: mid,
                    sdp_mline_index: idx,
                    username_fragment: None,
                }).await;
            }
            _ = tokio::time::sleep(Duration::from_millis(20)) => {}
        }
    }

    assert!(*got_video.lock().await, "expected H.264 video track");
    assert!(*got_audio.lock().await, "expected Opus audio track");
    assert!(*ctrl_open.lock().await, "expected control DataChannel");
    assert!(*file_open.lock().await, "expected file DataChannel");

    // Exercise control commands over the live DataChannel.
    let cmds = vec![
        ControlMessage::ListMonitors,
        ControlMessage::GetAppCommands {
            executable: "code".into(),
        },
        ControlMessage::SetAudioMute { muted: true },
        ControlMessage::SetStreamQuality {
            target_fps: 30,
            max_bitrate_kbps: 2_500,
            max_width: None,
        },
        ControlMessage::BiometricUnlock {
            password: "test-unlock-pw".into(),
        },
        ControlMessage::PowerCommand {
            action: PowerAction::Sleep,
            confirmed: false,
        },
    ];
    for c in cmds {
        ctrl_dc
            .send_text(serde_json::to_string(&c).unwrap())
            .await
            .unwrap();
    }

    // Exercise SHA-256 verified file transfer over `file` DataChannel.
    let transfer_id = Uuid::new_v4();
    let payload = b"pocketdesk-e2e-file-bytes-v1";
    let sha_hex = sha256_hex(payload);
    let hdr = ControlMessage::FileTransferHeader {
        transfer_id,
        filename: format!("e2e_{transfer_id}.txt"),
        total_bytes: payload.len() as u64,
        sha256_hex: sha_hex,
    };
    let chunk = ControlMessage::FileTransferChunk {
        transfer_id,
        offset: 0,
        data_b64: base64::engine::general_purpose::STANDARD.encode(payload),
        eof: true,
    };
    file_dc
        .send_text(serde_json::to_string(&hdr).unwrap())
        .await
        .unwrap();
    file_dc
        .send_text(serde_json::to_string(&chunk).unwrap())
        .await
        .unwrap();

    // Wait up to 3s for all responses.
    let wait_until = tokio::time::Instant::now() + Duration::from_secs(3);
    let mut got_monitors = false;
    let mut got_app_cmds = false;
    let mut got_power_reject = false;
    let mut got_file_ack = false;
    let mut saved_file_path: Option<String> = None;

    while tokio::time::Instant::now() < wait_until {
        let log = received_ctrls.lock().await;
        for m in log.iter() {
            match m {
                ControlMessage::MonitorsList { monitors, .. } if !monitors.is_empty() => {
                    got_monitors = true;
                }
                ControlMessage::AppCommandsList { commands, .. } if !commands.is_empty() => {
                    got_app_cmds = true;
                }
                ControlMessage::PowerAck {
                    action: PowerAction::Sleep,
                    accepted: false,
                    ..
                } => {
                    got_power_reject = true;
                }
                ControlMessage::FileTransferAck {
                    transfer_id: tid,
                    accepted: true,
                    saved_path: Some(p),
                    ..
                } if *tid == transfer_id => {
                    got_file_ack = true;
                    saved_file_path = Some(p.clone());
                }
                _ => {}
            }
        }
        drop(log);
        if got_monitors && got_app_cmds && got_power_reject && got_file_ack {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }

    assert!(got_monitors, "expected MonitorsList reply");
    assert!(got_app_cmds, "expected AppCommandsList reply");
    assert!(got_power_reject, "expected unconfirmed PowerCommand rejection");
    assert!(got_file_ack, "expected FileTransferAck accepted");

    if let Some(path) = saved_file_path {
        let _ = std::fs::remove_file(path);
    }

    let recorded = injector.lock().unwrap().events.lock().unwrap().clone();
    assert!(
        recorded.iter().any(|m| matches!(
            m,
            pd_protocol::InputMessage::TextInput { text } if text == "test-unlock-pw"
        )),
        "expected BiometricUnlock to inject typed password"
    );

    let _ = client_pc.close().await;
    host_session.close().await;
}
