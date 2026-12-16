pub mod auth;
pub mod dock;
pub mod error;
pub mod messages;
pub mod pairing;

pub use auth::{DeviceIdentity, PeerRecord, ReplayGuard};
pub use dock::{
    AppProfileRule, DockEdge, DockItem, DockItemKind, DockLayoutExport, DockProfile,
    LetterboxConfig, PanelType, VideoAlignment,
};
pub use error::ProtocolError;
pub use messages::{
    AppCommand, AppEntry, ControlMessage, InputMessage, MonitorInfo, MouseButtonKind, PowerAction,
    SignalingMessage,
};
pub use pairing::{HostEndpoints, QrPairingPayload};
