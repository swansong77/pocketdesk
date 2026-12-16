#![cfg(target_os = "windows")]

use std::collections::HashSet;
use std::mem::size_of;

use pd_protocol::{InputMessage, MouseButtonKind};
use windows::Win32::UI::Input::KeyboardAndMouse::{
    SendInput, INPUT, INPUT_0, INPUT_KEYBOARD, INPUT_MOUSE, KEYBDINPUT, KEYEVENTF_KEYUP,
    KEYEVENTF_UNICODE, MOUSEEVENTF_ABSOLUTE, MOUSEEVENTF_HWHEEL, MOUSEEVENTF_LEFTDOWN,
    MOUSEEVENTF_LEFTUP, MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP, MOUSEEVENTF_MOVE,
    MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP, MOUSEEVENTF_VIRTUALDESK, MOUSEEVENTF_WHEEL,
    MOUSEEVENTF_XDOWN, MOUSEEVENTF_XUP, MOUSEINPUT, VIRTUAL_KEY, VK_0, VK_1, VK_2, VK_3, VK_4,
    VK_5, VK_6, VK_7, VK_8, VK_9, VK_A, VK_B, VK_BACK, VK_C, VK_CAPITAL, VK_D, VK_DELETE,
    VK_DOWN, VK_E, VK_END, VK_ESCAPE, VK_F, VK_F1, VK_F10, VK_F11, VK_F12, VK_F2, VK_F3, VK_F4,
    VK_F5, VK_F6, VK_F7, VK_F8, VK_F9, VK_G, VK_H, VK_HOME, VK_I, VK_INSERT, VK_J, VK_K, VK_L,
    VK_LCONTROL, VK_LEFT, VK_LMENU, VK_LSHIFT, VK_LWIN, VK_M, VK_MEDIA_NEXT_TRACK,
    VK_MEDIA_PLAY_PAUSE, VK_MEDIA_PREV_TRACK, VK_N, VK_NEXT, VK_O, VK_OEM_1,
    VK_OEM_2, VK_OEM_3, VK_OEM_4, VK_OEM_5, VK_OEM_6, VK_OEM_7, VK_OEM_COMMA, VK_OEM_MINUS,
    VK_OEM_PERIOD, VK_OEM_PLUS, VK_P, VK_PRIOR, VK_Q, VK_R, VK_RCONTROL, VK_RETURN, VK_RIGHT,
    VK_RMENU, VK_RSHIFT, VK_RWIN, VK_S, VK_SPACE, VK_T, VK_TAB, VK_U, VK_UP, VK_V,
    VK_VOLUME_DOWN, VK_VOLUME_MUTE, VK_VOLUME_UP, VK_W, VK_X,
    VK_Y, VK_Z,
};

use crate::{InputError, InputInjector};

pub struct WindowsSendInput {
    held_keys: HashSet<u16>,
}

impl WindowsSendInput {
    pub fn new() -> Self {
        Self {
            held_keys: HashSet::new(),
        }
    }

    fn send_inputs(inputs: &[INPUT]) -> Result<(), InputError> {
        if inputs.is_empty() {
            return Ok(());
        }
        let sent = unsafe { SendInput(inputs, size_of::<INPUT>() as i32) };
        if sent != inputs.len() as u32 {
            return Err(InputError::Backend(format!(
                "SendInput sent {sent}/{} events",
                inputs.len()
            )));
        }
        Ok(())
    }

    fn mouse_input(mi: MOUSEINPUT) -> INPUT {
        INPUT {
            r#type: INPUT_MOUSE,
            Anonymous: INPUT_0 { mi },
        }
    }

    fn key_input(ki: KEYBDINPUT) -> INPUT {
        INPUT {
            r#type: INPUT_KEYBOARD,
            Anonymous: INPUT_0 { ki },
        }
    }
}

