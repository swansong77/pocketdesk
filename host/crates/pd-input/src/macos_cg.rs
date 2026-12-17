#![cfg(target_os = "macos")]

use std::ffi::c_void;

use pd_protocol::{InputMessage, MouseButtonKind};

use crate::{InputError, InputInjector};

#[repr(C)]
#[derive(Debug, Clone, Copy)]
struct CGPoint {
    x: f64,
    y: f64,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
struct CGSize {
    width: f64,
    height: f64,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
struct CGRect {
    origin: CGPoint,
    size: CGSize,
}

const K_CG_HID_EVENT_TAP: u32 = 0;
const K_CG_EVENT_LEFT_MOUSE_DOWN: u32 = 1;
const K_CG_EVENT_LEFT_MOUSE_UP: u32 = 2;
const K_CG_EVENT_RIGHT_MOUSE_DOWN: u32 = 3;
const K_CG_EVENT_RIGHT_MOUSE_UP: u32 = 4;
const K_CG_EVENT_MOUSE_MOVED: u32 = 5;
const K_CG_EVENT_LEFT_MOUSE_DRAGGED: u32 = 6;
const K_CG_EVENT_RIGHT_MOUSE_DRAGGED: u32 = 7;
const K_CG_EVENT_OTHER_MOUSE_DOWN: u32 = 25;
const K_CG_EVENT_OTHER_MOUSE_UP: u32 = 26;
const K_CG_SCROLL_EVENT_UNIT_PIXEL: u32 = 0;

#[link(name = "ApplicationServices", kind = "framework")]
extern "C" {
    fn AXIsProcessTrusted() -> bool;
}

#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    fn CGEventCreate(source: *const c_void) -> *const c_void;
    fn CGEventGetLocation(event: *const c_void) -> CGPoint;
    fn CGEventCreateMouseEvent(
        source: *const c_void,
        mouse_type: u32,
        mouse_cursor_position: CGPoint,
        mouse_button: u32,
    ) -> *const c_void;
    fn CGEventCreateScrollWheelEvent(
        source: *const c_void,
        units: u32,
        wheel_count: u32,
        wheel1: i32,
        wheel2: i32,
    ) -> *const c_void;
    fn CGEventCreateKeyboardEvent(
        source: *const c_void,
        virtual_key: u16,
        key_down: bool,
    ) -> *const c_void;
    fn CGEventKeyboardSetUnicodeString(
        event: *const c_void,
        string_length: usize,
        unicode_string: *const u16,
    );
    fn CGEventPost(tap: u32, event: *const c_void);
    fn CGMainDisplayID() -> u32;
    fn CGDisplayBounds(display: u32) -> CGRect;
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFRelease(cf: *const c_void);
}

pub fn has_accessibility_permission() -> bool {
    unsafe { AXIsProcessTrusted() }
}

pub struct MacOsCgInjector {
    left_down: bool,
    right_down: bool,
}

impl MacOsCgInjector {
    pub fn new() -> Result<Self, InputError> {
        if !has_accessibility_permission() {
            return Err(InputError::Backend(
                "macOS Accessibility permission not granted".into(),
            ));
        }
        Ok(Self {
            left_down: false,
            right_down: false,
        })
    }

    fn move_event_kind(&self) -> u32 {
        if self.left_down {
            K_CG_EVENT_LEFT_MOUSE_DRAGGED
        } else if self.right_down {
            K_CG_EVENT_RIGHT_MOUSE_DRAGGED
        } else {
            K_CG_EVENT_MOUSE_MOVED
        }
    }

    fn resolve_display_bounds(monitor_id: Option<&str>) -> CGRect {
        unsafe {
            let parsed_id = monitor_id
                .and_then(|s| s.strip_prefix("cg-"))
                .and_then(|id| id.parse::<u32>().ok());
            let did = parsed_id.unwrap_or_else(|| CGMainDisplayID());
            let bounds = CGDisplayBounds(did);
            if bounds.size.width > 0.0 && bounds.size.height > 0.0 {
                bounds
            } else {
                CGDisplayBounds(CGMainDisplayID())
            }
        }
    }

