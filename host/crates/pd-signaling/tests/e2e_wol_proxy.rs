use std::net::UdpSocket;
use std::sync::Arc;
use std::time::Duration;

use pd_protocol::auth::{
    random_nonce_b64, sha256_hex, unix_timestamp_now, verify_auth_host, PROTOCOL_VERSION,
};
use pd_protocol::messages::WakeRequest;
use pd_protocol::{DeviceIdentity, ReplayGuard, SignalingMessage};
use pd_signaling::framing::{read_msg, write_msg};
use pd_signaling::{build_ephemeral_tls, run_signaling_listener, SignalingState};
use pd_system::PeerStore;
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{DigitallySignedStruct, SignatureScheme};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{Mutex, RwLock};
use tokio_rustls::TlsConnector;
use uuid::Uuid;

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
        if let Ok(mut g) = self.seen_fp.try_lock() {
            *g = Some(sha256_hex(end_entity.as_ref()));
        }
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        _: &[u8],
        _: &CertificateDer<'_>,
        _: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        Ok(HandshakeSignatureValid::assertion())
    }

    fn verify_tls13_signature(
        &self,
        _: &[u8],
        _: &CertificateDer<'_>,
        _: &DigitallySignedStruct,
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
) -> (tokio_rustls::client::TlsStream<TcpStream>, String) {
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
async fn e2e_headless_wol_proxy_dispatches_and_blocks_replay() {
    let temp_dir = std::env::temp_dir().join(format!("pd_wol_e2e_{}", Uuid::new_v4()));
    let store = PeerStore::open(&temp_dir).unwrap();
    let proxy_identity = store.load_or_create_identity("Pi-WoL-Proxy").unwrap();

    let state = SignalingState {
        identity: proxy_identity.clone(),
        store: store.clone(),
        pair_token: Arc::new(RwLock::new(None)),
        replay_guard: Arc::new(Mutex::new(ReplayGuard::default())),
        headless_proxy_only: true,
    };
    let tok = state.rotate_pair_token(300);

    let tls = build_ephemeral_tls().unwrap();
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server = tokio::spawn(run_signaling_listener(listener, tls, state));

    let client = DeviceIdentity::generate("Phone");

    // 1. Pair client with proxy
    {
        let (mut tls_stream, fp) = connect_tls(addr).await;
        let sig = client.sign_pair_request(&tok.token_b64, &fp, proxy_identity.device_id);
        write_msg(
            &mut tls_stream,
            &SignalingMessage::PairRequest {
                v: PROTOCOL_VERSION,
                client_id: client.device_id,
                client_name: client.name.clone(),
                client_pub_b64: client.public_key_b64(),
                pair_token: tok.token_b64.clone(),
                signature: sig,
            },
        )
        .await
        .unwrap();
        let ack = read_msg(&mut tls_stream).await.unwrap().unwrap();
        assert!(matches!(ack, SignalingMessage::PairAck { accepted: true, .. }));
    }

    // 2. Authenticate with proxy
    let (mut tls_stream, fp) = connect_tls(addr).await;
    let c_nonce = random_nonce_b64(32);
    write_msg(
        &mut tls_stream,
        &SignalingMessage::AuthHello {
            v: PROTOCOL_VERSION,
            client_id: client.device_id,
            client_nonce: c_nonce.clone(),
        },
    )
    .await
    .unwrap();
    let SignalingMessage::AuthChallenge {
        host_nonce,
        signature,
        ..
    } = read_msg(&mut tls_stream).await.unwrap().unwrap()
    else {
        panic!("expected auth_challenge");
    };
    verify_auth_host(
        &proxy_identity.public_key_b64(),
        &c_nonce,
        &host_nonce,
        &fp,
        &signature,
    )
    .unwrap();
    let c_sig = client.sign_auth_client(&c_nonce, &host_nonce, &fp);
    write_msg(&mut tls_stream, &SignalingMessage::AuthVerify { signature: c_sig })
        .await
        .unwrap();
    assert!(matches!(
        read_msg(&mut tls_stream).await.unwrap().unwrap(),
        SignalingMessage::AuthOk { .. }
    ));

    // 3. Headless proxy must reject SdpOffer streaming requests
    write_msg(
        &mut tls_stream,
        &SignalingMessage::SdpOffer {
            sdp: "v=0".into(),
            dtls_fingerprint: "sha-256 AA".into(),
            signature: "sig".into(),
        },
    )
    .await
    .unwrap();
    let rej = read_msg(&mut tls_stream).await.unwrap().unwrap();
    assert!(matches!(rej, SignalingMessage::AuthRejected { .. }));

    // 4. Signed WakeRequest succeeds and replay is rejected
    let now = unix_timestamp_now();
    let target_id = Uuid::new_v4();
    let mac = "AA:BB:CC:DD:EE:FF";
    let bcast = "127.0.0.1";
    let nonce = random_nonce_b64(16);
    let wol_sig = client.sign_wol_request(target_id, mac, bcast, now, &nonce);

    // Note: proxy sends UDP to port 9 (discard), which succeeds cleanly on localhost without root.
    let wake_req = WakeRequest {
        v: PROTOCOL_VERSION,
        requester_id: client.device_id,
        target_host_id: target_id,
        target_mac: mac.into(),
        broadcast_ip: bcast.into(),
        timestamp: now,
        nonce,
        signature: wol_sig,
    };

    write_msg(&mut tls_stream, &SignalingMessage::WakeRequest(wake_req.clone()))
        .await
        .unwrap();
    let ack = read_msg(&mut tls_stream).await.unwrap().unwrap();
    assert!(matches!(
        ack,
        SignalingMessage::WakeAck {
            dispatched: true,
            ..
        }
    ));

    // Replay same WakeRequest -> must be rejected
    write_msg(&mut tls_stream, &SignalingMessage::WakeRequest(wake_req))
        .await
        .unwrap();
    let replay_ack = read_msg(&mut tls_stream).await.unwrap().unwrap();
    assert!(matches!(
        replay_ack,
        SignalingMessage::WakeAck {
            dispatched: false,
            ..
        }
    ));

    let _ = UdpSocket::bind("127.0.0.1:0");
    let _ = Duration::from_millis(1);
    server.abort();
    let _ = std::fs::remove_dir_all(&temp_dir);
}