impl InputInjector for WindowsSendInput {
    fn backend_name(&self) -> &'static str {
        "windows-sendinput"
    }

    fn inject(&mut self, msg: &InputMessage) -> Result<(), InputError> {
        match msg {
            InputMessage::PointerMove { dx, dy } => {
                let input = Self::mouse_input(MOUSEINPUT {
                    dx: dx.round() as i32,
                    dy: dy.round() as i32,
                    mouseData: 0,
                    dwFlags: MOUSEEVENTF_MOVE,
                    time: 0,
                    dwExtraInfo: 0,
                });
                Self::send_inputs(&[input])
            }
            InputMessage::PointerAbs { x, y, .. } => {
                let nx = (x.clamp(0.0, 1.0) * 65535.0).round() as i32;
                let ny = (y.clamp(0.0, 1.0) * 65535.0).round() as i32;
                let input = Self::mouse_input(MOUSEINPUT {
                    dx: nx,
                    dy: ny,
                    mouseData: 0,
                    dwFlags: MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK,
                    time: 0,
                    dwExtraInfo: 0,
                });
                Self::send_inputs(&[input])
            }
            InputMessage::MouseButton { button, down } => {
                let (flags, data) = match (button, *down) {
                    (MouseButtonKind::Left, true) => (MOUSEEVENTF_LEFTDOWN, 0),
                    (MouseButtonKind::Left, false) => (MOUSEEVENTF_LEFTUP, 0),
                    (MouseButtonKind::Right, true) => (MOUSEEVENTF_RIGHTDOWN, 0),
                    (MouseButtonKind::Right, false) => (MOUSEEVENTF_RIGHTUP, 0),
                    (MouseButtonKind::Middle, true) => (MOUSEEVENTF_MIDDLEDOWN, 0),
                    (MouseButtonKind::Middle, false) => (MOUSEEVENTF_MIDDLEUP, 0),
                    (MouseButtonKind::Back, true) => (MOUSEEVENTF_XDOWN, 1),
                    (MouseButtonKind::Back, false) => (MOUSEEVENTF_XUP, 1),
                    (MouseButtonKind::Forward, true) => (MOUSEEVENTF_XDOWN, 2),
                    (MouseButtonKind::Forward, false) => (MOUSEEVENTF_XUP, 2),
                };
                let input = Self::mouse_input(MOUSEINPUT {
                    dx: 0,
                    dy: 0,
                    mouseData: data,
                    dwFlags: flags,
                    time: 0,
                    dwExtraInfo: 0,
                });
                Self::send_inputs(&[input])
            }
            InputMessage::Scroll { dx, dy } => {
                let mut inputs = Vec::new();
                if dy.abs() > 0.01 {
                    inputs.push(Self::mouse_input(MOUSEINPUT {
                        dx: 0,
                        dy: 0,
                        mouseData: (dy * 120.0).round() as i32 as u32,
                        dwFlags: MOUSEEVENTF_WHEEL,
                        time: 0,
                        dwExtraInfo: 0,
                    }));
                }
                if dx.abs() > 0.01 {
                    inputs.push(Self::mouse_input(MOUSEINPUT {
                        dx: 0,
                        dy: 0,
                        mouseData: (dx * 120.0).round() as i32 as u32,
                        dwFlags: MOUSEEVENTF_HWHEEL,
                        time: 0,
                        dwExtraInfo: 0,
                    }));
                }
                Self::send_inputs(&inputs)
            }
            InputMessage::KeyEvent { code, down, .. } => {
                let vk = dom_code_to_vk(code)
                    .ok_or_else(|| InputError::UnknownKey(code.clone()))?;
                if *down {
                    self.held_keys.insert(vk.0);
                } else {
                    self.held_keys.remove(&vk.0);
                }
                let flags = if *down {
                    Default::default()
                } else {
                    KEYEVENTF_KEYUP
                };
                let input = Self::key_input(KEYBDINPUT {
                    wVk: vk,
                    wScan: 0,
                    dwFlags: flags,
                    time: 0,
                    dwExtraInfo: 0,
                });
                Self::send_inputs(&[input])
            }
            InputMessage::TextInput { text } => {
                let mut inputs = Vec::with_capacity(text.len() * 2);
                for code_unit in text.encode_utf16() {
                    inputs.push(Self::key_input(KEYBDINPUT {
                        wVk: VIRTUAL_KEY(0),
                        wScan: code_unit,
                        dwFlags: KEYEVENTF_UNICODE,
                        time: 0,
                        dwExtraInfo: 0,
                    }));
                    inputs.push(Self::key_input(KEYBDINPUT {
                        wVk: VIRTUAL_KEY(0),
                        wScan: code_unit,
                        dwFlags: KEYEVENTF_UNICODE | KEYEVENTF_KEYUP,
                        time: 0,
                        dwExtraInfo: 0,
                    }));
                }
                Self::send_inputs(&inputs)
            }
            InputMessage::ModifierReset => {
                let held: Vec<u16> = self.held_keys.drain().collect();
                let inputs: Vec<INPUT> = held
                    .into_iter()
                    .map(|vk| {
                        Self::key_input(KEYBDINPUT {
                            wVk: VIRTUAL_KEY(vk),
                            wScan: 0,
                            dwFlags: KEYEVENTF_KEYUP,
                            time: 0,
                            dwExtraInfo: 0,
                        })
                    })
                    .collect();
                Self::send_inputs(&inputs)
            }
        }
    }
}

