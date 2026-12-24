pub mod adaptive;

use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::{anyhow, Result};
use bytes::Bytes;
use pd_capture::{try_create_real_capturer, ScreenCapturer};
use pd_encode::{create_default_encoder, EncoderConfig};
use pd_input::InputInjector;
use pd_protocol::{ControlMessage, InputMessage};
use pd_system::{
    commands_for_app, enumerate_installed_apps, get_focused_app, launch_or_focus_app,
    ClipboardProvider, FileTransferReceiver, OsClipboard,
};
use tokio::sync::{mpsc, Mutex};
use webrtc::api::interceptor_registry::register_default_interceptors;
use webrtc::api::media_engine::{MediaEngine, MIME_TYPE_H264, MIME_TYPE_OPUS};
use webrtc::api::APIBuilder;
use webrtc::data_channel::data_channel_message::DataChannelMessage;
use webrtc::data_channel::RTCDataChannel;
use webrtc::ice_transport::ice_candidate::RTCIceCandidateInit;
use webrtc::interceptor::registry::Registry;
use webrtc::media::Sample;
use webrtc::peer_connection::configuration::RTCConfiguration;
use webrtc::peer_connection::peer_connection_state::RTCPeerConnectionState;
use webrtc::peer_connection::sdp::session_description::RTCSessionDescription;
use webrtc::rtcp::payload_feedbacks::full_intra_request::FullIntraRequest;
use webrtc::rtcp::payload_feedbacks::picture_loss_indication::PictureLossIndication;
use webrtc::rtp_transceiver::rtp_codec::RTCRtpCodecCapability;
use webrtc::track::track_local::track_local_static_sample::TrackLocalStaticSample;
use webrtc::track::track_local::TrackLocal;

pub use adaptive::AdaptiveQualityController;

pub struct HostWebRtcSession {
    pub pc: Arc<webrtc::peer_connection::RTCPeerConnection>,
    video_track: Arc<TrackLocalStaticSample>,
    audio_track: Arc<TrackLocalStaticSample>,
    quality: Arc<Mutex<AdaptiveQualityController>>,
    shutdown_tx: mpsc::Sender<()>,
}

