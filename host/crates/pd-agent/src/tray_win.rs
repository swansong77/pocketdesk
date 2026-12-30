#![cfg(target_os = "windows")]

use std::sync::{Arc, Mutex, MutexGuard, OnceLock};

fn lock_win_tray<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|e| {
        tracing::warn!("windows tray state mutex poisoned; recovering");
        e.into_inner()
    })
}

use anyhow::Result;
use pd_system::{ClipboardProvider, OsClipboard};
use windows::core::{w, PCWSTR};
use windows::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, POINT, RECT, TRUE, WPARAM};
use windows::Win32::Graphics::Gdi::{
    BeginPaint, CreateBitmap, CreateDIBSection, CreateSolidBrush, DeleteObject, DrawTextW,
    EndPaint, FillRect, InvalidateRect, SetBkMode, SetTextColor, StretchDIBits, BITMAPINFO,
    BITMAPINFOHEADER, BI_RGB, DIB_RGB_COLORS, DT_CENTER, DT_WORDBREAK, HBITMAP, PAINTSTRUCT,
    SRCCOPY, TRANSPARENT,
};
use windows::Win32::UI::Shell::{
    Shell_NotifyIconW, NIF_ICON, NIF_INFO, NIF_MESSAGE, NIF_TIP, NIM_ADD, NIM_DELETE,
    NOTIFYICONDATAW,
};
use windows::Win32::UI::WindowsAndMessaging::{
    AppendMenuW, CreateIconIndirect, CreatePopupMenu, CreateWindowExW, DefWindowProcW,
    DestroyIcon, DestroyMenu, DispatchMessageW, GetClientRect, GetCursorPos, GetMessageW,
    LoadIconW, MessageBoxW, PostMessageW, PostQuitMessage, RegisterClassExW, SetForegroundWindow,
    ShowWindow, TrackPopupMenu, TranslateMessage, BS_PUSHBUTTON, CW_USEDEFAULT, HICON, ICONINFO,
    IDI_APPLICATION, MB_ICONINFORMATION, MB_OK, MF_CHECKED, MF_GRAYED, MF_SEPARATOR, MF_STRING,
    MF_UNCHECKED, MSG, SW_HIDE, SW_SHOWNORMAL, TPM_BOTTOMALIGN, TPM_RIGHTBUTTON, WM_APP, WM_CLOSE,
    WM_COMMAND, WM_DESTROY, WM_LBUTTONDBLCLK, WM_LBUTTONUP, WM_PAINT, WM_RBUTTONUP, WNDCLASSEXW,
    WS_CAPTION, WS_CHILD, WS_MINIMIZEBOX, WS_OVERLAPPED, WS_SYSMENU, WS_VISIBLE,
};

use crate::autostart;
use crate::ui_assets;

const WM_TRAY_ICON: u32 = WM_APP + 1;
const IDM_SHOW_QR: usize = 1001;
const IDM_COPY_QR: usize = 1002;
const IDM_SETUP_CHECK: usize = 1003;
const IDM_EXIT: usize = 1004;
const IDM_TOGGLE_AUTOSTART: usize = 1005;
const IDM_COPY_CODE: usize = 1006;
const IDC_BTN_COPY: usize = 2001;
const IDC_BTN_REFRESH: usize = 2002;

pub struct TrayCallbacks {
    pub host_name: String,
    pub port: u16,
    pub lan_summary: String,
    pub tailscale_summary: String,
    pub generate_qr: Box<dyn Fn() -> Result<(String, String)> + Send + Sync>,
    pub setup_summary: String,
    pub show_qr_on_start: bool,
    pub shutdown_tx: Arc<tokio::sync::Notify>,
}

struct WinTrayState {
    host_name: String,
    port: u16,
    lan_summary: String,
    tailscale_summary: String,
    setup_summary: String,
    generate_qr: Box<dyn Fn() -> Result<(String, String)> + Send + Sync>,
    current_qr_json: String,
    current_pair_code: String,
    qr_w: u32,
    qr_h: u32,
    qr_bgra: Vec<u8>,
    qr_hwnd: isize,
}

