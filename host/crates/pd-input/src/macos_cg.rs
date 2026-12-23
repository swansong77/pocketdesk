#![cfg(target_os = "macos")]

use std::ffi::{c_char, c_void, CString};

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

// CGEventFlags / IOLLEvent NX masks (from SDK CGEventTypes.h / IOLLEvent.h).
const CG_FLAG_NON_COALESCED: u64 = 0x0000_0100;
const CG_FLAG_ALPHA_SHIFT: u64 = 0x0001_0000;
const CG_FLAG_SHIFT: u64 = 0x0002_0000;
const CG_FLAG_CONTROL: u64 = 0x0004_0000;
const CG_FLAG_ALTERNATE: u64 = 0x0008_0000;
const CG_FLAG_COMMAND: u64 = 0x0010_0000;

const NX_DEVICE_LCTL: u64 = 0x0000_0001;
const NX_DEVICE_LSHIFT: u64 = 0x0000_0002;
const NX_DEVICE_RSHIFT: u64 = 0x0000_0004;
const NX_DEVICE_LCMD: u64 = 0x0000_0008;
const NX_DEVICE_RCMD: u64 = 0x0000_0010;
const NX_DEVICE_LALT: u64 = 0x0000_0020;
const NX_DEVICE_RALT: u64 = 0x0000_0040;
const NX_DEVICE_RCTL: u64 = 0x0000_2000;

const K_CG_EVENT_SOURCE_STATE_PRIVATE: i32 = -1;

// IOKit ev_keymap.h NX_KEYTYPE_* constants.
const NX_KEYTYPE_SOUND_UP: u32 = 0;
const NX_KEYTYPE_SOUND_DOWN: u32 = 1;
const NX_KEYTYPE_MUTE: u32 = 7;
const NX_KEYTYPE_PLAY: u32 = 16;
const NX_KEYTYPE_NEXT: u32 = 17;
const NX_KEYTYPE_PREVIOUS: u32 = 18;
const NS_EVENT_TYPE_SYSTEM_DEFINED: usize = 14;
const NX_SUBTYPE_AUX_CONTROL_BUTTONS: i16 = 8;

#[link(name = "ApplicationServices", kind = "framework")]
extern "C" {
    fn AXIsProcessTrusted() -> bool;
}

#[link(name = "AppKit", kind = "framework")]
extern "C" {}

#[link(name = "objc", kind = "dylib")]
extern "C" {
    fn objc_getClass(name: *const c_char) -> *const c_void;
    fn sel_registerName(name: *const c_char) -> *const c_void;
    fn objc_msgSend();
}

#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    fn CGEventSourceCreate(state_id: i32) -> *const c_void;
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
    fn CGEventSetFlags(event: *const c_void, flags: u64);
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
    held_device_flags: u64,
    event_source: *const c_void,
}

unsafe impl Send for MacOsCgInjector {}

impl Drop for MacOsCgInjector {
    fn drop(&mut self) {
        if !self.event_source.is_null() {
            unsafe { CFRelease(self.event_source) };
            self.event_source = std::ptr::null();
        }
    }
}

impl MacOsCgInjector {
    pub fn new() -> Result<Self, InputError> {
        if !has_accessibility_permission() {
            return Err(InputError::Backend(
                "macOS Accessibility permission not granted".into(),
            ));
        }
        // Use a private event source so stale physical host modifiers/CapsLock
        // do not bleed into synthetic remote keystrokes (especially on loginwindow).
        let event_source = unsafe { CGEventSourceCreate(K_CG_EVENT_SOURCE_STATE_PRIVATE) };
        Ok(Self {
            left_down: false,
            right_down: false,
            held_device_flags: 0,
            event_source,
        })
    }

    fn held_cg_flags(&self) -> u64 {
        expand_device_flags(self.held_device_flags)
    }

