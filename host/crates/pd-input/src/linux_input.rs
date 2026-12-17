#![cfg(target_os = "linux")]

use std::process::Command;

use pd_protocol::{InputMessage, MouseButtonKind};

use crate::{InputError, InputInjector};

pub fn has_linux_input_access() -> bool {
    std::fs::OpenOptions::new()
        .write(true)
        .open("/dev/uinput")
        .is_ok()
        || Command::new("xdotool").arg("--version").output().is_ok()
}

pub struct LinuxInputInjector;

impl LinuxInputInjector {
    pub fn new() -> Result<Self, InputError> {
        if !has_linux_input_access() {
            return Err(InputError::Backend(
                "Neither /dev/uinput write access nor xdotool available".into(),
            ));
        }
        Ok(Self)
    }
}

impl InputInjector for LinuxInputInjector {
    fn backend_name(&self) -> &'static str {
        "linux-xdotool-uinput"
    }

    fn inject(&mut self, msg: &InputMessage) -> Result<(), InputError> {
        match msg {
            InputMessage::PointerMove { dx, dy } => {
                let _ = Command::new("xdotool")
                    .args([
                        "mousemove_relative",
                        "--",
                        &dx.round().to_string(),
                        &dy.round().to_string(),
                    ])
                    .status();
            }
            InputMessage::PointerAbs { x, y, .. } => {
                if let Ok(out) = Command::new("xdotool").arg("getdisplaygeometry").output() {
                    let txt = String::from_utf8_lossy(&out.stdout);
                    let mut parts = txt.split_whitespace();
                    if let (Some(ws), Some(hs)) = (parts.next(), parts.next()) {
                        if let (Ok(w), Ok(h)) = (ws.parse::<f64>(), hs.parse::<f64>()) {
                            let px = (x.clamp(0.0, 1.0) as f64 * w).round() as i32;
                            let py = (y.clamp(0.0, 1.0) as f64 * h).round() as i32;
                            let _ = Command::new("xdotool")
                                .args(["mousemove", &px.to_string(), &py.to_string()])
                                .status();
                        }
                    }
                }
            }
            InputMessage::MouseButton { button, down } => {
                let btn = match button {
                    MouseButtonKind::Left => "1",
                    MouseButtonKind::Middle => "2",
                    MouseButtonKind::Right => "3",
                    MouseButtonKind::Back => "8",
                    MouseButtonKind::Forward => "9",
                };
                let verb = if *down { "mousedown" } else { "mouseup" };
                let _ = Command::new("xdotool").args([verb, btn]).status();
            }
            InputMessage::Scroll { dy, .. } => {
                if dy.abs() > 0.1 {
                    let btn = if *dy > 0.0 { "4" } else { "5" };
                    let _ = Command::new("xdotool").args(["click", btn]).status();
                }
            }
            InputMessage::TextInput { text } => {
                let _ = Command::new("xdotool")
                    .args(["type", "--clearmodifiers", text])
                    .status();
            }
            _ => {}
        }
        Ok(())
    }
}
