use thiserror::Error;

#[derive(Debug, Error)]
pub enum ProtocolError {
    #[error("unsupported protocol version: {0}")]
    UnsupportedVersion(u32),

    #[error("invalid base64 payload: {0}")]
    InvalidBase64(#[from] base64::DecodeError),

    #[error("json serialization error: {0}")]
    Json(#[from] serde_json::Error),

    #[error("invalid ed25519 key or signature")]
    InvalidSignature,

    #[error("pairing token expired or invalid")]
    PairingExpired,

    #[error("unknown or unpaired peer device: {0}")]
    UnpairedDevice(String),

    #[error("wake request timestamp outside allowed window")]
    StaleTimestamp,

    #[error("wake request nonce replay detected")]
    ReplayDetected,

    #[error("invalid MAC address format: {0}")]
    InvalidMacAddress(String),

    #[error("invalid configuration schema: {0}")]
    InvalidConfig(String),
}