static WIN_STATE: OnceLock<Mutex<WinTrayState>> = OnceLock::new();

fn to_wide_null(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn copy_wide_fixed<const N: usize>(dest: &mut [u16; N], s: &str) {
    let encoded: Vec<u16> = s.encode_utf16().take(N.saturating_sub(1)).collect();
    dest.fill(0);
    dest[..encoded.len()].copy_from_slice(&encoded);
}

fn rgba_to_bgra(rgba: &[u8]) -> Vec<u8> {
    let mut bgra = rgba.to_vec();
    for px in bgra.chunks_exact_mut(4) {
        px.swap(0, 2);
    }
    bgra
}

unsafe fn create_branded_hicon(size: u32) -> Option<HICON> {
    let rgba = ui_assets::generate_branded_icon_rgba(size);
    let bgra = rgba_to_bgra(&rgba);
    let bmi = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: size as i32,
            biHeight: -(size as i32),
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB.0,
            ..Default::default()
        },
        ..Default::default()
    };

    let mut bits_ptr: *mut core::ffi::c_void = std::ptr::null_mut();
    let hbm_color: HBITMAP = CreateDIBSection(
        None,
        &bmi,
        DIB_RGB_COLORS,
        &mut bits_ptr,
        None,
        0,
    )
    .ok()?;
    if !bits_ptr.is_null() {
        std::ptr::copy_nonoverlapping(bgra.as_ptr(), bits_ptr as *mut u8, bgra.len());
    }
    let hbm_mask = CreateBitmap(size as i32, size as i32, 1, 1, None);
    let icon_info = ICONINFO {
        fIcon: TRUE,
        xHotspot: 0,
        yHotspot: 0,
        hbmMask: hbm_mask,
        hbmColor: hbm_color,
    };
    let hicon = CreateIconIndirect(&icon_info).ok();
    let _ = DeleteObject(hbm_color);
    let _ = DeleteObject(hbm_mask);
    hicon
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

fn refresh_qr_pixels() {
    let Some(lock) = WIN_STATE.get() else {
        return;
    };
    let mut st = lock_win_tray(lock);
    if let Ok((fresh_json, fresh_code)) = (st.generate_qr)() {
        st.current_qr_json = fresh_json;
        st.current_pair_code = fresh_code;
    }
    if let Ok((w, h, rgba)) = ui_assets::render_qr_rgba(&st.current_qr_json, 260) {
        st.qr_w = w;
        st.qr_h = h;
        st.qr_bgra = rgba_to_bgra(&rgba);
    }
    let hwnd = HWND(st.qr_hwnd as *mut core::ffi::c_void);
    drop(st);
    if !hwnd.0.is_null() {
        unsafe {
            let _ = InvalidateRect(hwnd, None, TRUE);
        }
    }
}

unsafe fn show_qr_window() {
    refresh_qr_pixels();
    let Some(lock) = WIN_STATE.get() else {
        return;
    };
    let st = lock_win_tray(lock);
    let hwnd = HWND(st.qr_hwnd as *mut core::ffi::c_void);
    drop(st);
    if !hwnd.0.is_null() {
        let _ = ShowWindow(hwnd, SW_SHOWNORMAL);
        let _ = SetForegroundWindow(hwnd);
    }
}