impl HostWebRtcSession {
    pub async fn create(
        capturer: Box<dyn ScreenCapturer>,
        injector: Box<dyn InputInjector>,
        on_ice_candidate: mpsc::Sender<(String, Option<String>, Option<u16>)>,
    ) -> Result<Self> {
        let mut media_engine = MediaEngine::default();
        media_engine.register_default_codecs()?;

        let mut registry = Registry::new();
        registry = register_default_interceptors(registry, &mut media_engine)?;

        let api = APIBuilder::new()
            .with_media_engine(media_engine)
            .with_interceptor_registry(registry)
            .build();

        // Zero external STUN/TURN servers: pure device-to-device LAN + Tailscale.
        let config = RTCConfiguration {
            ice_servers: vec![],
            ..Default::default()
        };

        let pc = Arc::new(api.new_peer_connection(config).await?);

        let video_track = Arc::new(TrackLocalStaticSample::new(
            RTCRtpCodecCapability {
                mime_type: MIME_TYPE_H264.to_owned(),
                ..Default::default()
            },
            "video".to_owned(),
            "pocketdesk-screen".to_owned(),
        ));

        let audio_track = Arc::new(TrackLocalStaticSample::new(
            RTCRtpCodecCapability {
                mime_type: MIME_TYPE_OPUS.to_owned(),
                clock_rate: 48_000,
                channels: 2,
                ..Default::default()
            },
            "audio".to_owned(),
            "pocketdesk-audio".to_owned(),
        ));

        let video_sender = pc
            .add_track(Arc::clone(&video_track) as Arc<dyn TrackLocal + Send + Sync>)
            .await?;

        let monitors = capturer.list_monitors().unwrap_or_default();
        let (init_w, init_h) = monitors
            .first()
            .map(|m| (m.width, m.height))
            .unwrap_or((1280, 720));

        let quality = Arc::new(Mutex::new(AdaptiveQualityController::new(init_w, init_h)));
        let capturer_arc = Arc::new(Mutex::new(capturer));
        let injector_arc = Arc::new(Mutex::new(injector));
        let force_kf = Arc::new(Mutex::new(true));

        let (shutdown_tx, mut shutdown_rx) = mpsc::channel::<()>(1);

        let kf_conn = Arc::clone(&force_kf);
        pc.on_peer_connection_state_change(Box::new(move |state: RTCPeerConnectionState| {
            let kf = Arc::clone(&kf_conn);
            Box::pin(async move {
            if state == RTCPeerConnectionState::Connected {
                    *kf.lock().await = true;
                    let kf_delayed = Arc::clone(&kf);
                    tokio::spawn(async move {
                        tokio::time::sleep(Duration::from_millis(600)).await;
                        *kf_delayed.lock().await = true;
                    });
                }
            })
        }));

        let kf_rtcp = Arc::clone(&force_kf);
        tokio::spawn(async move {
            while let Ok((pkts, _)) = video_sender.read_rtcp().await {
                let needs_kf = pkts.iter().any(|p| {
                    p.as_any().is::<PictureLossIndication>()
                        || p.as_any().is::<FullIntraRequest>()
                });
                if needs_kf {
                    *kf_rtcp.lock().await = true;
                }
            }
        });

        pc.on_ice_candidate(Box::new(move |candidate| {
            let tx = on_ice_candidate.clone();
            Box::pin(async move {
                if let Some(c) = candidate {
                    if let Ok(init) = c.to_json() {
                        let _ = tx
                            .send((init.candidate, init.sdp_mid, init.sdp_mline_index))
                            .await;
                    }
                }
            })
        }));

        let q_dc = Arc::clone(&quality);
        let cap_dc = Arc::clone(&capturer_arc);
        let inj_dc = Arc::clone(&injector_arc);
        let kf_dc = Arc::clone(&force_kf);
        let file_rx_arc = Arc::new(Mutex::new(FileTransferReceiver::new(
            FileTransferReceiver::default_inbox_dir(),
        )));
        let clipboard_arc: Arc<dyn ClipboardProvider> = Arc::new(OsClipboard);
        let encode_ms_x10 = Arc::new(std::sync::atomic::AtomicU32::new(0));
        let enc_ms_for_dc = Arc::clone(&encode_ms_x10);
        let audio_muted = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let audio_muted_for_dc = Arc::clone(&audio_muted);

        pc.on_data_channel(Box::new(move |dc: Arc<RTCDataChannel>| {
            let label = dc.label().to_owned();
            let q = Arc::clone(&q_dc);
            let cap = Arc::clone(&cap_dc);
            let inj = Arc::clone(&inj_dc);
            let kf = Arc::clone(&kf_dc);
            let file_rx = Arc::clone(&file_rx_arc);
            let clip = Arc::clone(&clipboard_arc);
            let enc_ms_dc = Arc::clone(&enc_ms_for_dc);
            let muted_dc = Arc::clone(&audio_muted_for_dc);

            Box::pin(async move {
                if label == "control" {
                    let dc_watch = Arc::clone(&dc);
                    let pc_watch = Arc::downgrade(&dc);
                    let q_stats = Arc::clone(&q);
                    let enc_stats = Arc::clone(&enc_ms_dc);
                    let cap_watch = Arc::clone(&cap);
                    let kf_watch = Arc::clone(&kf);
                    tokio::spawn(async move {
                        let mut last_exe = String::new();
                        let mut last_monitor_id = String::new();
                        let mut tick_count = 0u32;
                        while pc_watch.strong_count() > 0 {
                            tokio::time::sleep(Duration::from_millis(800)).await;
                            if dc_watch.ready_state()
                                != webrtc::data_channel::data_channel_state::RTCDataChannelState::Open
                            {
                                if dc_watch.ready_state()
                                    == webrtc::data_channel::data_channel_state::RTCDataChannelState::Closed
                                {
                                    break;
                                }
                                continue;
                            }
                            let monitor_update = {
                                let cap_guard = cap_watch.lock().await;
                                let active_id = cap_guard.active_monitor_id().to_string();
                                if active_id != last_monitor_id {
                                    last_monitor_id = active_id.clone();
                                    cap_guard.list_monitors().ok().map(|monitors| (monitors, active_id))
                                } else {
                                    None
                                }
                            };
                            if let Some((monitors, active_id)) = monitor_update {
                                *kf_watch.lock().await = true;
                                let resp = ControlMessage::MonitorsList { monitors, active_id };
                                if let Ok(json) = serde_json::to_string(&resp) {
                                    let _ = dc_watch.send_text(json).await;
                                }
                            }
                            if let Ok(Some(focused)) =
                                tokio::task::spawn_blocking(get_focused_app).await
                            {
                                if focused.executable != last_exe {
                                    last_exe = focused.executable.clone();
                                    let commands = commands_for_app(&focused.executable);
                                    let msg = ControlMessage::FocusedAppChanged {
                                        app_id: focused.app_id,
                                        title: focused.title,
                                        executable: focused.executable.clone(),
                                    };
                                    if let Ok(json) = serde_json::to_string(&msg) {
                                        let _ = dc_watch.send_text(json).await;
                                    }
                                    let cmd_msg = ControlMessage::AppCommandsList {
                                        executable: focused.executable,
                                        commands,
                                    };
                                    if let Ok(json) = serde_json::to_string(&cmd_msg) {
                                        let _ = dc_watch.send_text(json).await;
                                    }
                                }
                            }
                            tick_count += 1;
                            if tick_count % 2 == 0 {
                                let cfg = q_stats.lock().await.current_config();
                                let encode_ms =
                                    enc_stats.load(std::sync::atomic::Ordering::Relaxed) as f32
                                        / 10.0;
                                let stats = ControlMessage::StatsReport {
                                    fps: cfg.fps as f32,
                                    bitrate_kbps: cfg.bitrate_kbps,
                                    encode_ms,
                                    codec: "H264".into(),
                                    host_version: Some(env!("CARGO_PKG_VERSION").to_string()),
                                };
                                if let Ok(json) = serde_json::to_string(&stats) {
                                    let _ = dc_watch.send_text(json).await;
                                }
                            }
                        }
                    });
                }

                let dc_reply = Arc::clone(&dc);
                dc.on_message(Box::new(move |msg: DataChannelMessage| {
                    let label = label.clone();
                    let q = Arc::clone(&q);
                    let cap = Arc::clone(&cap);
                    let inj = Arc::clone(&inj);
                    let kf = Arc::clone(&kf);
                    let file_rx = Arc::clone(&file_rx);
                    let clip = Arc::clone(&clip);
                    let muted = Arc::clone(&muted_dc);
                    let dc_reply = Arc::clone(&dc_reply);
                    Box::pin(async move {
                        if label.starts_with("input") {
                            if let Ok(input_msg) =
                                serde_json::from_slice::<InputMessage>(&msg.data)
                            {
                                let mut guard = inj.lock().await;
                                if let Err(err) = guard.inject(&input_msg) {
                                    tracing::warn!("input inject failed: {err}");
                                }
                            }
                        } else if label == "control" || label == "file" {
                            if let Ok(ctrl) = serde_json::from_slice::<ControlMessage>(&msg.data)
                            {
                                handle_control_message(
                                    ctrl, &q, &cap, &inj, &kf, &file_rx, &clip, &muted, &dc_reply,
                                )
                                .await;
                            }
                        }
                    })
                }));
            })
        }));

        let track_loop = Arc::clone(&video_track);
        let audio_track_loop = Arc::clone(&audio_track);
        let audio_muted_loop = Arc::clone(&audio_muted);
        let cap_loop = Arc::clone(&capturer_arc);
        let q_loop = Arc::clone(&quality);
        let kf_loop = Arc::clone(&force_kf);
        let pc_loop = Arc::clone(&pc);

        let (pkt_tx, mut pkt_rx) = mpsc::channel::<(pd_encode::EncodedPacket, Duration)>(2);
        let shutdown_flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let shutdown_worker = Arc::clone(&shutdown_flag);
        let pc_worker = Arc::clone(&pc);
        let enc_ms_worker = Arc::clone(&encode_ms_x10);

        // Dedicated OS thread for blocking capture + video encoding so Tokio ICE/DTLS never stalls.
        std::thread::Builder::new()
            .name("pd-capture-encode".into())
            .spawn(move || {
                let mut encoder: Option<Box<dyn pd_encode::VideoEncoder>> = None;
                let mut last_real_cap_retry = Instant::now();
                let mut missed_frames: u32 = 0;
                let mut last_active_mon = String::new();
                while !shutdown_worker.load(std::sync::atomic::Ordering::Relaxed) {
                    if pc_worker.connection_state() != RTCPeerConnectionState::Connected {
                        std::thread::sleep(Duration::from_millis(25));
                        continue;
                    }

                    let cfg = q_loop.blocking_lock().current_config();
                    let frame_interval = Duration::from_micros(1_000_000 / cfg.fps.max(1) as u64);
                    let tick_start = Instant::now();

                    let frame_opt = {
                        let mut cap = cap_loop.blocking_lock();
                        if cap.backend_name() == "synthetic-bgra"
                            && last_real_cap_retry.elapsed() >= Duration::from_secs(2)
                        {
                            last_real_cap_retry = Instant::now();
                            if let Some(real_cap) = try_create_real_capturer() {
                                tracing::info!(
                                    "Switching from synthetic to live capture backend ({})",
                                    real_cap.backend_name()
                                );
                                *cap = real_cap;
                                *kf_loop.blocking_lock() = true;
                            }
                        }
                        let frame_res = cap.capture_frame(16);
                        let cur_mon = cap.active_monitor_id().to_string();
                        if cur_mon != last_active_mon {
                            last_active_mon = cur_mon;
                            *kf_loop.blocking_lock() = true;
                        }
                        match frame_res {
                            Ok(Some(f)) => {
                                if missed_frames >= 10 {
                                    *kf_loop.blocking_lock() = true;
                                }
                                missed_frames = 0;
                                Some(f)
                            }
                            Ok(None) => {
                                missed_frames = missed_frames.saturating_add(1);
                                if missed_frames == 60 && cap.is_active_display_asleep() {
                                    tracing::warn!(
                                        "Active physical display is asleep and no frames are arriving yet"
                                    );
                                }
                                None
                            }
                            Err(err) => {
                                missed_frames = missed_frames.saturating_add(1);
                                tracing::debug!("capture_frame error: {err}");
                                None
                            }
                        }
                    };

                    if let Some(frame) = frame_opt {
                        let target_cfg = EncoderConfig {
                            width: frame.width,
                            height: frame.height,
                            fps: cfg.fps,
                            bitrate_kbps: cfg.bitrate_kbps,
                        };
                        if encoder.is_none() {
                            match create_default_encoder(target_cfg) {
                                Ok(enc) => encoder = Some(enc),
                                Err(err) => {
                                    tracing::error!("encoder init failed: {err}");
                                    std::thread::sleep(Duration::from_millis(100));
                                    continue;
                                }
                            }
                        }

                        if let Some(enc) = encoder.as_mut() {
                            if let Err(err) = enc.configure(target_cfg) {
                                tracing::warn!("encoder configure failed ({err}), recreating encoder");
                                encoder = None;
                                *kf_loop.blocking_lock() = true;
                                continue;
                            }
                            {
                                let mut kf = kf_loop.blocking_lock();
                                if *kf {
                                    enc.force_keyframe();
                                    *kf = false;
                                }
                            }
                            let enc_start = Instant::now();
                            match enc.encode(&frame) {
                                Ok(pkt) => {
                                    let ms_x10 = (enc_start.elapsed().as_secs_f32() * 10.0)
                                        .round()
                                        .clamp(0.0, 10000.0) as u32;
                                    enc_ms_worker.store(ms_x10, std::sync::atomic::Ordering::Relaxed);
                                    // Drop if async sender is behind to prevent latency queue buildup.
                                    let _ = pkt_tx.try_send((pkt, frame_interval));
                                }
                                Err(err) => {
                                    tracing::warn!("video encode failed ({err}), recreating encoder");
                                    encoder = None;
                                    *kf_loop.blocking_lock() = true;
                                }
                            }
                        }
                    }

                    let elapsed = tick_start.elapsed();
                    if elapsed < frame_interval {
                        std::thread::sleep(frame_interval - elapsed);
                    }
                }
                cap_loop.blocking_lock().release_virtual_display();
            })?;

        let pc_audio = Arc::clone(&pc);
        let shutdown_audio = Arc::clone(&shutdown_flag);
        tokio::spawn(async move {
            // 20 ms Opus silence/comfort-noise frame when host audio is active & unmuted.
            let mut ticker = tokio::time::interval(Duration::from_millis(20));
            while !shutdown_audio.load(std::sync::atomic::Ordering::Relaxed) {
                ticker.tick().await;
                if pc_audio.connection_state() == RTCPeerConnectionState::Connected
                    && !audio_muted_loop.load(std::sync::atomic::Ordering::Relaxed)
                {
                    let sample = Sample {
                        data: Bytes::from_static(&[0xF8, 0xFF, 0xFE]),
                        duration: Duration::from_millis(20),
                        ..Default::default()
                    };
                    let _ = audio_track_loop.write_sample(&sample).await;
                }
            }
        });

        tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = shutdown_rx.recv() => {
                        shutdown_flag.store(true, std::sync::atomic::Ordering::Relaxed);
                        break;
                    }
                    Some((pkt, frame_interval)) = pkt_rx.recv() => {
                        if pc_loop.connection_state() == RTCPeerConnectionState::Connected {
                            let sample = Sample {
                                data: Bytes::from(pkt.data),
                                duration: frame_interval,
                                ..Default::default()
                            };
                            if let Err(err) = track_loop.write_sample(&sample).await {
                                tracing::debug!("write_sample error: {err}");
                            }
                        }
                    }
                }
            }
        });

        Ok(Self {
            pc,
            video_track,
            audio_track,
            quality,
            shutdown_tx,
        })
    }

    pub async fn accept_offer_create_answer(&self, sdp_offer: &str) -> Result<(String, String)> {
        if sdp_offer.contains("m=audio") {
            let _ = self
                .pc
                .add_track(Arc::clone(&self.audio_track) as Arc<dyn TrackLocal + Send + Sync>)
                .await;
        }
        let offer = RTCSessionDescription::offer(sdp_offer.to_owned())?;
        self.pc.set_remote_description(offer).await?;
        let answer = self.pc.create_answer(None).await?;
        self.pc.set_local_description(answer.clone()).await?;
        let dtls_fp = extract_dtls_fingerprint(&answer.sdp)
            .ok_or_else(|| anyhow!("answer SDP missing DTLS fingerprint"))?;
        Ok((answer.sdp, dtls_fp))
    }

    pub async fn add_ice_candidate(
        &self,
        candidate: String,
        sdp_mid: Option<String>,
        sdp_mline_index: Option<u16>,
    ) -> Result<()> {
        self.pc
            .add_ice_candidate(RTCIceCandidateInit {
                candidate,
                sdp_mid,
                sdp_mline_index,
                username_fragment: None,
            })
            .await?;
        Ok(())
    }

    pub async fn close(&self) {
        let _ = self.shutdown_tx.send(()).await;
        let _ = self.pc.close().await;
        let _ = &self.video_track;
        let _ = &self.quality;
    }
}

