#![cfg(target_os = "macos")]

use std::ffi::{c_char, c_void, CString};
use std::sync::{Arc, Mutex, OnceLock};

use anyhow::Result;
use pd_system::{check_host_permissions, request_host_permissions};

use crate::autostart;
use crate::ui_assets;

type Id = *mut c_void;
type Sel = *mut c_void;

#[repr(C)]
#[derive(Clone, Copy)]
struct NSPoint {
    x: f64,
    y: f64,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct NSSize {
    width: f64,
    height: f64,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct NSRect {
    origin: NSPoint,
    size: NSSize,
}

#[link(name = "AppKit", kind = "framework")]
extern "C" {}

#[link(name = "Foundation", kind = "framework")]
extern "C" {}

#[link(name = "objc", kind = "dylib")]
extern "C" {
    fn objc_getClass(name: *const c_char) -> Id;
    fn sel_registerName(name: *const c_char) -> Sel;
    fn objc_msgSend();
    fn objc_allocateClassPair(superclass: Id, name: *const c_char, extra_bytes: usize) -> Id;
    fn objc_registerClassPair(cls: Id);
    fn class_addMethod(cls: Id, name: Sel, imp: *const c_void, types: *const c_char) -> i8;
}

pub struct MacTrayCallbacks {
    pub host_name: String,
    pub port: u16,
    pub lan_summary: String,
    pub tailscale_summary: String,
    pub preferred_address: String,
    pub generate_qr: Box<dyn Fn() -> Result<(String, String)> + Send + Sync>,
    pub show_qr_on_start: bool,
    pub shutdown_tx: Arc<tokio::sync::Notify>,
}

struct MacTrayState {
    host_name: String,
    port: u16,
    lan_summary: String,
    tailscale_summary: String,
    preferred_address: String,
    generate_qr: Box<dyn Fn() -> Result<(String, String)> + Send + Sync>,
    current_qr_json: String,
    current_pair_code: String,
    shutdown_tx: Arc<tokio::sync::Notify>,
    app: Id,
    status_item: Id,
    dock_menu: Id,
    perm_menu_item: Id,
    pair_code_menu_item: Id,
    autostart_menu_item: Id,
    dock_autostart_item: Id,
    qr_window: Id,
    qr_image_view: Id,
    info_label: Id,
}

unsafe impl Send for MacTrayState {}
unsafe impl Sync for MacTrayState {}

static TRAY_STATE: OnceLock<Arc<Mutex<MacTrayState>>> = OnceLock::new();
static CLASSES_REGISTERED: OnceLock<()> = OnceLock::new();

fn cls(name: &str) -> Id {
    let c = CString::new(name).expect("valid class name");
    unsafe { objc_getClass(c.as_ptr()) }
}

fn sel(name: &str) -> Sel {
    let c = CString::new(name).expect("valid selector");
    unsafe { sel_registerName(c.as_ptr()) }
}

unsafe fn msg0(obj: Id, s: Sel) -> Id {
    let f: unsafe extern "C" fn(Id, Sel) -> Id = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s)
}

unsafe fn msg1(obj: Id, s: Sel, a1: Id) -> Id {
    let f: unsafe extern "C" fn(Id, Sel, Id) -> Id = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, a1)
}

unsafe fn msg2(obj: Id, s: Sel, a1: Id, a2: Id) -> Id {
    let f: unsafe extern "C" fn(Id, Sel, Id, Id) -> Id =
        std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, a1, a2)
}

unsafe fn msg3_title_sel(obj: Id, s: Sel, title: Id, action: Sel, key: Id) -> Id {
    let f: unsafe extern "C" fn(Id, Sel, Id, Sel, Id) -> Id =
        std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, title, action, key)
}

unsafe fn msg_void_id(obj: Id, s: Sel, a1: Id) {
    let f: unsafe extern "C" fn(Id, Sel, Id) = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, a1);
}

unsafe fn msg_void_bool(obj: Id, s: Sel, v: i8) {
    let f: unsafe extern "C" fn(Id, Sel, i8) = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, v);
}

unsafe fn msg_void_isize(obj: Id, s: Sel, v: isize) {
    let f: unsafe extern "C" fn(Id, Sel, isize) = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, v);
}

unsafe fn msg_id_f64(obj: Id, s: Sel, v: f64) -> Id {
    let f: unsafe extern "C" fn(Id, Sel, f64) -> Id =
        std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, v)
}

unsafe fn msg_void_size(obj: Id, s: Sel, sz: NSSize) {
    let f: unsafe extern "C" fn(Id, Sel, NSSize) = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, sz);
}