pub fn run_windows_tray(cb: TrayCallbacks) -> Result<()> {
    unsafe {
        let hicon = create_branded_hicon(32)
            .unwrap_or_else(|| LoadIconW(None, IDI_APPLICATION).unwrap_or_default());

        let tray_class = w!("PocketDeskTrayWindow");
        let wc_tray = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(tray_wnd_proc),
            lpszClassName: tray_class,
            hIcon: hicon,
            ..Default::default()
        };
        RegisterClassExW(&wc_tray);

        let qr_class = w!("PocketDeskQrWindow");
        let wc_qr = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(qr_wnd_proc),
            lpszClassName: qr_class,
            hIcon: hicon,
            ..Default::default()
        };
        RegisterClassExW(&wc_qr);

        let hwnd = CreateWindowExW(
            Default::default(),
            tray_class,
            w!("PocketDesk Host"),
            WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            320,
            200,
            None,
            None,
            None,
            None,
        )?;

        let qr_hwnd = CreateWindowExW(
            Default::default(),
            qr_class,
            w!("PocketDesk Host — Pairing QR"),
            WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            390,
            490,
            None,
            None,
            None,
            None,
        )?;

        let _ = CreateWindowExW(
            Default::default(),
            w!("BUTTON"),
            w!("Copy Pairing JSON"),
            WS_CHILD | WS_VISIBLE | windows::Win32::UI::WindowsAndMessaging::WINDOW_STYLE(BS_PUSHBUTTON as u32),
            28,
            402,
            160,
            34,
            qr_hwnd,
            windows::Win32::UI::WindowsAndMessaging::HMENU(IDC_BTN_COPY as *mut core::ffi::c_void),
            None,
            None,
        );

        let _ = CreateWindowExW(
            Default::default(),
            w!("BUTTON"),
            w!("Refresh QR"),
            WS_CHILD | WS_VISIBLE | windows::Win32::UI::WindowsAndMessaging::WINDOW_STYLE(BS_PUSHBUTTON as u32),
            200,
            402,
            154,
            34,
            qr_hwnd,
            windows::Win32::UI::WindowsAndMessaging::HMENU(IDC_BTN_REFRESH as *mut core::ffi::c_void),
            None,
            None,
        );

        let _ = WIN_STATE.set(Mutex::new(WinTrayState {
            host_name: cb.host_name.clone(),
            port: cb.port,
            lan_summary: cb.lan_summary,
            tailscale_summary: cb.tailscale_summary,
            setup_summary: cb.setup_summary,
            generate_qr: cb.generate_qr,
            current_qr_json: String::new(),
            current_pair_code: String::new(),
            qr_w: 0,
            qr_h: 0,
            qr_bgra: Vec::new(),
            qr_hwnd: qr_hwnd.0 as isize,
        }));

        let mut nid = NOTIFYICONDATAW {
            cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
            hWnd: hwnd,
            uID: 1,
            uFlags: NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_INFO,
            uCallbackMessage: WM_TRAY_ICON,
            hIcon: hicon,
            ..Default::default()
        };
        copy_wide_fixed(
            &mut nid.szTip,
            &format!("PocketDesk Host v{} ({})", env!("CARGO_PKG_VERSION"), cb.host_name),
        );
        copy_wide_fixed(&mut nid.szInfoTitle, "PocketDesk Host Ready");
        copy_wide_fixed(
            &mut nid.szInfo,
            "Click the tray icon to show the pairing QR code or check status.",
        );

        let _ = Shell_NotifyIconW(NIM_ADD, &nid);
        if cb.show_qr_on_start {
            show_qr_window();
        } else {
            refresh_qr_pixels();
        }

        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }

        let _ = Shell_NotifyIconW(NIM_DELETE, &nid);
        let _ = DestroyIcon(hicon);
        cb.shutdown_tx.notify_waiters();
    }

    Ok(())
}