fn dom_code_to_vk(code: &str) -> Option<VIRTUAL_KEY> {
    Some(match code {
        "KeyA" => VK_A,
        "KeyB" => VK_B,
        "KeyC" => VK_C,
        "KeyD" => VK_D,
        "KeyE" => VK_E,
        "KeyF" => VK_F,
        "KeyG" => VK_G,
        "KeyH" => VK_H,
        "KeyI" => VK_I,
        "KeyJ" => VK_J,
        "KeyK" => VK_K,
        "KeyL" => VK_L,
        "KeyM" => VK_M,
        "KeyN" => VK_N,
        "KeyO" => VK_O,
        "KeyP" => VK_P,
        "KeyQ" => VK_Q,
        "KeyR" => VK_R,
        "KeyS" => VK_S,
        "KeyT" => VK_T,
        "KeyU" => VK_U,
        "KeyV" => VK_V,
        "KeyW" => VK_W,
        "KeyX" => VK_X,
        "KeyY" => VK_Y,
        "KeyZ" => VK_Z,
        "Digit0" => VK_0,
        "Digit1" => VK_1,
        "Digit2" => VK_2,
        "Digit3" => VK_3,
        "Digit4" => VK_4,
        "Digit5" => VK_5,
        "Digit6" => VK_6,
        "Digit7" => VK_7,
        "Digit8" => VK_8,
        "Digit9" => VK_9,
        "Enter" => VK_RETURN,
        "Escape" => VK_ESCAPE,
        "Backspace" => VK_BACK,
        "Tab" => VK_TAB,
        "Space" => VK_SPACE,
        "Minus" => VK_OEM_MINUS,
        "Equal" => VK_OEM_PLUS,
        "BracketLeft" => VK_OEM_4,
        "BracketRight" => VK_OEM_6,
        "Backslash" => VK_OEM_5,
        "Semicolon" => VK_OEM_1,
        "Quote" => VK_OEM_7,
        "Backquote" => VK_OEM_3,
        "Comma" => VK_OEM_COMMA,
        "Period" => VK_OEM_PERIOD,
        "Slash" => VK_OEM_2,
        "CapsLock" => VK_CAPITAL,
        "F1" => VK_F1,
        "F2" => VK_F2,
        "F3" => VK_F3,
        "F4" => VK_F4,
        "F5" => VK_F5,
        "F6" => VK_F6,
        "F7" => VK_F7,
        "F8" => VK_F8,
        "F9" => VK_F9,
        "F10" => VK_F10,
        "F11" => VK_F11,
        "F12" => VK_F12,
        "Insert" => VK_INSERT,
        "Home" => VK_HOME,
        "PageUp" => VK_PRIOR,
        "Delete" => VK_DELETE,
        "End" => VK_END,
        "PageDown" => VK_NEXT,
        "ArrowRight" => VK_RIGHT,
        "ArrowLeft" => VK_LEFT,
        "ArrowDown" => VK_DOWN,
        "ArrowUp" => VK_UP,
        "ControlLeft" => VK_LCONTROL,
        "ControlRight" => VK_RCONTROL,
        "ShiftLeft" => VK_LSHIFT,
        "ShiftRight" => VK_RSHIFT,
        "AltLeft" => VK_LMENU,
        "AltRight" => VK_RMENU,
        "MetaLeft" => VK_LWIN,
        "MetaRight" => VK_RWIN,
        "AudioVolumeMute" => VK_VOLUME_MUTE,
        "AudioVolumeDown" => VK_VOLUME_DOWN,
        "AudioVolumeUp" => VK_VOLUME_UP,
        "MediaTrackPrevious" => VK_MEDIA_PREV_TRACK,
        "MediaPlayPause" => VK_MEDIA_PLAY_PAUSE,
        "MediaTrackNext" => VK_MEDIA_NEXT_TRACK,
        _ => return None,
    })
}
