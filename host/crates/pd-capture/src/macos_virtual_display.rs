#![cfg(target_os = "macos")]

use std::ffi::{c_char, c_void, CString};
use std::sync::atomic::{AtomicU32, Ordering};

use tracing::{info, warn};

type Id = *mut c_void;
type Sel = *mut c_void;

#[repr(C)]
#[derive(Debug, Clone, Copy)]
struct CGSize {
    width: f64,
    height: f64,
}

#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    fn CGDisplayIsAsleep(display: u32) -> u32;
    fn CGEventCreate(source: *const c_void) -> *const c_void;
    fn CGEventGetLocation(event: *const c_void) -> CGPoint;
    fn CGEventCreateMouseEvent(
        source: *const c_void,
        mouse_type: u32,
        mouse_cursor_position: CGPoint,
        mouse_button: u32,
    ) -> *const c_void;
    fn CGEventPost(tap: u32, event: *const c_void);
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
struct CGPoint {
    x: f64,
    y: f64,
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFStringCreateWithCString(
        alloc: *const c_void,
        c_str: *const c_char,
        encoding: u32,
    ) -> *const c_void;
    fn CFRelease(cf: *const c_void);
}

#[link(name = "IOKit", kind = "framework")]
extern "C" {
    fn IOPMAssertionDeclareUserActivity(
        assertion_name: *const c_void,
        user_type: u32,
        assertion_id: *mut u32,
    ) -> i32;
    fn IOPMAssertionCreateWithName(
        assertion_type: *const c_void,
        level: u32,
        name: *const c_void,
        assertion_id: *mut u32,
    ) -> i32;
    fn IOPMAssertionRelease(assertion_id: u32) -> i32;
}

const K_CF_STRING_ENCODING_UTF8: u32 = 0x0800_0100;
const K_IOPM_USER_ACTIVE_LOCAL: u32 = 0;
const K_IOPM_ASSERTION_LEVEL_ON: u32 = 255;
const K_CG_EVENT_MOUSE_MOVED: u32 = 5;
const K_CG_HID_EVENT_TAP: u32 = 0;

static LAST_WAKE_ASSERTION_ID: AtomicU32 = AtomicU32::new(0);

#[link(name = "Foundation", kind = "framework")]
extern "C" {}

#[link(name = "objc", kind = "dylib")]
extern "C" {
    fn objc_getClass(name: *const c_char) -> Id;
    fn sel_registerName(name: *const c_char) -> Sel;
    fn objc_msgSend();
    fn objc_autoreleasePoolPush() -> *mut c_void;
    fn objc_autoreleasePoolPop(pool: *mut c_void);
}

extern "C" {
    fn dispatch_queue_create(label: *const c_char, attr: *const c_void) -> *mut c_void;
    fn dispatch_release(object: *mut c_void);
}

pub fn is_display_asleep(display_id: u32) -> bool {
    unsafe { CGDisplayIsAsleep(display_id) != 0 }
}

