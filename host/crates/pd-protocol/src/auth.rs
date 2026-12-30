use std::collections::{HashMap, VecDeque};
use std::time::{SystemTime, UNIX_EPOCH};

use base64::{engine::general_purpose::STANDARD as B64, Engine};
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use rand::rngs::OsRng;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::error::ProtocolError;
use crate::messages::WakeRequest;

pub const PROTOCOL_VERSION: u32 = 1;
pub const WOL_TIMESTAMP_WINDOW_SECS: i64 = 60;

/// Persistent local device identity backed by an Ed25519 signing key.
#[derive(Clone)]
pub struct DeviceIdentity {
    pub device_id: Uuid,
    pub name: String,
    signing_key: SigningKey,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StoredIdentity {
    pub device_id: Uuid,
    pub name: String,
    pub secret_key_b64: String,
}

/// Pinned public record for a paired remote device.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PeerRecord {
    pub device_id: Uuid,
    pub name: String,
    pub ed25519_pub_b64: String,
    pub mac_addrs: Vec<String>,
    pub lan_addrs: Vec<String>,
    pub tailscale_ip: Option<String>,
    pub magic_dns: Option<String>,
    pub paired_at_unix: i64,
}

impl DeviceIdentity {
    pub fn generate(name: impl Into<String>) -> Self {
        let mut csprng = OsRng;
        let signing_key = SigningKey::generate(&mut csprng);
        Self {
            device_id: Uuid::new_v4(),
            name: name.into(),
            signing_key,
        }
    }

    pub fn from_stored(stored: &StoredIdentity) -> Result<Self, ProtocolError> {
        let raw = B64.decode(&stored.secret_key_b64)?;
        let bytes: [u8; 32] = raw
            .try_into()
            .map_err(|_| ProtocolError::InvalidSignature)?;
        let signing_key = SigningKey::from_bytes(&bytes);
        Ok(Self {
            device_id: stored.device_id,
            name: stored.name.clone(),
            signing_key,
        })
    }

    pub fn to_stored(&self) -> StoredIdentity {
        StoredIdentity {
            device_id: self.device_id,
            name: self.name.clone(),
            secret_key_b64: B64.encode(self.signing_key.to_bytes()),
        }
    }

    pub fn public_key_b64(&self) -> String {
        B64.encode(self.signing_key.verifying_key().to_bytes())
    }

    pub fn verifying_key(&self) -> VerifyingKey {
        self.signing_key.verifying_key()
    }

    pub fn sign_bytes(&self, payload: &[u8]) -> String {
        let sig = self.signing_key.sign(payload);
        B64.encode(sig.to_bytes())
    }

    pub fn sign_pair_request(
        &self,
        pair_token_b64: &str,
        tls_fp_hex: &str,
        host_id: Uuid,
    ) -> String {
        let msg = pair_request_transcript(pair_token_b64, tls_fp_hex, host_id, self.device_id);
        self.sign_bytes(&msg)
    }

    pub fn sign_auth_host(
        &self,
        client_nonce_b64: &str,
        host_nonce_b64: &str,
        tls_fp_hex: &str,
    ) -> String {
        let msg = auth_transcript(
            b"PD-AUTH-HOST-V1",
            client_nonce_b64,
            host_nonce_b64,
            tls_fp_hex,
        );
        self.sign_bytes(&msg)
    }

    pub fn sign_auth_client(
        &self,
        client_nonce_b64: &str,
        host_nonce_b64: &str,
        tls_fp_hex: &str,
    ) -> String {
        let msg = auth_transcript(
            b"PD-AUTH-CLIENT-V1",
            client_nonce_b64,
            host_nonce_b64,
            tls_fp_hex,
        );
        self.sign_bytes(&msg)
    }

    pub fn sign_sdp_envelope(
        &self,
        client_nonce_b64: &str,
        host_nonce_b64: &str,
        dtls_fingerprint: &str,
        sdp: &str,
    ) -> String {
        let msg = sdp_transcript(client_nonce_b64, host_nonce_b64, dtls_fingerprint, sdp);
        self.sign_bytes(&msg)
    }

    pub fn sign_wol_request(
        &self,
        target_host_id: Uuid,
        target_mac: &str,
        broadcast_ip: &str,
        timestamp: i64,
        nonce_b64: &str,
    ) -> String {
        let msg = wol_transcript(
            self.device_id,
            target_host_id,
            target_mac,
            broadcast_ip,
            timestamp,
            nonce_b64,
        );
        self.sign_bytes(&msg)
    }
}