unsafe fn msg_id_rect(obj: Id, s: Sel, rect: NSRect) -> Id {
    let f: unsafe extern "C" fn(Id, Sel, NSRect) -> Id =
        std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, rect)
}

unsafe fn msg_void_rect(obj: Id, s: Sel, rect: NSRect) {
    let f: unsafe extern "C" fn(Id, Sel, NSRect) = std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, rect);
}

unsafe fn msg_id_window(obj: Id, s: Sel, rect: NSRect, style: usize, backing: usize, defer: i8) -> Id {
    let f: unsafe extern "C" fn(Id, Sel, NSRect, usize, usize, i8) -> Id =
        std::mem::transmute(objc_msgSend as *const ());
    f(obj, s, rect, style, backing, defer)
}

unsafe fn msg_data_bytes(bytes: *const u8, len: usize) -> Id {
    let f: unsafe extern "C" fn(Id, Sel, *const u8, usize) -> Id =
        std::mem::transmute(objc_msgSend as *const ());
    f(cls("NSData"), sel("dataWithBytes:length:"), bytes, len)
}

unsafe fn ns_str(text: &str) -> Id {
    let sanitized = text.replace('\0', "");
    let c = CString::new(sanitized).unwrap_or_else(|_| CString::new("").unwrap());
    let f: unsafe extern "C" fn(Id, Sel, *const c_char) -> Id =
        std::mem::transmute(objc_msgSend as *const ());
    f(cls("NSString"), sel("stringWithUTF8String:"), c.as_ptr())
}

unsafe fn ns_image_from_rgba(width: u32, height: u32, rgba: &[u8], pt_w: f64, pt_h: f64, template: bool) -> Id {
    let png = ui_assets::encode_rgba_to_png(width, height, rgba);
    let data = msg_data_bytes(png.as_ptr(), png.len());
    let alloc = msg0(cls("NSImage"), sel("alloc"));
    let img = msg1(alloc, sel("initWithData:"), data);
    if !img.is_null() {
        msg_void_size(img, sel("setSize:"), NSSize { width: pt_w, height: pt_h });
        if template {
            msg_void_bool(img, sel("setTemplate:"), 1);
        }
    }
    img
}

unsafe fn copy_to_pasteboard(text: &str) {
    let pb = msg0(cls("NSPasteboard"), sel("generalPasteboard"));
    if !pb.is_null() {
        let _ = msg0(pb, sel("clearContents"));
        let tp = ns_str("public.utf8-plain-text");
        let _ = msg2(pb, sel("setString:forType:"), ns_str(text), tp);
    }
}

fn current_perm_flags() -> (bool, bool) {
    let perms = check_host_permissions();
    let screen = perms
        .iter()
        .find(|p| p.id == "screen_recording")
        .map(|p| p.granted)
        .unwrap_or(false);
    let ax = perms
        .iter()
        .find(|p| p.id == "accessibility")
        .map(|p| p.granted)
        .unwrap_or(false);
    (screen, ax)
}

fn format_permissions_label() -> String {
    let (screen_ok, ax_ok) = current_perm_flags();
    let screen = if screen_ok { "OK" } else { "Needed" };
    let ax = if ax_ok { "OK" } else { "Needed" };
    if screen_ok && ax_ok {
        format!("Permissions: Screen {screen} · Control {ax}")
    } else {
        format!("⚠ Permissions: Screen {screen} · Control {ax}")
    }
}

fn format_code_dash(code: &str) -> String {
    if code.len() == 6 {
        format!("{}-{}", &code[..3], &code[3..])
    } else if code.is_empty() {
        "------".into()
    } else {
        code.to_string()
    }
}

fn format_qr_info_text(host_name: &str, port: u16, lan: &str, ts: &str, pair_code: &str) -> String {
    let (screen_ok, ax_ok) = current_perm_flags();
    let dashed = format_code_dash(pair_code);
    if screen_ok && ax_ok {
        format!(
            "Pair Code (No Camera): {dashed}\nHost: {host_name} (:{port}) · v{}\nLAN: {lan} · Tailscale: {ts}",
            env!("CARGO_PKG_VERSION")
        )
    } else {
        format!(
            "Pair Code (No Camera): {dashed} · ⚠ Grant Permissions\nHost: {host_name} (:{port}) · v{} · LAN: {lan}\nEnable Screen Recording & Control, then Restart Host",
            env!("CARGO_PKG_VERSION")
        )
    }
}

