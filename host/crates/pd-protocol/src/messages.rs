use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum SignalingMessage {
    PairInfoRequest,
    PairInfoResponse {
        v: u32,
        host_id: Uuid,
        host_name: String,
        ed25519_pub: String,
        mac_addrs: Vec<String>,
        lan_addrs: Vec<String>,
        tailscale_ip: Option<String>,
        magic_dns: Option<String>,
        pairing_active: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        host_version: Option<String>,
    },
    PairRequest {
        v: u32,
        client_id: Uuid,
        client_name: String,
        client_pub_b64: String,
        pair_token: String,
        signature: String,
    },
    PairAck {
        v: u32,
        host_id: Uuid,
        host_name: String,
        host_pub_b64: String,
        accepted: bool,
        signature: String,
    },
    PairRejected {
        reason: String,
    },
    AuthHello {
        v: u32,
        client_id: Uuid,
        client_nonce: String,
    },
    AuthChallenge {
        v: u32,
        host_id: Uuid,
        host_nonce: String,
        signature: String,
    },
    AuthVerify {
        signature: String,
    },
    AuthOk {
        host_name: String,
        os: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        host_version: Option<String>,
    },
    AuthRejected {
        reason: String,
    },
    SdpOffer {
        sdp: String,
        dtls_fingerprint: String,
        signature: String,
    },
    SdpAnswer {
        sdp: String,
        dtls_fingerprint: String,
        signature: String,
    },
    IceCandidate {
        candidate: String,
        sdp_mid: Option<String>,
        sdp_mline_index: Option<u16>,
    },
    WakeRequest(WakeRequest),
    WakeAck {
        dispatched: bool,
        target_mac: String,
        message: String,
    },
    HealthPing {
        ts_unix_ms: i64,
    },
    HealthPong {
        host_id: Uuid,
        name: String,
        os: String,
        ts_unix_ms: i64,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        host_version: Option<String>,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct WakeRequest {
    pub v: u32,
    pub requester_id: Uuid,
    pub target_host_id: Uuid,
    pub target_mac: String,
    pub broadcast_ip: String,
    pub timestamp: i64,
    pub nonce: String,
    pub signature: String,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum MouseButtonKind {
    Left,
    Right,
    Middle,
    Back,
    Forward,
}

/// Sent over `input_unreliable` (moves/scrolls) and `input_reliable` (clicks/keys).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum InputMessage {
    PointerMove {
        dx: f32,
        dy: f32,
    },
    PointerAbs {
        /// Normalized coordinates in [0.0, 1.0] across the active monitor.
        x: f32,
        y: f32,
        monitor_id: Option<String>,
    },
    MouseButton {
        button: MouseButtonKind,
        down: bool,
    },
    Scroll {
        dx: f32,
        dy: f32,
    },
    KeyEvent {
        /// Standard USB HID / DOM key code name (e.g. "KeyC", "ControlLeft", "F4").
        code: String,
        down: bool,
        modifiers: u8,
    },
    TextInput {
        text: String,
    },
    ModifierReset,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct MonitorInfo {
    pub id: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub refresh_hz: u32,
    pub is_primary: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct AppEntry {
    pub id: String,
    pub name: String,
    pub executable: String,
    pub icon_png_b64: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct AppCommand {
    pub id: String,
    pub label: String,
    pub keys: Vec<String>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum PowerAction {
    Lock,
    Sleep,
    Restart,
    Shutdown,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum ControlMessage {
    ListMonitors,
    MonitorsList {
        monitors: Vec<MonitorInfo>,
        active_id: String,
    },
    SelectMonitor {
        monitor_id: String,
    },
    RequestKeyframe,
    WakeDisplay,
    SleepDisplay,
    SetKeepAwake {
        enabled: bool,
    },
    HostSpecialAck {
        command: String,
        ok: bool,
        message: String,
    },
    SetStreamQuality {
        target_fps: u32,
        max_bitrate_kbps: u32,
        max_width: Option<u32>,
    },
    ListApps,
    AppsList {
        apps: Vec<AppEntry>,
    },
    LaunchApp {
        app_id_or_command: String,
    },
    FocusedAppChanged {
        app_id: String,
        title: String,
        executable: String,
    },
    GetAppCommands {
        executable: String,
    },
    AppCommandsList {
        executable: String,
        commands: Vec<AppCommand>,
    },
    SetAudioMute {
        muted: bool,
    },
    BiometricUnlock {
        password: String,
    },
    ClipboardSync {
        text: String,
    },
    ClipboardPull,
    PowerCommand {
        action: PowerAction,
        confirmed: bool,
    },
    PowerAck {
        action: PowerAction,
        accepted: bool,
        message: String,
    },
    StatsReport {
        fps: f32,
        bitrate_kbps: u32,
        encode_ms: f32,
        codec: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        host_version: Option<String>,
    },
    FileTransferHeader {
        transfer_id: Uuid,
        filename: String,
        total_bytes: u64,
        sha256_hex: String,
    },
    FileTransferChunk {
        transfer_id: Uuid,
        offset: u64,
        data_b64: String,
        eof: bool,
    },
    FileTransferAck {
        transfer_id: Uuid,
        accepted: bool,
        saved_path: Option<String>,
        message: String,
    },
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn request_keyframe_serializes_with_expected_tag() {
        let json = serde_json::to_string(&ControlMessage::RequestKeyframe).unwrap();
        assert_eq!(json, r#"{"type":"request_keyframe"}"#);
        let decoded: ControlMessage = serde_json::from_str(&json).unwrap();
        assert!(matches!(decoded, ControlMessage::RequestKeyframe));
    }

    #[test]
    fn special_display_commands_serialize_with_expected_tags() {
        let wake = serde_json::to_string(&ControlMessage::WakeDisplay).unwrap();
        assert_eq!(wake, r#"{"type":"wake_display"}"#);
        let sleep = serde_json::to_string(&ControlMessage::SleepDisplay).unwrap();
        assert_eq!(sleep, r#"{"type":"sleep_display"}"#);
        let keep = serde_json::to_string(&ControlMessage::SetKeepAwake { enabled: true }).unwrap();
        assert_eq!(keep, r#"{"type":"set_keep_awake","enabled":true}"#);
        let decoded: ControlMessage = serde_json::from_str(&keep).unwrap();
        assert_eq!(decoded, ControlMessage::SetKeepAwake { enabled: true });
    }
}