pub fn decode_verifying_key(pub_b64: &str) -> Result<VerifyingKey, ProtocolError> {
    let raw = B64.decode(pub_b64)?;
    let bytes: [u8; 32] = raw
        .try_into()
        .map_err(|_| ProtocolError::InvalidSignature)?;
    VerifyingKey::from_bytes(&bytes).map_err(|_| ProtocolError::InvalidSignature)
}

pub fn verify_ed25519(
    pub_b64: &str,
    payload: &[u8],
    sig_b64: &str,
) -> Result<(), ProtocolError> {
    let vk = decode_verifying_key(pub_b64)?;
    let raw_sig = B64.decode(sig_b64)?;
    let sig_bytes: [u8; 64] = raw_sig
        .try_into()
        .map_err(|_| ProtocolError::InvalidSignature)?;
    let sig = Signature::from_bytes(&sig_bytes);
    vk.verify(payload, &sig)
        .map_err(|_| ProtocolError::InvalidSignature)
}

pub fn verify_pair_request(
    client_pub_b64: &str,
    pair_token_b64: &str,
    tls_fp_hex: &str,
    host_id: Uuid,
    client_id: Uuid,
    sig_b64: &str,
) -> Result<(), ProtocolError> {
    let msg = pair_request_transcript(pair_token_b64, tls_fp_hex, host_id, client_id);
    verify_ed25519(client_pub_b64, &msg, sig_b64)
}

pub fn verify_auth_host(
    host_pub_b64: &str,
    client_nonce_b64: &str,
    host_nonce_b64: &str,
    tls_fp_hex: &str,
    sig_b64: &str,
) -> Result<(), ProtocolError> {
    let msg = auth_transcript(
        b"PD-AUTH-HOST-V1",
        client_nonce_b64,
        host_nonce_b64,
        tls_fp_hex,
    );
    verify_ed25519(host_pub_b64, &msg, sig_b64)
}

pub fn verify_auth_client(
    client_pub_b64: &str,
    client_nonce_b64: &str,
    host_nonce_b64: &str,
    tls_fp_hex: &str,
    sig_b64: &str,
) -> Result<(), ProtocolError> {
    let msg = auth_transcript(
        b"PD-AUTH-CLIENT-V1",
        client_nonce_b64,
        host_nonce_b64,
        tls_fp_hex,
    );
    verify_ed25519(client_pub_b64, &msg, sig_b64)
}

pub fn verify_sdp_envelope(
    peer_pub_b64: &str,
    client_nonce_b64: &str,
    host_nonce_b64: &str,
    dtls_fingerprint: &str,
    sdp: &str,
    sig_b64: &str,
) -> Result<(), ProtocolError> {
    let msg = sdp_transcript(client_nonce_b64, host_nonce_b64, dtls_fingerprint, sdp);
    verify_ed25519(peer_pub_b64, &msg, sig_b64)
}

pub fn verify_wol_request(
    req: &WakeRequest,
    requester_pub_b64: &str,
    now_unix: i64,
    replay_guard: &mut ReplayGuard,
) -> Result<(), ProtocolError> {
    if req.v != PROTOCOL_VERSION {
        return Err(ProtocolError::UnsupportedVersion(req.v));
    }
    if (now_unix - req.timestamp).abs() > WOL_TIMESTAMP_WINDOW_SECS {
        return Err(ProtocolError::StaleTimestamp);
    }
    if !replay_guard.check_and_insert(&req.nonce, now_unix) {
        return Err(ProtocolError::ReplayDetected);
    }
    let msg = wol_transcript(
        req.requester_id,
        req.target_host_id,
        &req.target_mac,
        &req.broadcast_ip,
        req.timestamp,
        &req.nonce,
    );
    verify_ed25519(requester_pub_b64, &msg, &req.signature)
}

pub fn random_nonce_b64(len: usize) -> String {
    let mut buf = vec![0u8; len];
    OsRng.fill_bytes(&mut buf);
    B64.encode(buf)
}

pub fn random_pair_code_6() -> String {
    let mut buf = [0u8; 4];
    OsRng.fill_bytes(&mut buf);
    let val = u32::from_le_bytes(buf) % 1_000_000;
    format!("{val:06}")
}

pub fn normalize_pair_code(raw: &str) -> String {
    raw.chars().filter(|c| c.is_ascii_digit()).collect()
}