    fn is_shift_held(&self) -> bool {
        (self.held_device_flags & (NX_DEVICE_LSHIFT | NX_DEVICE_RSHIFT)) != 0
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

    unsafe fn post_vk_tap_with_char(&self, vk: u16, flags: u64, ch: Option<char>) {
        let mut buf = [0u16; 2];
        let encoded = ch.map(|c| c.encode_utf16(&mut buf));
        let ev_down = CGEventCreateKeyboardEvent(self.event_source, vk, true);
        if !ev_down.is_null() {
            CGEventSetFlags(ev_down, flags | CG_FLAG_NON_COALESCED);
            if let Some(ref u) = encoded {
                CGEventKeyboardSetUnicodeString(ev_down, u.len(), u.as_ptr());
            }
            CGEventPost(K_CG_HID_EVENT_TAP, ev_down);
            CFRelease(ev_down);
        }
        std::thread::sleep(std::time::Duration::from_millis(2));
        let ev_up = CGEventCreateKeyboardEvent(self.event_source, vk, false);
        if !ev_up.is_null() {
            CGEventSetFlags(ev_up, flags | CG_FLAG_NON_COALESCED);
            if let Some(ref u) = encoded {
                CGEventKeyboardSetUnicodeString(ev_up, u.len(), u.as_ptr());
            }
            CGEventPost(K_CG_HID_EVENT_TAP, ev_up);
            CFRelease(ev_up);
        }
        std::thread::sleep(std::time::Duration::from_millis(2));
    }

    unsafe fn post_vk_tap(&self, vk: u16, flags: u64) {
        self.post_vk_tap_with_char(vk, flags, None);
    }

    unsafe fn post_vk_state(&self, vk: u16, down: bool, flags: u64) {
        let ev = CGEventCreateKeyboardEvent(self.event_source, vk, down);
        if !ev.is_null() {
            CGEventSetFlags(ev, flags | CG_FLAG_NON_COALESCED);
            CGEventPost(K_CG_HID_EVENT_TAP, ev);
            CFRelease(ev);
        }
    }

    unsafe fn post_unicode_char(&self, ch: char) {
        let mut buf = [0u16; 2];
        let encoded = ch.encode_utf16(&mut buf);
        let ev_down = CGEventCreateKeyboardEvent(self.event_source, 0, true);
        if !ev_down.is_null() {
            CGEventSetFlags(ev_down, CG_FLAG_NON_COALESCED);
            CGEventKeyboardSetUnicodeString(ev_down, encoded.len(), encoded.as_ptr());
            CGEventPost(K_CG_HID_EVENT_TAP, ev_down);
            CFRelease(ev_down);
        }
        std::thread::sleep(std::time::Duration::from_millis(2));
        let ev_up = CGEventCreateKeyboardEvent(self.event_source, 0, false);
        if !ev_up.is_null() {
            CGEventSetFlags(ev_up, CG_FLAG_NON_COALESCED);
            CGEventKeyboardSetUnicodeString(ev_up, encoded.len(), encoded.as_ptr());
            CGEventPost(K_CG_HID_EVENT_TAP, ev_up);
            CFRelease(ev_up);
        }
        std::thread::sleep(std::time::Duration::from_millis(2));
    }

    unsafe fn post_media_key(nx_key: u32, down: bool) {
        let cls_name = CString::new("NSEvent").expect("NSEvent");
        let ns_event_cls = objc_getClass(cls_name.as_ptr());
        if ns_event_cls.is_null() {
            return;
        }
        let sel_str = CString::new(
            "otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:",
        )
        .expect("selector");
        let sel_create = sel_registerName(sel_str.as_ptr());
        let sel_cgevent_str = CString::new("CGEvent").expect("CGEvent");
        let sel_cgevent = sel_registerName(sel_cgevent_str.as_ptr());

        let state_byte: isize = if down { 0x0A } else { 0x0B };
        let flags: usize = if down { 0x0A00 } else { 0x0B00 };
        let data1: isize = ((nx_key as isize) << 16) | (state_byte << 8);

        let f_create: unsafe extern "C" fn(
            *const c_void,
            *const c_void,
            usize,
            CGPoint,
            usize,
            f64,
            isize,
            *const c_void,
            i16,
            isize,
            isize,
        ) -> *const c_void = std::mem::transmute(objc_msgSend as *const ());
        let ns_ev = f_create(
            ns_event_cls,
            sel_create,
            NS_EVENT_TYPE_SYSTEM_DEFINED,
            CGPoint { x: 0.0, y: 0.0 },
            flags,
            0.0,
            0,
            std::ptr::null(),
            NX_SUBTYPE_AUX_CONTROL_BUTTONS,
            data1,
            -1,
        );
        if ns_ev.is_null() {
            return;
        }
        let f_cg: unsafe extern "C" fn(*const c_void, *const c_void) -> *const c_void =
            std::mem::transmute(objc_msgSend as *const ());
        let cg_ev = f_cg(ns_ev, sel_cgevent);
        if !cg_ev.is_null() {
            CGEventPost(K_CG_HID_EVENT_TAP, cg_ev);
        }
    }
}

fn expand_device_flags(device_flags: u64) -> u64 {
    let mut flags = device_flags;
    if (device_flags & (NX_DEVICE_LCTL | NX_DEVICE_RCTL)) != 0 {
        flags |= CG_FLAG_CONTROL;
    }
    if (device_flags & (NX_DEVICE_LALT | NX_DEVICE_RALT)) != 0 {
        flags |= CG_FLAG_ALTERNATE;
    }
    if (device_flags & (NX_DEVICE_LSHIFT | NX_DEVICE_RSHIFT)) != 0 {
        flags |= CG_FLAG_SHIFT;
    }
    if (device_flags & (NX_DEVICE_LCMD | NX_DEVICE_RCMD)) != 0 {
        flags |= CG_FLAG_COMMAND;
    }
    flags
}

fn wire_modifiers_to_cg_flags(modifiers: u8) -> u64 {
    let mut flags = 0u64;
    if (modifiers & (1 << 0)) != 0 {
        flags |= CG_FLAG_CONTROL | NX_DEVICE_LCTL;
    }
    if (modifiers & (1 << 1)) != 0 {
        flags |= CG_FLAG_ALTERNATE | NX_DEVICE_LALT;
    }
    if (modifiers & (1 << 2)) != 0 {
        flags |= CG_FLAG_SHIFT | NX_DEVICE_LSHIFT;
    }
    if (modifiers & (1 << 3)) != 0 {
        flags |= CG_FLAG_COMMAND | NX_DEVICE_LCMD;
    }
    if (modifiers & (1 << 4)) != 0 {
        flags |= CG_FLAG_ALPHA_SHIFT;
    }
    flags
}

fn device_flag_for_dom_code(code: &str) -> Option<u64> {
    Some(match code {
        "ControlLeft" => NX_DEVICE_LCTL,
        "ControlRight" => NX_DEVICE_RCTL,
        "AltLeft" => NX_DEVICE_LALT,
        "AltRight" => NX_DEVICE_RALT,
        "ShiftLeft" => NX_DEVICE_LSHIFT,
        "ShiftRight" => NX_DEVICE_RSHIFT,
        "MetaLeft" => NX_DEVICE_LCMD,
        "MetaRight" => NX_DEVICE_RCMD,
        _ => return None,
    })
}

fn ascii_char_to_macos_vk(ch: char) -> Option<(u16, bool)> {
    Some(match ch {
        'a' => (0x00, false),
        'A' => (0x00, true),
        's' => (0x01, false),
        'S' => (0x01, true),
        'd' => (0x02, false),
        'D' => (0x02, true),
        'f' => (0x03, false),
        'F' => (0x03, true),
        'h' => (0x04, false),
        'H' => (0x04, true),
        'g' => (0x05, false),
        'G' => (0x05, true),
        'z' => (0x06, false),
        'Z' => (0x06, true),
        'x' => (0x07, false),
        'X' => (0x07, true),
        'c' => (0x08, false),
        'C' => (0x08, true),
        'v' => (0x09, false),
        'V' => (0x09, true),
        'b' => (0x0B, false),
        'B' => (0x0B, true),
        'q' => (0x0C, false),
        'Q' => (0x0C, true),
        'w' => (0x0D, false),
        'W' => (0x0D, true),
        'e' => (0x0E, false),
        'E' => (0x0E, true),
        'r' => (0x0F, false),
        'R' => (0x0F, true),
        'y' => (0x10, false),
        'Y' => (0x10, true),
        't' => (0x11, false),
        'T' => (0x11, true),
        '1' => (0x12, false),
        '!' => (0x12, true),
        '2' => (0x13, false),
        '@' => (0x13, true),
        '3' => (0x14, false),
        '#' => (0x14, true),
        '4' => (0x15, false),
        '$' => (0x15, true),
        '6' => (0x16, false),
        '^' => (0x16, true),
        '5' => (0x17, false),
        '%' => (0x17, true),
        '=' => (0x18, false),
        '+' => (0x18, true),
        '9' => (0x19, false),
        '(' => (0x19, true),
        '7' => (0x1A, false),
        '&' => (0x1A, true),
        '-' => (0x1B, false),
        '_' => (0x1B, true),
        '8' => (0x1C, false),
        '*' => (0x1C, true),
        '0' => (0x1D, false),
        ')' => (0x1D, true),
        ']' => (0x1E, false),
        '}' => (0x1E, true),
        'o' => (0x1F, false),
        'O' => (0x1F, true),
        'u' => (0x20, false),
        'U' => (0x20, true),
        '[' => (0x21, false),
        '{' => (0x21, true),
        'i' => (0x22, false),
        'I' => (0x22, true),
        'p' => (0x23, false),
        'P' => (0x23, true),
        'l' => (0x25, false),
        'L' => (0x25, true),
        'j' => (0x26, false),
        'J' => (0x26, true),
        '\'' => (0x27, false),
        '"' => (0x27, true),
        'k' => (0x28, false),
        'K' => (0x28, true),
        ';' => (0x29, false),
        ':' => (0x29, true),
        '\\' => (0x2A, false),
        '|' => (0x2A, true),
        ',' => (0x2B, false),
        '<' => (0x2B, true),
        '/' => (0x2C, false),
        '?' => (0x2C, true),
        'n' => (0x2D, false),
        'N' => (0x2D, true),
        'm' => (0x2E, false),
        'M' => (0x2E, true),
        '.' => (0x2F, false),
        '>' => (0x2F, true),
        ' ' => (0x31, false),
        '`' => (0x32, false),
        '~' => (0x32, true),
        _ => return None,
    })
}

#[derive(Debug, PartialEq, Eq)]
enum TextSegment {
    Text(String),
    SpecialVk(u16),
}

fn split_text_segments(text: &str) -> Vec<TextSegment> {
    let mut out = Vec::new();
    let mut buf = String::new();
    let mut chars = text.chars().peekable();
    while let Some(ch) = chars.next() {
        match ch {
            '\r' => {
                if chars.peek() == Some(&'\n') {
                    chars.next();
                }
                if !buf.is_empty() {
                    out.push(TextSegment::Text(std::mem::take(&mut buf)));
                }
                out.push(TextSegment::SpecialVk(0x24)); // Enter
            }
            '\n' => {
                if !buf.is_empty() {
                    out.push(TextSegment::Text(std::mem::take(&mut buf)));
                }
                out.push(TextSegment::SpecialVk(0x24)); // Enter
            }
            '\t' => {
                if !buf.is_empty() {
                    out.push(TextSegment::Text(std::mem::take(&mut buf)));
                }
                out.push(TextSegment::SpecialVk(0x30)); // Tab
            }
            '\x08' => {
                if !buf.is_empty() {
                    out.push(TextSegment::Text(std::mem::take(&mut buf)));
                }
                out.push(TextSegment::SpecialVk(0x33)); // Backspace
            }
            _ => buf.push(ch),
        }
    }
    if !buf.is_empty() {
        out.push(TextSegment::Text(buf));
    }
    out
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
                InputMessage::KeyEvent {
                    code,
                    down,
                    modifiers,
                } => {
                    if let Some(nx_key) = dom_code_to_nx_media_key(code) {
                        Self::post_media_key(nx_key, *down);
                        return Ok(());
                    }
                    let vk = dom_code_to_macos_vk(code)
                        .ok_or_else(|| InputError::UnknownKey(code.clone()))?;
                    let is_modifier_key = device_flag_for_dom_code(code).is_some();
                    if let Some(dev_flag) = device_flag_for_dom_code(code) {
                        if *down {
                            self.held_device_flags |= dev_flag;
                        } else {
                            self.held_device_flags &= !dev_flag;
                        }
                    }
                    let mut active_flags =
                        self.held_cg_flags() | wire_modifiers_to_cg_flags(*modifiers);
                    if vk == 0x39 && *down {
                        active_flags |= CG_FLAG_ALPHA_SHIFT;
                    }
                    if is_modifier_key {
                        // When releasing a modifier key, do not re-inject the releasing key's own bit.
                        if !*down {
                            active_flags = self.held_cg_flags();
                        }
                    }
                    self.post_vk_state(vk, *down, active_flags);
                }
                InputMessage::TextInput { text } => {
                    // Use genuine virtual keycode events for printable ASCII so macOS
                    // loginwindow / NSSecureTextField (Secure Keyboard Entry) accepts
                    // every character instead of stripping CGEventKeyboardSetUnicodeString.
                    let sticky_shift = self.is_shift_held();
                    let mut synthetic_shift_down = false;
                    for seg in split_text_segments(text) {
                        match seg {
                            TextSegment::SpecialVk(vk) => {
                                if synthetic_shift_down {
                                    self.post_vk_state(0x38, false, 0);
                                    std::thread::sleep(std::time::Duration::from_millis(2));
                                    synthetic_shift_down = false;
                                }
                                self.post_vk_tap(vk, self.held_cg_flags());
                            }
                            TextSegment::Text(chunk) => {
                                for ch in chunk.chars() {
                                    if let Some((vk, needs_shift)) = ascii_char_to_macos_vk(ch) {
                                        let want_shift = needs_shift || sticky_shift;
                                        if want_shift && !sticky_shift && !synthetic_shift_down {
                                            self.post_vk_state(
                                                0x38,
                                                true,
                                                CG_FLAG_SHIFT | NX_DEVICE_LSHIFT,
                                            );
                                            std::thread::sleep(std::time::Duration::from_millis(2));
                                            synthetic_shift_down = true;
                                        } else if !want_shift && synthetic_shift_down {
                                            self.post_vk_state(0x38, false, 0);
                                            std::thread::sleep(std::time::Duration::from_millis(2));
                                            synthetic_shift_down = false;
                                        }
                                        let flags = if want_shift {
                                            CG_FLAG_SHIFT | NX_DEVICE_LSHIFT
                                        } else {
                                            0
                                        };
                                        self.post_vk_tap_with_char(vk, flags, Some(ch));
                                    } else {
                                        if synthetic_shift_down {
                                            self.post_vk_state(0x38, false, 0);
                                            std::thread::sleep(std::time::Duration::from_millis(2));
                                            synthetic_shift_down = false;
                                        }
                                        self.post_unicode_char(ch);
                                    }
                                }
                            }
                        }
                    }
                    if synthetic_shift_down {
                        self.post_vk_state(0x38, false, 0);
                        std::thread::sleep(std::time::Duration::from_millis(2));
                    }
                }
                InputMessage::ModifierReset => {
                    self.held_device_flags = 0;
                    for vk in [54u16, 55, 56, 58, 59, 60, 61, 62] {
                        self.post_vk_state(vk, false, 0);
                    }
                }
            }
        }
        Ok(())
    }
}

