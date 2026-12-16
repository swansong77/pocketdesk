use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::auth::PROTOCOL_VERSION;
use crate::error::ProtocolError;

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum DockEdge {
    Top,
    Bottom,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum DockItemKind {
    Shortcut {
        keys: Vec<String>,
    },
    HostApp {
        app_id: String,
        executable: String,
    },
    CustomCommand {
        command: String,
    },
    Action {
        action: String,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DockItem {
    pub id: String,
    pub label: String,
    pub icon: String,
    pub item: DockItemKind,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct DockProfile {
    pub id: String,
    pub host_id: Option<Uuid>,
    pub name: String,
    pub edge: DockEdge,
    pub x_fraction: f32,
    pub auto_hide: bool,
    pub items: Vec<DockItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct AppProfileRule {
    pub host_id: Uuid,
    pub match_executable: String,
    pub profile_id: String,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum PanelType {
    Trackpad,
    ScrollStrip,
    ShortcutGrid,
    MediaVolume,
    ZoomSlider,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum VideoAlignment {
    TopOrLeft,
    Center,
    BottomOrRight,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct LetterboxConfig {
    pub enabled: bool,
    pub alignment: VideoAlignment,
    pub priority_order: Vec<PanelType>,
    pub shortcut_grid_items: Vec<DockItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct DockLayoutExport {
    pub schema_version: u32,
    pub profiles: Vec<DockProfile>,
    pub app_rules: Vec<AppProfileRule>,
    pub letterbox: LetterboxConfig,
}

impl DockLayoutExport {
    pub fn to_json_pretty(&self) -> Result<String, ProtocolError> {
        Ok(serde_json::to_string_pretty(self)?)
    }

    pub fn from_json(raw: &str) -> Result<Self, ProtocolError> {
        let parsed: Self = serde_json::from_str(raw)?;
        if parsed.schema_version != PROTOCOL_VERSION {
            return Err(ProtocolError::UnsupportedVersion(parsed.schema_version));
        }
        if parsed.profiles.is_empty() {
            return Err(ProtocolError::InvalidConfig(
                "dock layout must include at least one profile".into(),
            ));
        }
        Ok(parsed)
    }
}
