pub mod framing;
pub mod mdns;

use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use anyhow::Result;
use pd_capture::create_default_capturer;
use pd_input::create_default_injector;
use pd_protocol::auth::{
    normalize_pair_code, random_nonce_b64, random_pair_code_6, sha256_hex, unix_timestamp_now,
    verify_auth_client, verify_pair_request, verify_sdp_envelope, verify_wol_request,
    PROTOCOL_VERSION,
};
use pd_protocol::{DeviceIdentity, PeerRecord, ReplayGuard, SignalingMessage};
use pd_system::{
    current_os_name, detect_lan_ipv4_addrs, detect_mac_addresses, probe_tailscale_status,
    send_magic_packet, PeerStore,
};
use pd_webrtc::HostWebRtcSession;
use rcgen::generate_simple_self_signed;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{mpsc, Mutex, RwLock};
use tokio_rustls::TlsAcceptor;

use crate::framing::{read_msg, write_msg};

#[derive(Debug, Clone)]
pub struct ActivePairToken {
    pub token_b64: String,
    pub short_code: String,
    pub expires_at: i64,
    pub failed_attempts: u8,
}

#[derive(Clone)]
pub struct SignalingState {
    pub identity: DeviceIdentity,
    pub store: PeerStore,
    pub pair_token: Arc<RwLock<Option<ActivePairToken>>>,
    pub replay_guard: Arc<Mutex<ReplayGuard>>,
    pub headless_proxy_only: bool,
}

impl SignalingState {
    pub fn rotate_pair_token(&self, ttl_secs: i64) -> ActivePairToken {
        let tok = ActivePairToken {
            token_b64: random_nonce_b64(16),
            short_code: random_pair_code_6(),
            expires_at: unix_timestamp_now() + ttl_secs,
            failed_attempts: 0,
        };
        if let Ok(mut guard) = self.pair_token.try_write() {
            *guard = Some(tok.clone());
        }
        tok
    }
}

pub struct TlsContext {
    pub acceptor: TlsAcceptor,
    pub cert_fingerprint_hex: String,
}

pub fn build_ephemeral_tls() -> Result<TlsContext> {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let certified = generate_simple_self_signed(vec!["pocketdesk.local".to_string()])?;
    let cert_der = certified.cert.der().clone();
    let fp_hex = sha256_hex(cert_der.as_ref());
    let key_der = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(
        certified.key_pair.serialize_der(),
    ));
    let certs: Vec<CertificateDer<'static>> = vec![cert_der];

    let server_config = rustls::ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(certs, key_der)?;
    let acceptor = TlsAcceptor::from(Arc::new(server_config));
    Ok(TlsContext {
        acceptor,
        cert_fingerprint_hex: fp_hex,
    })
}

pub async fn run_signaling_server(
    bind_addr: SocketAddr,
    state: SignalingState,
) -> Result<()> {
    let tls = build_ephemeral_tls()?;
    let listener = TcpListener::bind(bind_addr).await?;
    tracing::info!(
        "PocketDesk signaling listening on {} (TLS fp: {}...)",
        bind_addr,
        &tls.cert_fingerprint_hex[..12]
    );
    run_signaling_listener(listener, tls, state).await
}

pub async fn run_signaling_listener(
    listener: TcpListener,
    tls: TlsContext,
    state: SignalingState,
) -> Result<()> {
    loop {
        let (stream, peer_addr) = listener.accept().await?;
        let acceptor = tls.acceptor.clone();
        let fp = tls.cert_fingerprint_hex.clone();
        let st = state.clone();
        tokio::spawn(async move {
            if let Err(err) = handle_connection(stream, peer_addr, acceptor, fp, st).await {
                tracing::debug!("signaling session {peer_addr} ended: {err}");
            }
        });
    }
}

/// Timeout for TLS handshake + initial signaling frame to prevent stalled
/// sockets from tying up tasks indefinitely.
const INITIAL_HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);

async fn handle_connection(
    tcp: TcpStream,
    peer_addr: SocketAddr,
    acceptor: TlsAcceptor,
    tls_fp: String,
    state: SignalingState,
) -> Result<()> {
    handle_connection_with_timeout(tcp, peer_addr, acceptor, tls_fp, state, INITIAL_HANDSHAKE_TIMEOUT).await
}