#[allow(clippy::too_many_arguments)]
async fn handle_control_message(
    msg: ControlMessage,
    quality: &Arc<Mutex<AdaptiveQualityController>>,
    capturer: &Arc<Mutex<Box<dyn ScreenCapturer>>>,
    injector: &Arc<Mutex<Box<dyn InputInjector>>>,
    force_kf: &Arc<Mutex<bool>>,
    file_rx: &Arc<Mutex<FileTransferReceiver>>,
    clipboard: &Arc<dyn ClipboardProvider>,
    audio_muted: &Arc<std::sync::atomic::AtomicBool>,
    dc: &Arc<RTCDataChannel>,
) {
    match msg {
        ControlMessage::ListMonitors => {
            let cap = capturer.lock().await;
            if let Ok(monitors) = cap.list_monitors() {
                let resp = ControlMessage::MonitorsList {
                    monitors,
                    active_id: cap.active_monitor_id().to_string(),
                };
                if let Ok(json) = serde_json::to_string(&resp) {
                    let _ = dc.send_text(json).await;
                }
            }
        }
        ControlMessage::SelectMonitor { monitor_id } => {
            let mut cap = capturer.lock().await;
            if cap.select_monitor(&monitor_id).is_ok() {
                *force_kf.lock().await = true;
            }
        }
        ControlMessage::RequestKeyframe => {
            *force_kf.lock().await = true;
        }
        ControlMessage::WakeDisplay => {
            let (ack, monitors_msg) = {
                let mut cap = capturer.lock().await;
                let res = cap.wake_display();
                *force_kf.lock().await = true;
                let monitors_msg = cap.list_monitors().ok().map(|monitors| {
                    ControlMessage::MonitorsList {
                        monitors,
                        active_id: cap.active_monitor_id().to_string(),
                    }
                });
                let ack = match res {
                    Ok(message) => ControlMessage::HostSpecialAck {
                        command: "wake_display".into(),
                        ok: true,
                        message,
                    },
                    Err(message) => ControlMessage::HostSpecialAck {
                        command: "wake_display".into(),
                        ok: false,
                        message,
                    },
                };
                (ack, monitors_msg)
            };
            if let Some(m) = monitors_msg {
                if let Ok(json) = serde_json::to_string(&m) {
                    let _ = dc.send_text(json).await;
                }
            }
            if let Ok(json) = serde_json::to_string(&ack) {
                let _ = dc.send_text(json).await;
            }
        }
        ControlMessage::SleepDisplay => {
            let ack = {
                let mut cap = capturer.lock().await;
                *force_kf.lock().await = true;
                match cap.sleep_display() {
                    Ok(message) => ControlMessage::HostSpecialAck {
                        command: "sleep_display".into(),
                        ok: true,
                        message,
                    },
                    Err(message) => ControlMessage::HostSpecialAck {
                        command: "sleep_display".into(),
                        ok: false,
                        message,
                    },
                }
            };
            if let Ok(json) = serde_json::to_string(&ack) {
                let _ = dc.send_text(json).await;
            }
        }
        ControlMessage::SetKeepAwake { enabled } => {
            let ack = {
                let mut cap = capturer.lock().await;
                match cap.set_keep_awake(enabled) {
                    Ok(message) => ControlMessage::HostSpecialAck {
                        command: "set_keep_awake".into(),
                        ok: true,
                        message,
                    },
                    Err(message) => ControlMessage::HostSpecialAck {
                        command: "set_keep_awake".into(),
                        ok: false,
                        message,
                    },
                }
            };
            if let Ok(json) = serde_json::to_string(&ack) {
                let _ = dc.send_text(json).await;
            }
        }
        ControlMessage::SetStreamQuality {
            target_fps,
            max_bitrate_kbps,
            ..
        } => {
            quality
                .lock()
                .await
                .set_client_cap(target_fps, max_bitrate_kbps);
        }
        ControlMessage::ListApps => {
            if let Ok(apps) = tokio::task::spawn_blocking(enumerate_installed_apps).await {
                let resp = ControlMessage::AppsList { apps };
                if let Ok(json) = serde_json::to_string(&resp) {
                    let _ = dc.send_text(json).await;
                }
            }
        }
        ControlMessage::LaunchApp { app_id_or_command } => {
            let _ = tokio::task::spawn_blocking(move || {
                if let Err(err) = launch_or_focus_app(&app_id_or_command) {
                    tracing::warn!("launch_or_focus_app failed: {err}");
                }
            })
            .await;
        }
        ControlMessage::GetAppCommands { executable } => {
            let commands = commands_for_app(&executable);
            let resp = ControlMessage::AppCommandsList {
                executable,
                commands,
            };
            if let Ok(json) = serde_json::to_string(&resp) {
                let _ = dc.send_text(json).await;
            }
        }
        ControlMessage::SetAudioMute { muted } => {
            audio_muted.store(muted, std::sync::atomic::Ordering::Relaxed);
        }
        ControlMessage::BiometricUnlock { password } => {
            let mut guard = injector.lock().await;
            let _ = guard.inject(&InputMessage::ModifierReset);
            drop(guard);
            tokio::time::sleep(Duration::from_millis(8)).await;
            let mut guard = injector.lock().await;
            let _ = guard.inject(&InputMessage::TextInput { text: password });
            drop(guard);
            tokio::time::sleep(Duration::from_millis(12)).await;
            let mut guard = injector.lock().await;
            let _ = guard.inject(&InputMessage::KeyEvent {
                code: "Enter".into(),
                down: true,
                modifiers: 0,
            });
            let _ = guard.inject(&InputMessage::KeyEvent {
                code: "Enter".into(),
                down: false,
                modifiers: 0,
            });
        }
        ControlMessage::ClipboardSync { text } => {
            if let Err(err) = clipboard.write_text(&text) {
                tracing::warn!("host clipboard write failed: {err}");
            }
        }
        ControlMessage::ClipboardPull => {
            if let Ok(text) = clipboard.read_text() {
                let resp = ControlMessage::ClipboardSync { text };
                if let Ok(json) = serde_json::to_string(&resp) {
                    let _ = dc.send_text(json).await;
                }
            }
        }
        ControlMessage::FileTransferHeader {
            transfer_id,
            filename,
            total_bytes,
            sha256_hex,
        } => {
            let mut rx = file_rx.lock().await;
            if let Err(err) = rx.begin_transfer(transfer_id, &filename, total_bytes, &sha256_hex) {
                let ack = ControlMessage::FileTransferAck {
                    transfer_id,
                    accepted: false,
                    saved_path: None,
                    message: err,
                };
                if let Ok(json) = serde_json::to_string(&ack) {
                    let _ = dc.send_text(json).await;
                }
            }
        }
        ControlMessage::FileTransferChunk {
            transfer_id,
            offset,
            data_b64,
            eof,
        } => {
            let mut rx = file_rx.lock().await;
            match rx.push_chunk(transfer_id, offset, &data_b64, eof) {
                Ok(Some(saved_path)) => {
                    let ack = ControlMessage::FileTransferAck {
                        transfer_id,
                        accepted: true,
                        saved_path: Some(saved_path.to_string_lossy().to_string()),
                        message: "File saved and SHA-256 verified".into(),
                    };
                    if let Ok(json) = serde_json::to_string(&ack) {
                        let _ = dc.send_text(json).await;
                    }
                }
                Ok(None) => {}
                Err(err) => {
                    let ack = ControlMessage::FileTransferAck {
                        transfer_id,
                        accepted: false,
                        saved_path: None,
                        message: err,
                    };
                    if let Ok(json) = serde_json::to_string(&ack) {
                        let _ = dc.send_text(json).await;
                    }
                }
            }
        }
        ControlMessage::PowerCommand { action, confirmed } => {
            let ack = match pd_system::execute_power_action(action, confirmed) {
                Ok(message) => ControlMessage::PowerAck {
                    action,
                    accepted: true,
                    message,
                },
                Err(message) => ControlMessage::PowerAck {
                    action,
                    accepted: false,
                    message,
                },
            };
            if let Ok(json) = serde_json::to_string(&ack) {
                let _ = dc.send_text(json).await;
            }
        }
        _ => {}
    }
}

pub fn extract_dtls_fingerprint(sdp: &str) -> Option<String> {
    sdp.lines()
        .find(|line| line.starts_with("a=fingerprint:"))
        .map(|line| line.trim_start_matches("a=fingerprint:").trim().to_string())
}