unsafe fn refresh_permissions_ui() {
    let Some(st_arc) = TRAY_STATE.get() else {
        return;
    };
    let (status_item, perm_item, code_item, info_label, info_text, pair_code) = {
        let st = st_arc.lock().expect("tray state lock");
        (
            st.status_item,
            st.perm_menu_item,
            st.pair_code_menu_item,
            st.info_label,
            format_qr_info_text(
                &st.host_name,
                st.port,
                &st.lan_summary,
                &st.tailscale_summary,
                &st.current_pair_code,
            ),
            st.current_pair_code.clone(),
        )
    };
    let (screen_ok, ax_ok) = current_perm_flags();
    if !perm_item.is_null() {
        msg_void_id(perm_item, sel("setTitle:"), ns_str(&format_permissions_label()));
    }
    if !code_item.is_null() {
        let lbl = format!("Copy Pair Code ({})", format_code_dash(&pair_code));
        msg_void_id(code_item, sel("setTitle:"), ns_str(&lbl));
    }
    if !info_label.is_null() {
        msg_void_id(info_label, sel("setStringValue:"), ns_str(&info_text));
    }
    if !status_item.is_null() {
        let button = msg0(status_item, sel("button"));
        if !button.is_null() {
            if screen_ok && ax_ok {
                msg_void_id(button, sel("setTitle:"), ns_str(""));
                msg_void_id(
                    button,
                    sel("setToolTip:"),
                    ns_str(&format!("PocketDesk Host v{} · Ready", env!("CARGO_PKG_VERSION"))),
                );
            } else {
                msg_void_id(button, sel("setTitle:"), ns_str(" !"));
                msg_void_id(
                    button,
                    sel("setToolTip:"),
                    ns_str(&format!(
                        "PocketDesk Host v{} — Screen Recording or Accessibility Permission Needed",
                        env!("CARGO_PKG_VERSION")
                    )),
                );
            }
        }
    }
}

unsafe fn refresh_qr_image_and_show(show_window: bool) {
    let Some(state_arc) = TRAY_STATE.get() else {
        return;
    };
    let (qr_json, image_view, window, app) = {
        let mut st = state_arc.lock().expect("tray state lock");
        if let Ok((fresh_json, fresh_code)) = (st.generate_qr)() {
            st.current_qr_json = fresh_json;
            st.current_pair_code = fresh_code;
        }
        (st.current_qr_json.clone(), st.qr_image_view, st.qr_window, st.app)
    };

    refresh_permissions_ui();

    if let Ok((w, h, rgba)) = ui_assets::render_qr_rgba(&qr_json, 280) {
        let qr_img = ns_image_from_rgba(w, h, &rgba, 270.0, 270.0, false);
        if !qr_img.is_null() && !image_view.is_null() {
            msg_void_id(image_view, sel("setImage:"), qr_img);
        }
    }

    if show_window && !window.is_null() {
        msg_void_bool(app, sel("activateIgnoringOtherApps:"), 1);
        msg_void_id(window, sel("makeKeyAndOrderFront:"), std::ptr::null_mut());
    }
}