async fn handle_connection_with_timeout(
    tcp: TcpStream,
    peer_addr: SocketAddr,
    acceptor: TlsAcceptor,
    tls_fp: String,
    state: SignalingState,
    handshake_timeout: Duration,
) -> Result<()> {
    let mut tls_stream = tokio::time::timeout(handshake_timeout, acceptor.accept(tcp))
        .await
        .map_err(|_| anyhow::anyhow!("TLS handshake timed out"))??;
    let Some(first) = tokio::time::timeout(handshake_timeout, read_msg(&mut tls_stream))
        .await
        .map_err(|_| anyhow::anyhow!("initial signaling message timed out"))??
    else {
        return Ok(());
    };

    match first {
        SignalingMessage::PairInfoRequest => {
            let active = state.pair_token.read().await.clone();
            let pairing_active = active
                .as_ref()
                .map(|t| t.expires_at >= unix_timestamp_now())
                .unwrap_or(false);
            let ts = probe_tailscale_status();
            let port = tcp_local_port(&tls_stream).unwrap_or(47989);
            let lan_addrs = detect_lan_ipv4_addrs()
                .into_iter()
                .map(|ip| format!("{ip}:{port}"))
                .collect();
            let resp = SignalingMessage::PairInfoResponse {
                v: PROTOCOL_VERSION,
                host_id: state.identity.device_id,
                host_name: state.identity.name.clone(),
                ed25519_pub: state.identity.public_key_b64(),
                mac_addrs: detect_mac_addresses(),
                lan_addrs,
                tailscale_ip: ts.self_ip,
                magic_dns: ts.self_dns_name,
                pairing_active,
                host_version: Some(env!("CARGO_PKG_VERSION").to_string()),
            };
            write_msg(&mut tls_stream, &resp).await?;
            return Ok(());
        }
        SignalingMessage::HealthPing { ts_unix_ms } => {
            let pong = SignalingMessage::HealthPong {
                host_id: state.identity.device_id,
                name: state.identity.name.clone(),
                os: current_os_name().to_string(),
                ts_unix_ms,
                host_version: Some(env!("CARGO_PKG_VERSION").to_string()),
            };
            write_msg(&mut tls_stream, &pong).await?;
            return Ok(());
        }
        SignalingMessage::PairRequest {
            v,
            client_id,
            client_name,
            client_pub_b64,
            pair_token,
            signature,
        } => {
            if v != PROTOCOL_VERSION {
                write_msg(
                    &mut tls_stream,
                    &SignalingMessage::PairRejected {
                        reason: format!("unsupported version {v}"),
                    },
                )
                .await?;
                return Ok(());
            }

            let normalized_code = normalize_pair_code(&pair_token);
            let now = unix_timestamp_now();
            let (matched_token, reject_reason) = {
                let mut guard = state.pair_token.write().await;
                match guard.as_mut() {
                    Some(t) if t.expires_at >= now => {
                        if t.token_b64 == pair_token {
                            (Some(t.token_b64.clone()), None)
                        } else if normalized_code.len() == 6 && t.short_code == normalized_code {
                            (Some(t.short_code.clone()), None)
                        } else {
                            t.failed_attempts = t.failed_attempts.saturating_add(1);
                            if t.failed_attempts >= 5 {
                                *guard = None;
                                (
                                    None,
                                    Some("too many failed pairing attempts; refresh pair code on host"),
                                )
                            } else {
                                (None, Some("invalid or expired pairing code/token"))
                            }
                        }
                    }
                    _ => (None, Some("invalid or expired pairing code/token")),
                }
            };

            let Some(canonical_token) = matched_token else {
                write_msg(
                    &mut tls_stream,
                    &SignalingMessage::PairRejected {
                        reason: reject_reason
                            .unwrap_or("invalid or expired pairing code/token")
                            .into(),
                    },
                )
                .await?;
                return Ok(());
            };

            if verify_pair_request(
                &client_pub_b64,
                &canonical_token,
                &tls_fp,
                state.identity.device_id,
                client_id,
                &signature,
            )
            .is_err()
            {
                write_msg(
                    &mut tls_stream,
                    &SignalingMessage::PairRejected {
                        reason: "invalid Ed25519 pairing signature".into(),
                    },
                )
                .await?;
                return Ok(());
            }

            let peer = PeerRecord {
                device_id: client_id,
                name: client_name.clone(),
                ed25519_pub_b64: client_pub_b64,
                mac_addrs: vec![],
                lan_addrs: vec![peer_addr.ip().to_string()],
                tailscale_ip: None,
                magic_dns: None,
                paired_at_unix: unix_timestamp_now(),
            };
            state.store.upsert_peer(peer)?;
            // Single-use pairing token: clear after successful pairing.
            *state.pair_token.write().await = None;

            let host_sig = state.identity.sign_pair_request(
                &canonical_token,
                &tls_fp,
                state.identity.device_id,
            );
            write_msg(
                &mut tls_stream,
                &SignalingMessage::PairAck {
                    v: PROTOCOL_VERSION,
                    host_id: state.identity.device_id,
                    host_name: state.identity.name.clone(),
                    host_pub_b64: state.identity.public_key_b64(),
                    accepted: true,
                    signature: host_sig,
                },
            )
            .await?;
            tracing::info!("Paired new client '{client_name}' ({client_id}) from {peer_addr}");
            return Ok(());
        }
        SignalingMessage::AuthHello {
            v,
            client_id,
            client_nonce,
        } => {
            if v != PROTOCOL_VERSION {
                write_msg(
                    &mut tls_stream,
                    &SignalingMessage::AuthRejected {
                        reason: "unsupported protocol version".into(),
                    },
                )
                .await?;
                return Ok(());
            }
            let Some(peer) = state.store.get_peer(&client_id) else {
                tracing::warn!("Rejected unpaired client {client_id} from {peer_addr}");
                write_msg(
                    &mut tls_stream,
                    &SignalingMessage::AuthRejected {
                        reason: "device is not paired".into(),
                    },
                )
                .await?;
                return Ok(());
            };

            let host_nonce = random_nonce_b64(32);
            let host_sig = state
                .identity
                .sign_auth_host(&client_nonce, &host_nonce, &tls_fp);
            write_msg(
                &mut tls_stream,
                &SignalingMessage::AuthChallenge {
                    v: PROTOCOL_VERSION,
                    host_id: state.identity.device_id,
                    host_nonce: host_nonce.clone(),
                    signature: host_sig,
                },
            )
            .await?;

            let Some(SignalingMessage::AuthVerify { signature }) =
                read_msg(&mut tls_stream).await?
            else {
                return Ok(());
            };

            if verify_auth_client(
                &peer.ed25519_pub_b64,
                &client_nonce,
                &host_nonce,
                &tls_fp,
                &signature,
            )
            .is_err()
            {
                write_msg(
                    &mut tls_stream,
                    &SignalingMessage::AuthRejected {
                        reason: "client signature verification failed".into(),
                    },
                )
                .await?;
                return Ok(());
            }

            write_msg(
                &mut tls_stream,
                &SignalingMessage::AuthOk {
                    host_name: state.identity.name.clone(),
                    os: current_os_name().to_string(),
                    host_version: Some(env!("CARGO_PKG_VERSION").to_string()),
                },
            )
            .await?;

            handle_authenticated_session(
                tls_stream,
                &state,
                &peer,
                &client_nonce,
                &host_nonce,
            )
            .await?;
        }
        _ => {
            write_msg(
                &mut tls_stream,
                &SignalingMessage::AuthRejected {
                    reason: "authentication required".into(),
                },
            )
            .await?;
        }
    }

    Ok(())
}