unsafe extern "system" fn tray_wnd_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match msg {
        WM_TRAY_ICON => {
            let ev = lparam.0 as u32;
            if ev == WM_LBUTTONUP || ev == WM_LBUTTONDBLCLK {
                show_qr_window();
            } else if ev == WM_RBUTTONUP {
                let mut pt = POINT::default();
                let _ = GetCursorPos(&mut pt);
                if let Ok(hmenu) = CreatePopupMenu() {
                    if let Some(lock) = WIN_STATE.get() {
                        let st = lock_win_tray(lock);
                        let hdr = to_wide_null(&format!(
                            "PocketDesk Host v{} · {} (:{})",
                            env!("CARGO_PKG_VERSION"),
                            st.host_name,
                            st.port
                        ));
                        let lan = to_wide_null(&format!("LAN: {}", st.lan_summary));
                        let ts = to_wide_null(&format!("Tailscale: {}", st.tailscale_summary));
                        let _ = AppendMenuW(hmenu, MF_STRING | MF_GRAYED, 0, PCWSTR(hdr.as_ptr()));
                        let _ = AppendMenuW(hmenu, MF_STRING | MF_GRAYED, 0, PCWSTR(lan.as_ptr()));
                        let _ = AppendMenuW(hmenu, MF_STRING | MF_GRAYED, 0, PCWSTR(ts.as_ptr()));
                        let _ = AppendMenuW(hmenu, MF_SEPARATOR, 0, PCWSTR::null());
                    }
                    let _ = AppendMenuW(hmenu, MF_STRING, IDM_SHOW_QR, w!("Show Pairing QR Code..."));
                    let code_label = WIN_STATE
                        .get()
                        .map(|m| {
                            let st = lock_win_tray(m);
                            format!("Copy Pair Code ({})", format_code_dash(&st.current_pair_code))
                        })
                        .unwrap_or_else(|| "Copy Pair Code".into());
                    let code_wide = to_wide_null(&code_label);
                    let _ = AppendMenuW(hmenu, MF_STRING, IDM_COPY_CODE, PCWSTR(code_wide.as_ptr()));
                    let _ = AppendMenuW(hmenu, MF_STRING, IDM_COPY_QR, w!("Copy Pairing JSON"));
                    let _ = AppendMenuW(hmenu, MF_STRING, IDM_SETUP_CHECK, w!("Setup & Encoder Check"));
                    let autostart_flag = if autostart::status().enabled {
                        MF_STRING | MF_CHECKED
                    } else {
                        MF_STRING | MF_UNCHECKED
                    };
                    let _ = AppendMenuW(
                        hmenu,
                        autostart_flag,
                        IDM_TOGGLE_AUTOSTART,
                        w!("Start Automatically on Restart"),
                    );
                    let _ = AppendMenuW(hmenu, MF_SEPARATOR, 0, PCWSTR::null());
                    let _ = AppendMenuW(hmenu, MF_STRING, IDM_EXIT, w!("Exit PocketDesk Host"));

                    let _ = SetForegroundWindow(hwnd);
                    let _ = TrackPopupMenu(
                        hmenu,
                        TPM_RIGHTBUTTON | TPM_BOTTOMALIGN,
                        pt.x,
                        pt.y,
                        0,
                        hwnd,
                        None,
                    );
                    let _ = PostMessageW(hwnd, 0, WPARAM(0), LPARAM(0));
                    let _ = DestroyMenu(hmenu);
                }
            }
            LRESULT(0)
        }
        WM_COMMAND => {
            let cmd = wparam.0 & 0xffff;
            match cmd {
                IDM_SHOW_QR => show_qr_window(),
                IDM_COPY_CODE => copy_current_code(),
                IDM_COPY_QR => copy_current_qr(),
                IDM_SETUP_CHECK => {
                    let body = WIN_STATE
                        .get()
                        .map(|m| lock_win_tray(m).setup_summary.clone())
                        .unwrap_or_else(|| "Diagnostics unavailable.".into());
                    let wide = to_wide_null(&body);
                    MessageBoxW(
                        hwnd,
                        PCWSTR(wide.as_ptr()),
                        w!("PocketDesk Host Setup Check"),
                        MB_OK | MB_ICONINFORMATION,
                    );
                }
                IDM_TOGGLE_AUTOSTART => {
                    let port = WIN_STATE
                        .get()
                        .map(|m| lock_win_tray(m).port)
                        .unwrap_or(47989);
                    if let Err(err) = autostart::toggle_from_tray(port) {
                        let wide = to_wide_null(&format!("Failed to update auto-start: {err}"));
                        MessageBoxW(
                            hwnd,
                            PCWSTR(wide.as_ptr()),
                            w!("PocketDesk Host Auto-Start"),
                            MB_OK | MB_ICONINFORMATION,
                        );
                    }
                }
                IDM_EXIT => PostQuitMessage(0),
                _ => {}
            }
            LRESULT(0)
        }
        WM_DESTROY => {
            PostQuitMessage(0);
            LRESULT(0)
        }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

fn copy_current_qr() {
    if let Some(lock) = WIN_STATE.get() {
        let mut st = lock_win_tray(lock);
        if st.current_qr_json.is_empty() {
            if let Ok((fresh_json, fresh_code)) = (st.generate_qr)() {
                st.current_qr_json = fresh_json;
                st.current_pair_code = fresh_code;
            }
        }
        let txt = st.current_qr_json.clone();
        drop(st);
        let _ = OsClipboard.write_text(&txt);
    }
}

fn copy_current_code() {
    if let Some(lock) = WIN_STATE.get() {
        let mut st = lock_win_tray(lock);
        if st.current_pair_code.is_empty() {
            if let Ok((fresh_json, fresh_code)) = (st.generate_qr)() {
                st.current_qr_json = fresh_json;
                st.current_pair_code = fresh_code;
            }
        }
        let dashed = format_code_dash(&st.current_pair_code);
        drop(st);
        let _ = OsClipboard.write_text(&dashed);
    }
}

unsafe extern "system" fn qr_wnd_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match msg {
        WM_COMMAND => {
            let cmd = wparam.0 & 0xffff;
            if cmd == IDC_BTN_COPY {
                copy_current_qr();
            } else if cmd == IDC_BTN_REFRESH {
                refresh_qr_pixels();
            }
            LRESULT(0)
        }
        WM_PAINT => {
            let mut ps = PAINTSTRUCT::default();
            let hdc = BeginPaint(hwnd, &mut ps);
            let mut rc = RECT::default();
            let _ = GetClientRect(hwnd, &mut rc);
            let bg = CreateSolidBrush(COLORREF(0x001D1511)); // #11151D dark slate (BGR)
            FillRect(hdc, &rc, bg);
            let _ = DeleteObject(bg);

            if let Some(lock) = WIN_STATE.get() {
                let st = lock_win_tray(lock);
                if st.qr_w > 0 && st.qr_h > 0 && !st.qr_bgra.is_empty() {
                    let bmi = BITMAPINFO {
                        bmiHeader: BITMAPINFOHEADER {
                            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                            biWidth: st.qr_w as i32,
                            biHeight: -(st.qr_h as i32),
                            biPlanes: 1,
                            biBitCount: 32,
                            biCompression: BI_RGB.0,
                            ..Default::default()
                        },
                        ..Default::default()
                    };
                    let _ = StretchDIBits(
                        hdc,
                        57,
                        24,
                        260,
                        260,
                        0,
                        0,
                        st.qr_w as i32,
                        st.qr_h as i32,
                        Some(st.qr_bgra.as_ptr().cast()),
                        &bmi,
                        DIB_RGB_COLORS,
                        SRCCOPY,
                    );
                }

                let _ = SetBkMode(hdc, TRANSPARENT);
                let _ = SetTextColor(hdc, COLORREF(0x00FAF8F0));
                let info = format!(
                    "Pair Code (No Camera): {}\r\nHost: {} (:{}) · v{} · LAN: {}\r\nTailscale: {}",
                    format_code_dash(&st.current_pair_code),
                    st.host_name,
                    st.port,
                    env!("CARGO_PKG_VERSION"),
                    st.lan_summary,
                    st.tailscale_summary
                );
                let mut wide = to_wide_null(&info);
                let text_len = wide.len().saturating_sub(1);
                let mut txt_rc = RECT {
                    left: 20,
                    top: 300,
                    right: 356,
                    bottom: 392,
                };
                let _ = DrawTextW(hdc, &mut wide[..text_len], &mut txt_rc, DT_CENTER | DT_WORDBREAK);
            }
            let _ = EndPaint(hwnd, &ps);
            LRESULT(0)
        }
        WM_CLOSE => {
            let _ = ShowWindow(hwnd, SW_HIDE);
            LRESULT(0)
        }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}