    fn current_cursor_pos() -> CGPoint {
        unsafe {
            let evt = CGEventCreate(std::ptr::null());
            if evt.is_null() {
                return CGPoint { x: 0.0, y: 0.0 };
            }
            let pt = CGEventGetLocation(evt);
            CFRelease(evt);
            pt
        }
    }
}

impl InputInjector for MacOsCgInjector {
    fn backend_name(&self) -> &'static str {
        "macos-cgevent"
    }

    fn inject(&mut self, msg: &InputMessage) -> Result<(), InputError> {
        unsafe {
            match msg {
                InputMessage::PointerMove { dx, dy } => {
                    let cur = Self::current_cursor_pos();
                    let next = CGPoint {
                        x: (cur.x + *dx as f64).max(0.0),
                        y: (cur.y + *dy as f64).max(0.0),
                    };
                    let ev = CGEventCreateMouseEvent(std::ptr::null(), self.move_event_kind(), next, 0);
                    if !ev.is_null() {
                        CGEventPost(K_CG_HID_EVENT_TAP, ev);
                        CFRelease(ev);
                    }
                }
                InputMessage::PointerAbs { x, y, monitor_id } => {
                    // CGEvent uses logical Cocoa point bounds, not Retina physical pixels.
                    let bounds = Self::resolve_display_bounds(monitor_id.as_deref());
                    let next = CGPoint {
                        x: bounds.origin.x + (x.clamp(0.0, 1.0) as f64) * bounds.size.width,
                        y: bounds.origin.y + (y.clamp(0.0, 1.0) as f64) * bounds.size.height,
                    };
                    let ev = CGEventCreateMouseEvent(
                        std::ptr::null(),
                        self.move_event_kind(),
                        next,
                        0,
                    );
                    if !ev.is_null() {
                        CGEventPost(K_CG_HID_EVENT_TAP, ev);
                        CFRelease(ev);
                    }
                }
                InputMessage::MouseButton { button, down } => {
                    let cur = Self::current_cursor_pos();
                    if *button == MouseButtonKind::Left {
                        self.left_down = *down;
                    } else if *button == MouseButtonKind::Right {
                        self.right_down = *down;
                    }
                    let (ev_type, btn_num) = match (button, *down) {
                        (MouseButtonKind::Left, true) => (K_CG_EVENT_LEFT_MOUSE_DOWN, 0),
                        (MouseButtonKind::Left, false) => (K_CG_EVENT_LEFT_MOUSE_UP, 0),
                        (MouseButtonKind::Right, true) => (K_CG_EVENT_RIGHT_MOUSE_DOWN, 1),
                        (MouseButtonKind::Right, false) => (K_CG_EVENT_RIGHT_MOUSE_UP, 1),
                        (_, true) => (K_CG_EVENT_OTHER_MOUSE_DOWN, 2),
                        (_, false) => (K_CG_EVENT_OTHER_MOUSE_UP, 2),
                    };
                    let ev = CGEventCreateMouseEvent(std::ptr::null(), ev_type, cur, btn_num);
                    if !ev.is_null() {
                        CGEventPost(K_CG_HID_EVENT_TAP, ev);
                        CFRelease(ev);
                    }
                }
                InputMessage::Scroll { dx, dy } => {
                    let ev = CGEventCreateScrollWheelEvent(
                        std::ptr::null(),
                        K_CG_SCROLL_EVENT_UNIT_PIXEL,
                        2,
                        (dy * 12.0).round() as i32,
                        (dx * 12.0).round() as i32,
                    );
                    if !ev.is_null() {
                        CGEventPost(K_CG_HID_EVENT_TAP, ev);
                        CFRelease(ev);
                    }
                }
                InputMessage::KeyEvent { code, down, .. } => {
                    let vk = dom_code_to_macos_vk(code)
                        .ok_or_else(|| InputError::UnknownKey(code.clone()))?;
                    let ev = CGEventCreateKeyboardEvent(std::ptr::null(), vk, *down);
                    if !ev.is_null() {
                        CGEventPost(K_CG_HID_EVENT_TAP, ev);
                        CFRelease(ev);
                    }
                }
                InputMessage::TextInput { text } => {
                    let utf16: Vec<u16> = text.encode_utf16().collect();
                    let ev_down = CGEventCreateKeyboardEvent(std::ptr::null(), 0, true);
                    if !ev_down.is_null() {
                        CGEventKeyboardSetUnicodeString(ev_down, utf16.len(), utf16.as_ptr());
                        CGEventPost(K_CG_HID_EVENT_TAP, ev_down);
                        CFRelease(ev_down);
                    }
                    let ev_up = CGEventCreateKeyboardEvent(std::ptr::null(), 0, false);
                    if !ev_up.is_null() {
                        CGEventKeyboardSetUnicodeString(ev_up, utf16.len(), utf16.as_ptr());
                        CGEventPost(K_CG_HID_EVENT_TAP, ev_up);
                        CFRelease(ev_up);
                    }
                }
                InputMessage::ModifierReset => {
                    for vk in [55u16, 56, 58, 59, 60, 61, 62] {
                        let ev = CGEventCreateKeyboardEvent(std::ptr::null(), vk, false);
                        if !ev.is_null() {
                            CGEventPost(K_CG_HID_EVENT_TAP, ev);
                            CFRelease(ev);
                        }
                    }
                }
            }
        }
        Ok(())
    }
}