async fn handle_authenticated_session<S>(
    stream: S,
    state: &SignalingState,
    peer: &PeerRecord,
    client_nonce: &str,
    host_nonce: &str,
) -> Result<()>
where
    S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send + 'static,
{
    let mut webrtc_session: Option<HostWebRtcSession> = None;
    let (ice_tx, mut ice_rx) = mpsc::channel::<(String, Option<String>, Option<u16>)>(32);
    let (mut rd, mut wr) = tokio::io::split(stream);
    let (msg_tx, mut msg_rx) = mpsc::channel::<Result<Option<SignalingMessage>>>(32);

    // Dedicated frame reader prevents `tokio::select!` from cancelling `read_msg` mid-frame.
    let reader_task = tokio::spawn(async move {
        loop {
            match read_msg(&mut rd).await {
                Ok(Some(msg)) => {
                    if msg_tx.send(Ok(Some(msg))).await.is_err() {
                        break;
                    }
                }
                Ok(None) => {
                    let _ = msg_tx.send(Ok(None)).await;
                    break;
                }
                Err(e) => {
                    let _ = msg_tx.send(Err(e.into())).await;
                    break;
                }
            }
        }
    });

    loop {
        tokio::select! {
            Some((candidate, sdp_mid, sdp_mline_index)) = ice_rx.recv() => {
                write_msg(
                    &mut wr,
                    &SignalingMessage::IceCandidate {
                        candidate,
                        sdp_mid,
                        sdp_mline_index,
                    },
                ).await?;
            }
            incoming = msg_rx.recv() => {
                let Some(res) = incoming else {
                    break;
                };
                let Some(msg) = res? else {
                    break;
                };
                match msg {
                    SignalingMessage::WakeRequest(req) => {
                        let mut guard = state.replay_guard.lock().await;
                        let ack = match verify_wol_request(
                            &req,
                            &peer.ed25519_pub_b64,
                            unix_timestamp_now(),
                            &mut guard,
                        ) {
                            Ok(()) => {
                                match send_magic_packet(&req.target_mac, &req.broadcast_ip, 9) {
                                    Ok(()) => {
                                        tracing::info!(
                                            "WoL dispatched for target={} mac={} bcast={} requested_by={}",
                                            req.target_host_id,
                                            req.target_mac,
                                            req.broadcast_ip,
                                            peer.name
                                        );
                                        let message = format!(
                                            "Magic packet broadcast for {} to {}",
                                            req.target_mac, req.broadcast_ip
                                        );
                                        SignalingMessage::WakeAck {
                                            dispatched: true,
                                            target_mac: req.target_mac,
                                            message,
                                        }
                                    }
                                    Err(e) => {
                                        tracing::warn!(
                                            "WoL send failed for mac={} bcast={}: {e}",
                                            req.target_mac,
                                            req.broadcast_ip
                                        );
                                        SignalingMessage::WakeAck {
                                            dispatched: false,
                                            target_mac: req.target_mac,
                                            message: format!("WoL send failed: {e}"),
                                        }
                                    }
                                }
                            }
                            Err(e) => {
                                tracing::warn!(
                                    "WoL rejected for target={} mac={} from {}: {e}",
                                    req.target_host_id,
                                    req.target_mac,
                                    peer.name
                                );
                                SignalingMessage::WakeAck {
                                    dispatched: false,
                                    target_mac: req.target_mac,
                                    message: format!("WoL rejected: {e}"),
                                }
                            }
                        };
                        write_msg(&mut wr, &ack).await?;
                    }
                    SignalingMessage::SdpOffer { sdp, dtls_fingerprint, signature } => {
                        if state.headless_proxy_only {
                            write_msg(&mut wr, &SignalingMessage::AuthRejected {
                                reason: "host is running in headless WoL proxy mode".into(),
                            }).await?;
                            continue;
                        }
                        if verify_sdp_envelope(
                            &peer.ed25519_pub_b64,
                            client_nonce,
                            host_nonce,
                            &dtls_fingerprint,
                            &sdp,
                            &signature,
                        ).is_err() {
                            write_msg(&mut wr, &SignalingMessage::AuthRejected {
                                reason: "SDP signature invalid".into(),
                            }).await?;
                            continue;
                        }
                        let sess = HostWebRtcSession::create(
                            create_default_capturer(),
                            create_default_injector(),
                            ice_tx.clone(),
                        ).await?;
                        let (answer_sdp, answer_fp) = sess.accept_offer_create_answer(&sdp).await?;
                        let answer_sig = state.identity.sign_sdp_envelope(
                            client_nonce,
                            host_nonce,
                            &answer_fp,
                            &answer_sdp,
                        );
                        write_msg(&mut wr, &SignalingMessage::SdpAnswer {
                            sdp: answer_sdp,
                            dtls_fingerprint: answer_fp,
                            signature: answer_sig,
                        }).await?;
                        webrtc_session = Some(sess);
                    }
                    SignalingMessage::IceCandidate { candidate, sdp_mid, sdp_mline_index } => {
                        if let Some(sess) = webrtc_session.as_ref() {
                            let _ = sess.add_ice_candidate(candidate, sdp_mid, sdp_mline_index).await;
                        }
                    }
                    _ => {}
                }
            }
        }
    }

    reader_task.abort();
    if let Some(sess) = webrtc_session {
        sess.close().await;
    }
    Ok(())
}