unsafe fn build_qr_window(state_arc: &Arc<Mutex<MacTrayState>>) {
    let st = state_arc.lock().expect("tray state lock");
    let frame = NSRect {
        origin: NSPoint { x: 0.0, y: 0.0 },
        size: NSSize { width: 380.0, height: 500.0 },
    };
    // Titled | Closable | Miniaturizable = 7
    let win_alloc = msg0(cls("NSWindow"), sel("alloc"));
    let win = msg_id_window(win_alloc, sel("initWithContentRect:styleMask:backing:defer:"), frame, 7, 2, 0);
    msg_void_bool(win, sel("setReleasedWhenClosed:"), 0);
    msg_void_id(win, sel("setTitle:"), ns_str("PocketDesk Host — Pairing QR"));
    let _ = msg0(win, sel("center"));

    let content = msg0(win, sel("contentView"));

    // Title label
    let title_lbl = msg1(
        cls("NSTextField"),
        sel("labelWithString:"),
        ns_str("Scan QR with PocketDesk"),
    );
    msg_void_rect(
        title_lbl,
        sel("setFrame:"),
        NSRect {
            origin: NSPoint { x: 24.0, y: 454.0 },
            size: NSSize { width: 332.0, height: 24.0 },
        },
    );
    msg_void_isize(title_lbl, sel("setAlignment:"), 1); // NSTextAlignmentCenter = 1
    let font = msg_id_f64(cls("NSFont"), sel("boldSystemFontOfSize:"), 15.0);
    msg_void_id(title_lbl, sel("setFont:"), font);
    msg_void_id(content, sel("addSubview:"), title_lbl);

    // QR image view
    let img_alloc = msg0(cls("NSImageView"), sel("alloc"));
    let img_view = msg_id_rect(
        img_alloc,
        sel("initWithFrame:"),
        NSRect {
            origin: NSPoint { x: 55.0, y: 168.0 },
            size: NSSize { width: 270.0, height: 270.0 },
        },
    );
    msg_void_isize(img_view, sel("setImageScaling:"), 0); // ProportionallyDown
    msg_void_id(content, sel("addSubview:"), img_view);

    // Host / Network info label
    let info_text = format_qr_info_text(
        &st.host_name,
        st.port,
        &st.lan_summary,
        &st.tailscale_summary,
        &st.current_pair_code,
    );
    let info_lbl = msg1(cls("NSTextField"), sel("labelWithString:"), ns_str(&info_text));
    msg_void_rect(
        info_lbl,
        sel("setFrame:"),
        NSRect {
            origin: NSPoint { x: 24.0, y: 74.0 },
            size: NSSize { width: 332.0, height: 80.0 },
        },
    );
    msg_void_isize(info_lbl, sel("setAlignment:"), 1);
    let small_font = msg_id_f64(cls("NSFont"), sel("systemFontOfSize:"), 11.5);
    msg_void_id(info_lbl, sel("setFont:"), small_font);
    msg_void_id(content, sel("addSubview:"), info_lbl);

    let target = msg0(cls("PocketDeskTarget"), sel("alloc"));
    let target = msg0(target, sel("init"));
    let _ = msg0(target, sel("retain"));

    // Copy Pairing JSON button
    let f_btn: unsafe extern "C" fn(Id, Sel, Id, Id, Sel) -> Id =
        std::mem::transmute(objc_msgSend as *const ());
    let copy_btn = f_btn(
        cls("NSButton"),
        sel("buttonWithTitle:target:action:"),
        ns_str("Copy Pairing JSON"),
        target,
        sel("onCopyQr:"),
    );
    msg_void_rect(
        copy_btn,
        sel("setFrame:"),
        NSRect {
            origin: NSPoint { x: 30.0, y: 22.0 },
            size: NSSize { width: 162.0, height: 34.0 },
        },
    );
    msg_void_id(content, sel("addSubview:"), copy_btn);

    let refresh_btn = f_btn(
        cls("NSButton"),
        sel("buttonWithTitle:target:action:"),
        ns_str("Refresh QR Code"),
        target,
        sel("onRefreshQr:"),
    );
    msg_void_rect(
        refresh_btn,
        sel("setFrame:"),
        NSRect {
            origin: NSPoint { x: 204.0, y: 22.0 },
            size: NSSize { width: 146.0, height: 34.0 },
        },
    );
    msg_void_id(content, sel("addSubview:"), refresh_btn);

    let _ = msg0(win, sel("retain"));
    let _ = msg0(img_view, sel("retain"));
    let _ = msg0(info_lbl, sel("retain"));

    drop(st);
    let mut st_mut = state_arc.lock().expect("tray state lock");
    st_mut.qr_window = win;
    st_mut.qr_image_view = img_view;
    st_mut.info_label = info_lbl;
}

extern "C" fn on_show_qr(_self: Id, _cmd: Sel, _sender: Id) {
    unsafe {
        refresh_permissions_ui();
        refresh_qr_image_and_show(true);
    }
}

extern "C" fn on_refresh_qr(_self: Id, _cmd: Sel, _sender: Id) {
    unsafe { refresh_qr_image_and_show(false) };
}

extern "C" fn on_copy_qr(_self: Id, _cmd: Sel, _sender: Id) {
    if let Some(st_arc) = TRAY_STATE.get() {
        let mut st = st_arc.lock().expect("tray state lock");
        if st.current_qr_json.is_empty() {
            if let Ok((fresh_json, fresh_code)) = (st.generate_qr)() {
                st.current_qr_json = fresh_json;
                st.current_pair_code = fresh_code;
            }
        }
        let txt = st.current_qr_json.clone();
        drop(st);
        unsafe { copy_to_pasteboard(&txt) };
    }
}