/// Declares local user activity via IOKit (releasing any prior assertion first so
/// repeated wakes stay effective), posts a harmless HID mouse-move nudge, and spawns
/// a short `caffeinate -u -t 10` fallback so a sleeping/locked macOS display wakes reliably.
pub fn wake_macos_display() -> Result<String, String> {
    let prev_id = LAST_WAKE_ASSERTION_ID.swap(0, Ordering::SeqCst);
    if prev_id != 0 {
        unsafe {
            let _ = IOPMAssertionRelease(prev_id);
        }
    }

    let mut id: u32 = 0;
    let iokit_rc = unsafe {
        let name_c = CString::new("PocketDesk Wake Display").expect("assertion name");
        let cf_name = CFStringCreateWithCString(
            std::ptr::null(),
            name_c.as_ptr(),
            K_CF_STRING_ENCODING_UTF8,
        );
        if cf_name.is_null() {
            -1
        } else {
            let rc = IOPMAssertionDeclareUserActivity(cf_name, K_IOPM_USER_ACTIVE_LOCAL, &mut id);
            CFRelease(cf_name);
            rc
        }
    };
    if iokit_rc == 0 && id != 0 {
        LAST_WAKE_ASSERTION_ID.store(id, Ordering::SeqCst);
    }

    // Post a zero-delta HID mouse-move nudge so macOS wakes the display even when
    // repeated IOPMAssertionDeclareUserActivity calls are coalesced/throttled.
    let hid_nudged = unsafe {
        let cur = CGEventCreate(std::ptr::null());
        if cur.is_null() {
            false
        } else {
            let pt = CGEventGetLocation(cur);
            CFRelease(cur);
            let mv = CGEventCreateMouseEvent(std::ptr::null(), K_CG_EVENT_MOUSE_MOVED, pt, 0);
            if mv.is_null() {
                false
            } else {
                CGEventPost(K_CG_HID_EVENT_TAP, mv);
                CFRelease(mv);
                true
            }
        }
    };

    let caf_ok = std::process::Command::new("caffeinate")
        .args(["-u", "-t", "10"])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn()
        .is_ok();

    info!(
        "wake_macos_display: prev_id={prev_id} iokit_rc={iokit_rc} id={id} hid_nudged={hid_nudged} caffeinate_spawned={caf_ok}"
    );
    if iokit_rc == 0 || caf_ok || hid_nudged {
        Ok("Display wake requested — returning to primary monitor".into())
    } else {
        Err(format!("Failed to wake display (IOKit rc={iokit_rc})"))
    }
}

/// Turns off only the physical display(s) without sleeping the Mac.
pub fn sleep_macos_display() -> Result<String, String> {
    match std::process::Command::new("pmset")
        .args(["displaysleepnow"])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn()
    {
        Ok(_) => Ok("Display put to sleep (Mac remains online)".into()),
        Err(err) => Err(format!("pmset displaysleepnow failed: {err}")),
    }
}

/// RAII guard preventing idle display sleep while explicitly toggled on during a session.
pub struct KeepAwakeGuard {
    assertion_id: u32,
}

impl KeepAwakeGuard {
    pub fn acquire() -> Result<Self, String> {
        let mut id: u32 = 0;
        let rc = unsafe {
            let type_c = CString::new("PreventUserIdleDisplaySleep").expect("assertion type");
            let name_c = CString::new("PocketDesk Remote Session").expect("assertion name");
            let cf_type = CFStringCreateWithCString(
                std::ptr::null(),
                type_c.as_ptr(),
                K_CF_STRING_ENCODING_UTF8,
            );
            let cf_name = CFStringCreateWithCString(
                std::ptr::null(),
                name_c.as_ptr(),
                K_CF_STRING_ENCODING_UTF8,
            );
            if cf_type.is_null() || cf_name.is_null() {
                if !cf_type.is_null() {
                    CFRelease(cf_type);
                }
                if !cf_name.is_null() {
                    CFRelease(cf_name);
                }
                -1
            } else {
                let rc = IOPMAssertionCreateWithName(
                    cf_type,
                    K_IOPM_ASSERTION_LEVEL_ON,
                    cf_name,
                    &mut id,
                );
                CFRelease(cf_type);
                CFRelease(cf_name);
                rc
            }
        };
        if rc == 0 && id != 0 {
            info!("Acquired PreventUserIdleDisplaySleep assertion id={id}");
            Ok(Self { assertion_id: id })
        } else {
            Err(format!("IOPMAssertionCreateWithName failed (rc={rc})"))
        }
    }
}

impl Drop for KeepAwakeGuard {
    fn drop(&mut self) {
        if self.assertion_id != 0 {
            unsafe {
                let _ = IOPMAssertionRelease(self.assertion_id);
            }
            info!("Released PreventUserIdleDisplaySleep assertion id={}", self.assertion_id);
            self.assertion_id = 0;
        }
    }
}

pub fn resolve_virtual_dims(width: u32, height: u32) -> (u32, u32) {
    let w = if width >= 640 { width } else { 1920 };
    let h = if height >= 480 { height } else { 1080 };
    ((w & !1).clamp(640, 3840), (h & !1).clamp(480, 2160))
}