pub fn sha256_hex(data: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(data);
    hasher
        .finalize()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

pub fn unix_timestamp_now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Hard upper bound on tracked nonces inside the replay window to prevent
/// unbounded memory growth under burst/flood traffic.
pub const MAX_REPLAY_ENTRIES: usize = 4096;

/// Sliding-window nonce replay protector for signed Wake-on-LAN requests.
#[derive(Debug, Default)]
pub struct ReplayGuard {
    seen: HashMap<String, i64>,
    order: VecDeque<(String, i64)>,
}

impl ReplayGuard {
    pub fn check_and_insert(&mut self, nonce: &str, now_unix: i64) -> bool {
        self.evict_expired(now_unix);
        if self.seen.contains_key(nonce) || self.seen.len() >= MAX_REPLAY_ENTRIES {
            return false;
        }
        let key = nonce.to_string();
        self.seen.insert(key.clone(), now_unix);
        self.order.push_back((key, now_unix));
        true
    }

    pub fn len(&self) -> usize {
        self.seen.len()
    }

    pub fn is_empty(&self) -> bool {
        self.seen.is_empty()
    }

    fn evict_expired(&mut self, now_unix: i64) {
        while let Some((front_nonce, ts)) = self.order.front() {
            if now_unix - *ts > WOL_TIMESTAMP_WINDOW_SECS * 2 {
                let n = front_nonce.clone();
                self.order.pop_front();
                self.seen.remove(&n);
            } else {
                break;
            }
        }
    }
}

fn pair_request_transcript(
    pair_token_b64: &str,
    tls_fp_hex: &str,
    host_id: Uuid,
    client_id: Uuid,
) -> Vec<u8> {
    let mut out = Vec::with_capacity(160);
    out.extend_from_slice(b"PD-PAIR-V1|");
    out.extend_from_slice(pair_token_b64.as_bytes());
    out.push(b'|');
    out.extend_from_slice(tls_fp_hex.as_bytes());
    out.push(b'|');
    out.extend_from_slice(host_id.to_string().as_bytes());
    out.push(b'|');
    out.extend_from_slice(client_id.to_string().as_bytes());
    out
}

fn auth_transcript(
    domain: &[u8],
    client_nonce_b64: &str,
    host_nonce_b64: &str,
    tls_fp_hex: &str,
) -> Vec<u8> {
    let mut out = Vec::with_capacity(160);
    out.extend_from_slice(domain);
    out.push(b'|');
    out.extend_from_slice(client_nonce_b64.as_bytes());
    out.push(b'|');
    out.extend_from_slice(host_nonce_b64.as_bytes());
    out.push(b'|');
    out.extend_from_slice(tls_fp_hex.as_bytes());
    out
}

fn sdp_transcript(
    client_nonce_b64: &str,
    host_nonce_b64: &str,
    dtls_fingerprint: &str,
    sdp: &str,
) -> Vec<u8> {
    let sdp_hash = sha256_hex(sdp.as_bytes());
    let mut out = Vec::with_capacity(192);
    out.extend_from_slice(b"PD-SDP-V1|");
    out.extend_from_slice(client_nonce_b64.as_bytes());
    out.push(b'|');
    out.extend_from_slice(host_nonce_b64.as_bytes());
    out.push(b'|');
    out.extend_from_slice(dtls_fingerprint.as_bytes());
    out.push(b'|');
    out.extend_from_slice(sdp_hash.as_bytes());
    out
}

fn wol_transcript(
    requester_id: Uuid,
    target_host_id: Uuid,
    target_mac: &str,
    broadcast_ip: &str,
    timestamp: i64,
    nonce_b64: &str,
) -> Vec<u8> {
    let mut out = Vec::with_capacity(160);
    out.extend_from_slice(b"PD-WOL-V1|");
    out.extend_from_slice(requester_id.to_string().as_bytes());
    out.push(b'|');
    out.extend_from_slice(target_host_id.to_string().as_bytes());
    out.push(b'|');
    out.extend_from_slice(target_mac.to_ascii_uppercase().as_bytes());
    out.push(b'|');
    out.extend_from_slice(broadcast_ip.as_bytes());
    out.push(b'|');
    out.extend_from_slice(&timestamp.to_le_bytes());
    out.push(b'|');
    out.extend_from_slice(nonce_b64.as_bytes());
    out
}
