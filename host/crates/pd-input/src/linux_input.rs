#![cfg(target_os = "linux")]

use std::collections::HashSet;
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

pub struct LinuxInputInjector {
    held_keys: HashSet<String>,
}

impl LinuxInputInjector {
    pub fn new() -> Result<Self, InputError> {
        if !has_linux_input_access() {
            return Err(InputError::Backend(
                "Neither /dev/uinput write access nor xdotool available".into(),
            ));
        }
        Ok(Self {
            held_keys: HashSet::new(),
        })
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
            InputMessage::Scroll { dx, dy } => {
                if dy.abs() > 0.05 {
                    let btn = if *dy > 0.0 { "4" } else { "5" };
                    let _ = Command::new("xdotool").args(["click", btn]).status();
                }
                if dx.abs() > 0.05 {
                    let btn = if *dx > 0.0 { "6" } else { "7" };
                    let _ = Command::new("xdotool").args(["click", btn]).status();
                }
            }
            InputMessage::KeyEvent { code, down, .. } => {
                let sym = dom_code_to_x11_keysym(code)
                    .ok_or_else(|| InputError::UnknownKey(code.clone()))?;
                if *down {
                    self.held_keys.insert(sym.to_string());
                    let _ = Command::new("xdotool").args(["keydown", sym]).status();
                } else {
                    self.held_keys.remove(sym);
                    let _ = Command::new("xdotool").args(["keyup", sym]).status();
                }
            }
            InputMessage::TextInput { text } => {
                let mut buf = String::new();
                let mut chars = text.chars().peekable();
                while let Some(ch) = chars.next() {
                    let special = match ch {
                        '\r' => {
                            if chars.peek() == Some(&'\n') {
                                chars.next();
                            }
                            Some("Return")
                        }
                        '\n' => Some("Return"),
                        '\t' => Some("Tab"),
                        '\x08' => Some("BackSpace"),
                        _ => None,
                    };
                    if let Some(sym) = special {
                        if !buf.is_empty() {
                            let _ = Command::new("xdotool")
                                .args(["type", "--clearmodifiers", "--", &buf])
                                .status();
                            buf.clear();
                        }
                        let _ = Command::new("xdotool").args(["key", sym]).status();
                    } else {
                        buf.push(ch);
                    }
                }
                if !buf.is_empty() {
                    let _ = Command::new("xdotool")
                        .args(["type", "--clearmodifiers", "--", &buf])
                        .status();
                }
            }
            InputMessage::ModifierReset => {
                let held: Vec<String> = self.held_keys.drain().collect();
                for sym in held {
                    let _ = Command::new("xdotool").args(["keyup", &sym]).status();
                }
                for sym in [
                    "Control_L",
                    "Control_R",
                    "Shift_L",
                    "Shift_R",
                    "Alt_L",
                    "Alt_R",
                    "Super_L",
                    "Super_R",
                ] {
                    let _ = Command::new("xdotool").args(["keyup", sym]).status();
                }
            }
        }
        Ok(())
    }
}

fn dom_code_to_x11_keysym(code: &str) -> Option<&'static str> {
    Some(match code {
        "KeyA" => "a",
        "KeyB" => "b",
        "KeyC" => "c",
        "KeyD" => "d",
        "KeyE" => "e",
        "KeyF" => "f",
        "KeyG" => "g",
        "KeyH" => "h",
        "KeyI" => "i",
        "KeyJ" => "j",
        "KeyK" => "k",
        "KeyL" => "l",
        "KeyM" => "m",
        "KeyN" => "n",
        "KeyO" => "o",
        "KeyP" => "p",
        "KeyQ" => "q",
        "KeyR" => "r",
        "KeyS" => "s",
        "KeyT" => "t",
        "KeyU" => "u",
        "KeyV" => "v",
        "KeyW" => "w",
        "KeyX" => "x",
        "KeyY" => "y",
        "KeyZ" => "z",
        "Digit0" => "0",
        "Digit1" => "1",
        "Digit2" => "2",
        "Digit3" => "3",
        "Digit4" => "4",
        "Digit5" => "5",
        "Digit6" => "6",
        "Digit7" => "7",
        "Digit8" => "8",
        "Digit9" => "9",
        "Enter" => "Return",
        "Escape" => "Escape",
        "Backspace" => "BackSpace",
        "Tab" => "Tab",
        "Space" => "space",
        "Minus" => "minus",
        "Equal" => "equal",
        "BracketLeft" => "bracketleft",
        "BracketRight" => "bracketright",
        "Backslash" => "backslash",
        "Semicolon" => "semicolon",
        "Quote" => "apostrophe",
        "Backquote" => "grave",
        "Comma" => "comma",
        "Period" => "period",
        "Slash" => "slash",
        "CapsLock" => "Caps_Lock",
        "F1" => "F1",
        "F2" => "F2",
        "F3" => "F3",
        "F4" => "F4",
        "F5" => "F5",
        "F6" => "F6",
        "F7" => "F7",
        "F8" => "F8",
        "F9" => "F9",
        "F10" => "F10",
        "F11" => "F11",
        "F12" => "F12",
        "Insert" => "Insert",
        "Home" => "Home",
        "PageUp" => "Prior",
        "Delete" => "Delete",
        "End" => "End",
        "PageDown" => "Next",
        "ArrowRight" => "Right",
        "ArrowLeft" => "Left",
        "ArrowDown" => "Down",
        "ArrowUp" => "Up",
        "ControlLeft" => "Control_L",
        "ControlRight" => "Control_R",
        "ShiftLeft" => "Shift_L",
        "ShiftRight" => "Shift_R",
        "AltLeft" => "Alt_L",
        "AltRight" => "Alt_R",
        "MetaLeft" => "Super_L",
        "MetaRight" => "Super_R",
        "ContextMenu" => "Menu",
        "PrintScreen" => "Print",
        "ScrollLock" => "Scroll_Lock",
        "Pause" => "Pause",
        "NumLock" => "Num_Lock",
        "Numpad0" => "KP_0",
        "Numpad1" => "KP_1",
        "Numpad2" => "KP_2",
        "Numpad3" => "KP_3",
        "Numpad4" => "KP_4",
        "Numpad5" => "KP_5",
        "Numpad6" => "KP_6",
        "Numpad7" => "KP_7",
        "Numpad8" => "KP_8",
        "Numpad9" => "KP_9",
        "NumpadAdd" => "KP_Add",
        "NumpadSubtract" => "KP_Subtract",
        "NumpadMultiply" => "KP_Multiply",
        "NumpadDivide" => "KP_Divide",
        "NumpadDecimal" => "KP_Decimal",
        "NumpadEnter" => "KP_Enter",
        "AudioVolumeMute" => "XF86AudioMute",
        "AudioVolumeDown" => "XF86AudioLowerVolume",
        "AudioVolumeUp" => "XF86AudioRaiseVolume",
        "MediaTrackPrevious" => "XF86AudioPrev",
        "MediaPlayPause" => "XF86AudioPlay",
        "MediaTrackNext" => "XF86AudioNext",
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_dom_codes_to_x11_keysyms() {
        assert_eq!(dom_code_to_x11_keysym("Enter"), Some("Return"));
        assert_eq!(dom_code_to_x11_keysym("MetaLeft"), Some("Super_L"));
        assert_eq!(dom_code_to_x11_keysym("Slash"), Some("slash"));
        assert_eq!(dom_code_to_x11_keysym("MediaPlayPause"), Some("XF86AudioPlay"));
    }
}
