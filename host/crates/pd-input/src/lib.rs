use std::sync::{Arc, Mutex};

use pd_protocol::InputMessage;
use thiserror::Error;

#[cfg(target_os = "windows")]
mod windows_input;
#[cfg(target_os = "macos")]
pub mod macos_cg;
#[cfg(target_os = "linux")]
pub mod linux_input;

#[derive(Debug, Error)]
pub enum InputError {
    #[error("unmapped key code: {0}")]
    UnknownKey(String),
    #[error("input injection failed: {0}")]
    Backend(String),
}

pub trait InputInjector: Send {
    fn backend_name(&self) -> &'static str;
    fn inject(&mut self, msg: &InputMessage) -> Result<(), InputError>;
}

/// Thread-safe event recorder used in headless environments and integration tests.
#[derive(Debug, Default, Clone)]
pub struct RecordingInjector {
    pub events: Arc<Mutex<Vec<InputMessage>>>,
}

impl InputInjector for RecordingInjector {
    fn backend_name(&self) -> &'static str {
        "recording-injector"
    }

    fn inject(&mut self, msg: &InputMessage) -> Result<(), InputError> {
        if let Ok(mut guard) = self.events.lock() {
            guard.push(msg.clone());
        }
        Ok(())
    }
}

pub fn create_default_injector() -> Box<dyn InputInjector> {
    #[cfg(target_os = "windows")]
    {
        return Box::new(windows_input::WindowsSendInput::new());
    }
    #[cfg(target_os = "macos")]
    {
        match macos_cg::MacOsCgInjector::new() {
            Ok(inj) => return Box::new(inj),
            Err(err) => {
                tracing::warn!("macOS CGEvent injector unavailable ({err}), using recorder");
            }
        }
    }
    #[cfg(target_os = "linux")]
    {
        match linux_input::LinuxInputInjector::new() {
            Ok(inj) => return Box::new(inj),
            Err(err) => {
                tracing::warn!("Linux input injector unavailable ({err}), using recorder");
            }
        }
    }
    #[cfg(not(target_os = "windows"))]
    Box::new(RecordingInjector::default())
}

#[cfg(test)]
mod tests {
    use super::*;
    use pd_protocol::MouseButtonKind;

    #[test]
    fn recording_injector_captures_input_events() {
        let mut inj = RecordingInjector::default();
        inj.inject(&InputMessage::PointerMove { dx: 12.5, dy: -4.0 })
            .unwrap();
        inj.inject(&InputMessage::MouseButton {
            button: MouseButtonKind::Right,
            down: true,
        })
        .unwrap();
        let events = inj.events.lock().unwrap();
        assert_eq!(events.len(), 2);
    }
}