unsafe fn cls(name: &str) -> Id {
    let c = CString::new(name).expect("valid class name");
    objc_getClass(c.as_ptr())
}

unsafe fn sel(name: &str) -> Sel {
    let c = CString::new(name).expect("valid selector");
    sel_registerName(c.as_ptr())
}

unsafe fn msg0(obj: Id, s: Sel) -> Id {
    let f: unsafe extern "C" fn(Id, Sel) -> Id = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s)
}

unsafe fn msg1_id(obj: Id, s: Sel, a1: Id) -> Id {
    let f: unsafe extern "C" fn(Id, Sel, Id) -> Id = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, a1)
}

unsafe fn msg1_u32_void(obj: Id, s: Sel, a1: u32) {
    let f: unsafe extern "C" fn(Id, Sel, u32) = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, a1)
}

unsafe fn msg1_id_void(obj: Id, s: Sel, a1: Id) {
    let f: unsafe extern "C" fn(Id, Sel, Id) = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, a1)
}

unsafe fn msg1_size_void(obj: Id, s: Sel, size: CGSize) {
    let f: unsafe extern "C" fn(Id, Sel, CGSize) = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, size)
}

unsafe fn msg1_bool(obj: Id, s: Sel, a1: Id) -> bool {
    let f: unsafe extern "C" fn(Id, Sel, Id) -> i8 = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, a1) != 0
}

unsafe fn msg0_u32(obj: Id, s: Sel) -> u32 {
    let f: unsafe extern "C" fn(Id, Sel) -> u32 = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s)
}

unsafe fn msg0_void(obj: Id, s: Sel) {
    let f: unsafe extern "C" fn(Id, Sel) = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s)
}

/// RAII wrapper around macOS private `CGVirtualDisplay` (macOS 12+).
/// Creates an in-software display without calling `IOPMAssertionDeclareUserActivity`,
/// allowing remote capture while a connected external HDMI/DP monitor stays dark.
pub struct VirtualDisplayGuard {
    display: Id,
    queue: *mut c_void,
    display_id: u32,
    width: u32,
    height: u32,
}

// SAFETY: Access is serialized by `&mut MacOsCapturer` behind a mutex; CoreGraphics
// virtual displays are backed by WindowServer IPC and safe to release on drop.
unsafe impl Send for VirtualDisplayGuard {}