fn tcp_local_port(stream: &tokio_rustls::server::TlsStream<TcpStream>) -> Option<u16> {
    stream.get_ref().0.local_addr().ok().map(|a| a.port())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn stalled_tls_client_times_out_promptly() {
        let tls = build_ephemeral_tls().expect("ephemeral TLS");
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let addr = listener.local_addr().expect("local_addr");
        let _client = TcpStream::connect(addr).await.expect("connect");
        let (server_tcp, peer_addr) = listener.accept().await.expect("accept");

        let tmp = std::env::temp_dir().join(format!("pd_sig_test_{}", uuid::Uuid::new_v4()));
        let store = PeerStore::open(tmp.clone()).expect("temp store");
        let state = SignalingState {
            identity: DeviceIdentity::generate("TestHost"),
            store,
            pair_token: Arc::new(RwLock::new(None)),
            replay_guard: Arc::new(Mutex::new(ReplayGuard::default())),
            headless_proxy_only: true,
        };

        let res = handle_connection_with_timeout(
            server_tcp,
            peer_addr,
            tls.acceptor,
            tls.cert_fingerprint_hex,
            state,
            Duration::from_millis(80),
        )
        .await;
        let _ = std::fs::remove_dir_all(&tmp);
        assert!(res.is_err(), "expected timeout error for stalled TLS peer");
        assert!(res.unwrap_err().to_string().contains("timed out"));
    }
}