fn dom_code_to_macos_vk(code: &str) -> Option<u16> {
    Some(match code {
        "KeyA" => 0x00,
        "KeyS" => 0x01,
        "KeyD" => 0x02,
        "KeyF" => 0x03,
        "KeyH" => 0x04,
        "KeyG" => 0x05,
        "KeyZ" => 0x06,
        "KeyX" => 0x07,
        "KeyC" => 0x08,
        "KeyV" => 0x09,
        "KeyB" => 0x0B,
        "KeyQ" => 0x0C,
        "KeyW" => 0x0D,
        "KeyE" => 0x0E,
        "KeyR" => 0x0F,
        "KeyY" => 0x10,
        "KeyT" => 0x11,
        "Digit1" => 0x12,
        "Digit2" => 0x13,
        "Digit3" => 0x14,
        "Digit4" => 0x15,
        "Digit6" => 0x16,
        "Digit5" => 0x17,
        "Equal" => 0x18,
        "Digit9" => 0x19,
        "Digit7" => 0x1A,
        "Minus" => 0x1B,
        "Digit8" => 0x1C,
        "Digit0" => 0x1D,
        "BracketRight" => 0x1E,
        "KeyO" => 0x1F,
        "KeyU" => 0x20,
        "BracketLeft" => 0x21,
        "KeyI" => 0x22,
        "KeyP" => 0x23,
        "Enter" => 0x24,
        "KeyL" => 0x25,
        "KeyJ" => 0x26,
        "Quote" => 0x27,
        "KeyK" => 0x28,
        "Semicolon" => 0x29,
        "Backslash" => 0x2A,
        "Comma" => 0x2B,
        "Slash" => 0x2C,
        "KeyN" => 0x2D,
        "KeyM" => 0x2E,
        "Period" => 0x2F,
        "Tab" => 0x30,
        "Space" => 0x31,
        "Backquote" => 0x32,
        "Backspace" => 0x33,
        "Escape" => 0x35,
        "MetaLeft" => 0x37,
        "ShiftLeft" => 0x38,
        "CapsLock" => 0x39,
        "AltLeft" => 0x3A,
        "ControlLeft" => 0x3B,
        "ShiftRight" => 0x3C,
        "AltRight" => 0x3D,
        "ControlRight" => 0x3E,
        "F1" => 0x7A,
        "F2" => 0x78,
        "F3" => 0x63,
        "F4" => 0x76,
        "F5" => 0x60,
        "F6" => 0x61,
        "F7" => 0x62,
        "F8" => 0x64,
        "F9" => 0x65,
        "F10" => 0x6D,
        "F11" => 0x67,
        "F12" => 0x6F,
        "Delete" => 0x75,
        "Home" => 0x73,
        "End" => 0x77,
        "PageUp" => 0x74,
        "PageDown" => 0x79,
        "ArrowLeft" => 0x7B,
        "ArrowRight" => 0x7C,
        "ArrowDown" => 0x7D,
        "ArrowUp" => 0x7E,
        _ => return None,
    })
}