impl VirtualDisplayGuard {
    pub fn create(width: u32, height: u32, refresh_hz: f64) -> Option<Self> {
        let (vw, vh) = resolve_virtual_dims(width, height);
        unsafe {
            let desc_cls = cls("CGVirtualDisplayDescriptor");
            let mode_cls = cls("CGVirtualDisplayMode");
            let settings_cls = cls("CGVirtualDisplaySettings");
            let display_cls = cls("CGVirtualDisplay");
            let nsstring_cls = cls("NSString");
            let nsarray_cls = cls("NSArray");

            if desc_cls.is_null()
                || mode_cls.is_null()
                || settings_cls.is_null()
                || display_cls.is_null()
                || nsstring_cls.is_null()
                || nsarray_cls.is_null()
            {
                warn!("CGVirtualDisplay classes unavailable on this macOS build");
                return None;
            }

            let pool = objc_autoreleasePoolPush();

            let q_label = CString::new("dev.pocketdesk.virtual-display").expect("queue label");
            let queue = dispatch_queue_create(q_label.as_ptr(), std::ptr::null());
            if queue.is_null() {
                objc_autoreleasePoolPop(pool);
                return None;
            }

            let sel_alloc = sel("alloc");
            let sel_init = sel("init");
            let sel_release = sel("release");

            let desc = msg0(msg0(desc_cls, sel_alloc), sel_init);
            if desc.is_null() {
                dispatch_release(queue);
                objc_autoreleasePoolPop(pool);
                return None;
            }

            let name_c = CString::new("PocketDesk Virtual Display").expect("display name");
            let f_str: unsafe extern "C" fn(Id, Sel, *const c_char) -> Id =
                std::mem::transmute(objc_msgSend as *const ());
            let ns_name = f_str(nsstring_cls, sel("stringWithUTF8String:"), name_c.as_ptr());

            msg1_id_void(desc, sel("setName:"), ns_name);
            msg1_u32_void(desc, sel("setMaxPixelsWide:"), vw);
            msg1_u32_void(desc, sel("setMaxPixelsHigh:"), vh);
            // ~96 DPI physical size in millimeters so macOS picks sensible UI scaling.
            msg1_size_void(
                desc,
                sel("setSizeInMillimeters:"),
                CGSize {
                    width: (vw as f64) * 25.4 / 96.0,
                    height: (vh as f64) * 25.4 / 96.0,
                },
            );
            msg1_u32_void(desc, sel("setVendorID:"), 0x1234);
            msg1_u32_void(desc, sel("setProductID:"), 0x5678);
            msg1_u32_void(desc, sel("setSerialNum:"), 1);
            msg1_id_void(desc, sel("setQueue:"), queue);

            let display = msg1_id(msg0(display_cls, sel_alloc), sel("initWithDescriptor:"), desc);
            msg0_void(desc, sel_release);
            if display.is_null() {
                warn!("CGVirtualDisplay initWithDescriptor returned null");
                dispatch_release(queue);
                objc_autoreleasePoolPop(pool);
                return None;
            }

            let f_mode: unsafe extern "C" fn(Id, Sel, u32, u32, f64) -> Id =
                std::mem::transmute(objc_msgSend as *const ());
            let mode = f_mode(
                msg0(mode_cls, sel_alloc),
                sel("initWithWidth:height:refreshRate:"),
                vw,
                vh,
                refresh_hz.clamp(24.0, 120.0),
            );
            let modes = msg1_id(nsarray_cls, sel("arrayWithObject:"), mode);
            let settings = msg0(msg0(settings_cls, sel_alloc), sel_init);
            msg1_u32_void(settings, sel("setHiDPI:"), 0);
            msg1_id_void(settings, sel("setModes:"), modes);

            let applied = msg1_bool(display, sel("applySettings:"), settings);
            msg0_void(settings, sel_release);
            if !mode.is_null() {
                msg0_void(mode, sel_release);
            }

            let display_id = msg0_u32(display, sel("displayID"));
            objc_autoreleasePoolPop(pool);

            if !applied || display_id == 0 {
                warn!(
                    "CGVirtualDisplay applySettings failed (applied={applied}, display_id={display_id})"
                );
                msg0_void(display, sel_release);
                dispatch_release(queue);
                return None;
            }

            info!(
                "Created dark-screen CGVirtualDisplay id={display_id} ({vw}x{vh} @ {refresh_hz:.0}Hz)"
            );
            Some(Self {
                display,
                queue,
                display_id,
                width: vw,
                height: vh,
            })
        }
    }

    pub fn display_id(&self) -> u32 {
        self.display_id
    }

    pub fn width(&self) -> u32 {
        self.width
    }

    pub fn height(&self) -> u32 {
        self.height
    }
}

impl Drop for VirtualDisplayGuard {
    fn drop(&mut self) {
        unsafe {
            if !self.display.is_null() {
                let id = self.display_id;
                msg0_void(self.display, sel("release"));
                self.display = std::ptr::null_mut();
                info!("Released dark-screen CGVirtualDisplay id={id}");
            }
            if !self.queue.is_null() {
                dispatch_release(self.queue);
                self.queue = std::ptr::null_mut();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_virtual_display_dimensions_cleanly() {
        assert_eq!(resolve_virtual_dims(0, 0), (1920, 1080));
        assert_eq!(resolve_virtual_dims(1921, 1081), (1920, 1080));
        assert_eq!(resolve_virtual_dims(2560, 1440), (2560, 1440));
        assert_eq!(resolve_virtual_dims(9999, 9999), (3840, 2160));
    }

    #[test]
    fn probes_display_sleep_state_without_crashing() {
        let _ = is_display_asleep(0);
    }
}