fn dom_code_to_nx_media_key(code: &str) -> Option<u32> {
    Some(match code {
        "AudioVolumeUp" => NX_KEYTYPE_SOUND_UP,
        "AudioVolumeDown" => NX_KEYTYPE_SOUND_DOWN,
        "AudioVolumeMute" => NX_KEYTYPE_MUTE,
        "MediaPlayPause" => NX_KEYTYPE_PLAY,
        "MediaTrackNext" => NX_KEYTYPE_NEXT,
        "MediaTrackPrevious" => NX_KEYTYPE_PREVIOUS,
        _ => return None,
    })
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
        "MetaRight" => 0x36,
        "MetaLeft" => 0x37,
        "ShiftLeft" => 0x38,
        "CapsLock" => 0x39,
        "AltLeft" => 0x3A,
        "ControlLeft" => 0x3B,
        "ShiftRight" => 0x3C,
        "AltRight" => 0x3D,
        "ControlRight" => 0x3E,
        "NumpadDecimal" => 0x41,
        "NumpadMultiply" => 0x43,
        "NumpadAdd" => 0x45,
        "NumLock" => 0x47,
        "NumpadDivide" => 0x4B,
        "NumpadEnter" => 0x4C,
        "NumpadSubtract" => 0x4E,
        "NumpadEqual" => 0x51,
        "Numpad0" => 0x52,
        "Numpad1" => 0x53,
        "Numpad2" => 0x54,
        "Numpad3" => 0x55,
        "Numpad4" => 0x56,
        "Numpad5" => 0x57,
        "Numpad6" => 0x58,
        "Numpad7" => 0x59,
        "Numpad8" => 0x5B,
        "Numpad9" => 0x5C,
        "F13" | "PrintScreen" => 0x69,
        "F14" | "ScrollLock" => 0x6B,
        "ContextMenu" => 0x6E,
        "F15" | "Pause" => 0x71,
        "Insert" => 0x72,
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_macos_keys_modifiers_and_text_segments() {
        assert_eq!(dom_code_to_macos_vk("Enter"), Some(0x24));
        assert_eq!(dom_code_to_macos_vk("MetaRight"), Some(0x36));
        assert_eq!(dom_code_to_macos_vk("NumpadEnter"), Some(0x4C));
        assert_eq!(dom_code_to_nx_media_key("MediaPlayPause"), Some(NX_KEYTYPE_PLAY));
        assert_eq!(
            wire_modifiers_to_cg_flags(0b1111),
            CG_FLAG_CONTROL
                | NX_DEVICE_LCTL
                | CG_FLAG_ALTERNATE
                | NX_DEVICE_LALT
                | CG_FLAG_SHIFT
                | NX_DEVICE_LSHIFT
                | CG_FLAG_COMMAND
                | NX_DEVICE_LCMD
        );
        assert_eq!(
            wire_modifiers_to_cg_flags(0b10000),
            CG_FLAG_ALPHA_SHIFT
        );
        // Holding both left and right Shift and releasing left keeps Shift active.
        let both_shift = NX_DEVICE_LSHIFT | NX_DEVICE_RSHIFT;
        let only_right_shift = both_shift & !NX_DEVICE_LSHIFT;
        assert_eq!(expand_device_flags(only_right_shift) & CG_FLAG_SHIFT, CG_FLAG_SHIFT);
        assert_eq!(
            expand_device_flags(only_right_shift & !NX_DEVICE_RSHIFT) & CG_FLAG_SHIFT,
            0
        );
        assert_eq!(
            split_text_segments("ls -la\r\npwd\t"),
            vec![
                TextSegment::Text("ls -la".into()),
                TextSegment::SpecialVk(0x24),
                TextSegment::Text("pwd".into()),
                TextSegment::SpecialVk(0x30),
            ]
        );
    }

    #[test]
    fn maps_all_printable_ascii_passcode_chars_to_real_macos_vks() {
        for b in 32u8..=126u8 {
            let ch = b as char;
            let mapped = ascii_char_to_macos_vk(ch);
            assert!(mapped.is_some(), "missing macOS vk mapping for ASCII {ch:?}");
            let (vk, needs_shift) = mapped.unwrap();
            if ch != 'a' && ch != 'A' {
                assert_ne!(vk, 0, "char {ch:?} must not fall back to vk 0");
            }
            if ch.is_ascii_uppercase() {
                assert!(needs_shift, "uppercase {ch:?} must set shift");
            }
            if ch.is_ascii_lowercase() || ch.is_ascii_digit() || ch == ' ' {
                assert!(!needs_shift, "plain char {ch:?} must not set shift");
            }
        }
        assert_eq!(ascii_char_to_macos_vk('P'), Some((0x23, true)));
        assert_eq!(ascii_char_to_macos_vk('@'), Some((0x13, true)));
        assert_eq!(ascii_char_to_macos_vk('!'), Some((0x12, true)));
        assert_eq!(ascii_char_to_macos_vk('0'), Some((0x1D, false)));
    }
}
