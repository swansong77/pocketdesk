use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::auth::{decode_verifying_key, PROTOCOL_VERSION};
use crate::error::ProtocolError;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct HostEndpoints {
    pub lan: Vec<String>,
    pub tailscale_ip: Option<String>,
    pub magic_dns: Option<String>,
}

/// QR code payload presented by the host agent for one-time device pairing.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct QrPairingPayload {
    pub v: u32,
    pub host_id: Uuid,
    pub name: String,
    pub ed25519_pub: String,
    pub endpoints: HostEndpoints,
    pub mac_addrs: Vec<String>,
    pub pair_token: String,
    pub exp: i64,
}

impl QrPairingPayload {
    pub fn to_qr_json(&self) -> Result<String, ProtocolError> {
        Ok(serde_json::to_string(self)?)
    }

    pub fn from_qr_json(raw: &str, now_unix: i64) -> Result<Self, ProtocolError> {
        let parsed: Self = serde_json::from_str(raw)?;
        parsed.validate(now_unix)?;
        Ok(parsed)
    }

    pub fn validate(&self, now_unix: i64) -> Result<(), ProtocolError> {
        if self.v != PROTOCOL_VERSION {
            return Err(ProtocolError::UnsupportedVersion(self.v));
        }
        if self.exp < now_unix {
            return Err(ProtocolError::PairingExpired);
        }
        decode_verifying_key(&self.ed25519_pub)?;
        for mac in &self.mac_addrs {
            parse_mac_bytes(mac)?;
        }
        Ok(())
    }
}

pub fn parse_mac_bytes(mac: &str) -> Result<[u8; 6], ProtocolError> {
    let cleaned: String = mac
        .chars()
        .filter(|c| *c != ':' && *c != '-' && *c != '.')
        .collect();
    if cleaned.len() != 12 {
        return Err(ProtocolError::InvalidMacAddress(mac.to_string()));
    }
    let mut bytes = [0u8; 6];
    for (i, slot) in bytes.iter_mut().enumerate() {
        let hex_pair = &cleaned[i * 2..i * 2 + 2];
        *slot = u8::from_str_radix(hex_pair, 16)
            .map_err(|_| ProtocolError::InvalidMacAddress(mac.to_string()))?;
    }
    Ok(bytes)
}