extern "C" fn on_copy_pair_code(_self: Id, _cmd: Sel, _sender: Id) {
    if let Some(st_arc) = TRAY_STATE.get() {
        let mut st = st_arc.lock().expect("tray state lock");
        if st.current_pair_code.is_empty() {
            if let Ok((fresh_json, fresh_code)) = (st.generate_qr)() {
                st.current_qr_json = fresh_json;
                st.current_pair_code = fresh_code;
            }
        }
        let code = st.current_pair_code.clone();
        drop(st);
        unsafe {
            copy_to_pasteboard(&format_code_dash(&code));
            refresh_permissions_ui();
        }
    }
}

extern "C" fn on_copy_address(_self: Id, _cmd: Sel, _sender: Id) {
    if let Some(st_arc) = TRAY_STATE.get() {
        let addr = st_arc.lock().expect("tray state lock").preferred_address.clone();
        unsafe { copy_to_pasteboard(&addr) };
    }
}

extern "C" fn on_request_perms(_self: Id, _cmd: Sel, _sender: Id) {
    let perms = request_host_permissions();
    let missing_ax = perms.iter().any(|p| p.id == "accessibility" && !p.granted);
    let missing_sc = perms.iter().any(|p| p.id == "screen_recording" && !p.granted);
    if missing_sc {
        let _ = std::process::Command::new("open")
            .arg("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            .spawn();
    }
    if missing_ax {
        let _ = std::process::Command::new("open")
            .arg("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            .spawn();
    }
    unsafe { refresh_permissions_ui() };
}

extern "C" fn on_reset_and_request_perms(_self: Id, _cmd: Sel, _sender: Id) {
    let (screen_ok, ax_ok) = current_perm_flags();
    if !screen_ok {
        let _ = std::process::Command::new("tccutil")
            .args(["reset", "ScreenCapture", "dev.pocketdesk.host"])
            .output();
    }
    if !ax_ok {
        let _ = std::process::Command::new("tccutil")
            .args(["reset", "Accessibility", "dev.pocketdesk.host"])
            .output();
    }
    on_request_perms(_self, _cmd, _sender);
}

extern "C" fn on_restart_host(_self: Id, _cmd: Sel, _sender: Id) {
    let uid = std::process::Command::new("id")
        .arg("-u")
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "501".to_string());

    if autostart::status().enabled {
        let _ = std::process::Command::new("launchctl")
            .args(["kickstart", "-k", &format!("gui/{uid}/dev.pocketdesk.agent")])
            .spawn();
        return;
    }

    if let Ok(exe) = autostart::resolve_preferred_executable() {
        let target = exe
            .to_str()
            .and_then(|s| s.split(".app/Contents/MacOS/").next().map(|b| format!("{b}.app")))
            .unwrap_or_else(|| exe.display().to_string());
        let escaped = target.replace('\'', "'\\''");
        let _ = std::process::Command::new("sh")
            .args(["-c", &format!("sleep 0.5 && open -n '{escaped}'")])
            .spawn();
    }
    on_quit(_self, _cmd, _sender);
}

extern "C" fn on_open_accessibility(_self: Id, _cmd: Sel, _sender: Id) {
    let _ = std::process::Command::new("open")
        .arg("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        .spawn();
}

extern "C" fn on_open_screen_recording(_self: Id, _cmd: Sel, _sender: Id) {
    let _ = std::process::Command::new("open")
        .arg("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        .spawn();
}

extern "C" fn on_toggle_autostart(_self: Id, _cmd: Sel, _sender: Id) {
    if let Some(st_arc) = TRAY_STATE.get() {
        let (port, item, dock_item) = {
            let st = st_arc.lock().expect("tray state lock");
            (st.port, st.autostart_menu_item, st.dock_autostart_item)
        };
        match autostart::toggle_from_tray(port) {
            Ok(updated) => unsafe {
                let state_val: isize = if updated.enabled { 1 } else { 0 };
                if !item.is_null() {
                    msg_void_isize(item, sel("setState:"), state_val);
                }
                if !dock_item.is_null() {
                    msg_void_isize(dock_item, sel("setState:"), state_val);
                }
            },
            Err(err) => {
                tracing::error!("Failed to toggle macOS auto-start: {err}");
            }
        }
    }
}

extern "C" fn on_quit(_self: Id, _cmd: Sel, _sender: Id) {
    if let Some(st_arc) = TRAY_STATE.get() {
        let st = st_arc.lock().expect("tray state lock");
        st.shutdown_tx.notify_waiters();
        let app = st.app;
        drop(st);
        unsafe { msg_void_id(app, sel("terminate:"), std::ptr::null_mut()) };
    }
}

extern "C" fn app_should_terminate_after_last_win(_self: Id, _cmd: Sel, _app: Id) -> i8 {
    0 // Keep menu bar host running when QR window closes
}

extern "C" fn app_should_handle_reopen(_self: Id, _cmd: Sel, _app: Id, has_visible: i8) -> i8 {
    if has_visible == 0 {
        unsafe { refresh_qr_image_and_show(true) };
    }
    1
}

extern "C" fn app_dock_menu(_self: Id, _cmd: Sel, _app: Id) -> Id {
    if let Some(st_arc) = TRAY_STATE.get() {
        return st_arc.lock().expect("tray state lock").dock_menu;
    }
    std::ptr::null_mut()
}

extern "C" fn menu_will_open(_self: Id, _cmd: Sel, _menu: Id) {
    unsafe { refresh_permissions_ui() };
}

unsafe fn register_objc_classes() {
    CLASSES_REGISTERED.get_or_init(|| {
        let ns_object = cls("NSObject");
        let c_types_v = CString::new("v@:@").unwrap();
        let c_types_b1 = CString::new("c@:@").unwrap();
        let c_types_b2 = CString::new("c@:@c").unwrap();
        let c_types_id = CString::new("@@:@").unwrap();

        let target_name = CString::new("PocketDeskTarget").unwrap();
        let target_cls = objc_allocateClassPair(ns_object, target_name.as_ptr(), 0);
        class_addMethod(target_cls, sel("onShowQr:"), on_show_qr as *const c_void, c_types_v.as_ptr());
        class_addMethod(target_cls, sel("onRefreshQr:"), on_refresh_qr as *const c_void, c_types_v.as_ptr());
        class_addMethod(target_cls, sel("onCopyQr:"), on_copy_qr as *const c_void, c_types_v.as_ptr());
        class_addMethod(target_cls, sel("onCopyPairCode:"), on_copy_pair_code as *const c_void, c_types_v.as_ptr());
        class_addMethod(target_cls, sel("onCopyAddress:"), on_copy_address as *const c_void, c_types_v.as_ptr());
        class_addMethod(target_cls, sel("onRequestPerms:"), on_request_perms as *const c_void, c_types_v.as_ptr());
        class_addMethod(target_cls, sel("onResetAndRequestPerms:"), on_reset_and_request_perms as *const c_void, c_types_v.as_ptr());
        class_addMethod(target_cls, sel("onOpenAccessibility:"), on_open_accessibility as *const c_void, c_types_v.as_ptr());
        class_addMethod(target_cls, sel("onOpenScreenRecording:"), on_open_screen_recording as *const c_void, c_types_v.as_ptr());
        class_addMethod(target_cls, sel("onToggleAutostart:"), on_toggle_autostart as *const c_void, c_types_v.as_ptr());
        class_addMethod(target_cls, sel("onRestartHost:"), on_restart_host as *const c_void, c_types_v.as_ptr());
        class_addMethod(target_cls, sel("onQuit:"), on_quit as *const c_void, c_types_v.as_ptr());
        objc_registerClassPair(target_cls);

        let del_name = CString::new("PocketDeskAppDelegate").unwrap();
        let del_cls = objc_allocateClassPair(ns_object, del_name.as_ptr(), 0);
        class_addMethod(
            del_cls,
            sel("applicationShouldTerminateAfterLastWindowClosed:"),
            app_should_terminate_after_last_win as *const c_void,
            c_types_b1.as_ptr(),
        );
        class_addMethod(
            del_cls,
            sel("applicationShouldHandleReopen:hasVisibleWindows:"),
            app_should_handle_reopen as *const c_void,
            c_types_b2.as_ptr(),
        );
        class_addMethod(
            del_cls,
            sel("applicationDockMenu:"),
            app_dock_menu as *const c_void,
            c_types_id.as_ptr(),
        );
        class_addMethod(
            del_cls,
            sel("menuWillOpen:"),
            menu_will_open as *const c_void,
            c_types_v.as_ptr(),
        );
        objc_registerClassPair(del_cls);
    });
}

unsafe fn add_menu_item(menu: Id, title: &str, action: Option<&str>, target: Id) -> Id {
    add_menu_item_with_key(menu, title, action, target, "")
}

unsafe fn add_menu_item_with_key(
    menu: Id,
    title: &str,
    action: Option<&str>,
    target: Id,
    key_equivalent: &str,
) -> Id {
    let alloc = msg0(cls("NSMenuItem"), sel("alloc"));
    let action_sel = action.map(sel).unwrap_or(std::ptr::null_mut());
    let item = msg3_title_sel(
        alloc,
        sel("initWithTitle:action:keyEquivalent:"),
        ns_str(title),
        action_sel,
        ns_str(key_equivalent),
    );
    if action.is_some() && !target.is_null() {
        msg_void_id(item, sel("setTarget:"), target);
    } else {
        msg_void_bool(item, sel("setEnabled:"), 0);
    }
    msg_void_id(menu, sel("addItem:"), item);
    item
}

pub fn run_macos_tray(cb: MacTrayCallbacks) -> Result<()> {
    unsafe {
        let pool = msg0(msg0(cls("NSAutoreleasePool"), sel("alloc")), sel("init"));
        register_objc_classes();

        let app = msg0(cls("NSApplication"), sel("sharedApplication"));
        // NSApplicationActivationPolicyRegular (0) makes the app visible in Dock,
        // Cmd+Tab, and Menu Bar.
        msg_void_isize(app, sel("setActivationPolicy:"), 0);

        let app_icon_rgba = ui_assets::generate_branded_icon_rgba(256);
        let app_icon = ns_image_from_rgba(256, 256, &app_icon_rgba, 128.0, 128.0, false);
        if !app_icon.is_null() {
            msg_void_id(app, sel("setApplicationIconImage:"), app_icon);
        }

        let target = msg0(msg0(cls("PocketDeskTarget"), sel("alloc")), sel("init"));
        let _ = msg0(target, sel("retain"));

        let delegate = msg0(msg0(cls("PocketDeskAppDelegate"), sel("alloc")), sel("init"));
        let _ = msg0(delegate, sel("retain"));
        msg_void_id(app, sel("setDelegate:"), delegate);

        // Top-right NSStatusBar item
        let status_bar = msg0(cls("NSStatusBar"), sel("systemStatusBar"));
        let status_item = msg_id_f64(status_bar, sel("statusItemWithLength:"), -1.0);
        let _ = msg0(status_item, sel("retain"));
        let button = msg0(status_item, sel("button"));
        if !button.is_null() {
            let tmpl_rgba = ui_assets::generate_template_menubar_icon_rgba(36);
            let tmpl_img = ns_image_from_rgba(36, 36, &tmpl_rgba, 18.0, 18.0, true);
            msg_void_id(button, sel("setImage:"), tmpl_img);
            msg_void_id(
                button,
                sel("setToolTip:"),
                ns_str(&format!("PocketDesk Host v{}", env!("CARGO_PKG_VERSION"))),
            );
        }

        // Main status bar menu
        let menu = msg0(msg0(cls("NSMenu"), sel("alloc")), sel("init"));
        msg_void_bool(menu, sel("setAutoenablesItems:"), 0);
        msg_void_id(menu, sel("setDelegate:"), delegate);

        add_menu_item(
            menu,
            &format!(
                "PocketDesk Host v{} · {} (:{})",
                env!("CARGO_PKG_VERSION"),
                cb.host_name,
                cb.port
            ),
            None,
            std::ptr::null_mut(),
        );
        add_menu_item(menu, &format!("LAN: {}", cb.lan_summary), None, std::ptr::null_mut());
        add_menu_item(menu, &format!("Tailscale: {}", cb.tailscale_summary), None, std::ptr::null_mut());
        let perm_item = add_menu_item(menu, &format_permissions_label(), None, std::ptr::null_mut());
        let _ = msg0(perm_item, sel("retain"));

        msg_void_id(menu, sel("addItem:"), msg0(cls("NSMenuItem"), sel("separatorItem")));
        add_menu_item(menu, "Show Pairing QR Code…", Some("onShowQr:"), target);
        let pair_code_item = add_menu_item(menu, "Copy Pair Code (------)", Some("onCopyPairCode:"), target);
        let _ = msg0(pair_code_item, sel("retain"));
        add_menu_item(menu, "Copy Pairing JSON", Some("onCopyQr:"), target);
        add_menu_item(menu, "Copy Host Address", Some("onCopyAddress:"), target);

        msg_void_id(menu, sel("addItem:"), msg0(cls("NSMenuItem"), sel("separatorItem")));
        let autostart_enabled = autostart::status().enabled;
        let autostart_item = add_menu_item(
            menu,
            "Start Automatically on Restart",
            Some("onToggleAutostart:"),
            target,
        );
        let _ = msg0(autostart_item, sel("retain"));
        msg_void_isize(autostart_item, sel("setState:"), if autostart_enabled { 1 } else { 0 });

        msg_void_id(menu, sel("addItem:"), msg0(cls("NSMenuItem"), sel("separatorItem")));
        add_menu_item(menu, "Request / Refresh Permissions…", Some("onRequestPerms:"), target);
        add_menu_item(menu, "Reset Stale Permissions & Open Settings…", Some("onResetAndRequestPerms:"), target);
        add_menu_item(menu, "Open Accessibility Settings…", Some("onOpenAccessibility:"), target);
        add_menu_item(menu, "Open Screen Recording Settings…", Some("onOpenScreenRecording:"), target);

        msg_void_id(menu, sel("addItem:"), msg0(cls("NSMenuItem"), sel("separatorItem")));
        add_menu_item(menu, "Restart Host Service", Some("onRestartHost:"), target);
        add_menu_item(menu, "Quit PocketDesk Host", Some("onQuit:"), target);

        msg_void_id(status_item, sel("setMenu:"), menu);

        // App Menu Bar (Quit shortcut Cmd+Q & Show QR Cmd+R)
        let app_menubar = msg0(msg0(cls("NSMenu"), sel("alloc")), sel("init"));
        let app_menu_item = msg0(msg0(cls("NSMenuItem"), sel("alloc")), sel("init"));
        msg_void_id(app_menu_item, sel("setTitle:"), ns_str("PocketDesk Host"));
        let app_submenu = msg0(msg0(cls("NSMenu"), sel("alloc")), sel("init"));
        msg_void_id(app_submenu, sel("setTitle:"), ns_str("PocketDesk Host"));
        add_menu_item(
            app_submenu,
            &format!("PocketDesk Host v{}", env!("CARGO_PKG_VERSION")),
            None,
            std::ptr::null_mut(),
        );
        msg_void_id(app_submenu, sel("addItem:"), msg0(cls("NSMenuItem"), sel("separatorItem")));
        add_menu_item_with_key(app_submenu, "Show Pairing QR Code…", Some("onShowQr:"), target, "r");
        msg_void_id(app_submenu, sel("addItem:"), msg0(cls("NSMenuItem"), sel("separatorItem")));
        add_menu_item_with_key(app_submenu, "Quit PocketDesk Host", Some("onQuit:"), target, "q");
        msg_void_id(app_menu_item, sel("setSubmenu:"), app_submenu);
        msg_void_id(app_menubar, sel("addItem:"), app_menu_item);
        msg_void_id(app, sel("setMainMenu:"), app_menubar);

        // Dock menu
        let dock_menu = msg0(msg0(cls("NSMenu"), sel("alloc")), sel("init"));
        let _ = msg0(dock_menu, sel("retain"));
        add_menu_item(dock_menu, "Show Pairing QR Code…", Some("onShowQr:"), target);
        add_menu_item(dock_menu, "Copy Pairing JSON", Some("onCopyQr:"), target);
        let dock_autostart_item = add_menu_item(
            dock_menu,
            "Start Automatically on Restart",
            Some("onToggleAutostart:"),
            target,
        );
        let _ = msg0(dock_autostart_item, sel("retain"));
        msg_void_isize(dock_autostart_item, sel("setState:"), if autostart_enabled { 1 } else { 0 });
        add_menu_item(dock_menu, "Open Accessibility Settings…", Some("onOpenAccessibility:"), target);

        let state_arc = Arc::new(Mutex::new(MacTrayState {
            host_name: cb.host_name,
            port: cb.port,
            lan_summary: cb.lan_summary,
            tailscale_summary: cb.tailscale_summary,
            preferred_address: cb.preferred_address,
            generate_qr: cb.generate_qr,
            current_qr_json: String::new(),
            current_pair_code: String::new(),
            shutdown_tx: cb.shutdown_tx,
            app,
            status_item,
            dock_menu,
            perm_menu_item: perm_item,
            pair_code_menu_item: pair_code_item,
            autostart_menu_item: autostart_item,
            dock_autostart_item,
            qr_window: std::ptr::null_mut(),
            qr_image_view: std::ptr::null_mut(),
            info_label: std::ptr::null_mut(),
        }));
        let _ = TRAY_STATE.set(Arc::clone(&state_arc));

        let (screen_ok, ax_ok) = current_perm_flags();
        if !screen_ok || !ax_ok {
            let _ = request_host_permissions();
        }

        build_qr_window(&state_arc);
        refresh_permissions_ui();
        refresh_qr_image_and_show(cb.show_qr_on_start);

        let _ = msg0(app, sel("run"));
        let _ = msg0(pool, sel("drain"));
    }

    Ok(())
}
