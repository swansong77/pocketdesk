#![cfg(target_os = "windows")]

use std::sync::Arc;

use anyhow::Result;
use windows::core::{w, PCWSTR};
use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, WPARAM};
use windows::Win32::UI::Shell::{
    Shell_NotifyIconW, NIF_ICON, NIF_INFO, NIF_MESSAGE, NIF_TIP, NIM_ADD, NIM_DELETE,
    NOTIFYICONDATAW,
};
use windows::Win32::UI::WindowsAndMessaging::{
    AppendMenuW, CreatePopupMenu, CreateWindowExW, DefWindowProcW, DestroyMenu, DispatchMessageW,
    GetCursorPos, GetMessageW, LoadIconW, MessageBoxW, PostMessageW, PostQuitMessage,
    RegisterClassExW, SetForegroundWindow, TrackPopupMenu, TranslateMessage, CW_USEDEFAULT,
    IDI_APPLICATION, MB_ICONINFORMATION, MB_OK, MF_SEPARATOR, MF_STRING, MSG, TPM_BOTTOMALIGN,
    TPM_RIGHTBUTTON, WM_APP, WM_COMMAND, WM_DESTROY, WM_RBUTTONUP, WNDCLASSEXW, WS_OVERLAPPEDWINDOW,
};

const WM_TRAY_ICON: u32 = WM_APP + 1;
const IDM_SHOW_QR: usize = 1001;
const IDM_SETUP_CHECK: usize = 1002;
const IDM_EXIT: usize = 1003;

static TRAY_QR_SUMMARY: std::sync::OnceLock<String> = std::sync::OnceLock::new();
static TRAY_SETUP_SUMMARY: std::sync::OnceLock<String> = std::sync::OnceLock::new();

pub struct TrayCallbacks {
    pub host_name: String,
    pub qr_summary: String,
    pub setup_summary: String,
    pub shutdown_tx: Arc<tokio::sync::Notify>,
}

fn to_wide_null(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn copy_wide_fixed<const N: usize>(dest: &mut [u16; N], s: &str) {
    let encoded: Vec<u16> = s.encode_utf16().take(N.saturating_sub(1)).collect();
    dest.fill(0);
    dest[..encoded.len()].copy_from_slice(&encoded);
}

pub fn run_windows_tray(cb: TrayCallbacks) -> Result<()> {
    let _ = TRAY_QR_SUMMARY.set(cb.qr_summary);
    let _ = TRAY_SETUP_SUMMARY.set(cb.setup_summary);

    unsafe {
        let class_name = w!("PocketDeskTrayWindow");
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(tray_wnd_proc),
            lpszClassName: class_name,
            hIcon: LoadIconW(None, IDI_APPLICATION).unwrap_or_default(),
            ..Default::default()
        };
        RegisterClassExW(&wc);

        let hwnd = CreateWindowExW(
            Default::default(),
            class_name,
            w!("PocketDesk Agent"),
            WS_OVERLAPPEDWINDOW,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            CW_USEDEFAULT,
            None,
            None,
            None,
            None,
        )?;

        let mut nid = NOTIFYICONDATAW {
            cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
            hWnd: hwnd,
            uID: 1,
            uFlags: NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_INFO,
            uCallbackMessage: WM_TRAY_ICON,
            hIcon: LoadIconW(None, IDI_APPLICATION).unwrap_or_default(),
            ..Default::default()
        };
        copy_wide_fixed(&mut nid.szTip, &format!("PocketDesk ({})", cb.host_name));
        copy_wide_fixed(&mut nid.szInfoTitle, "PocketDesk Ready");
        copy_wide_fixed(
            &mut nid.szInfo,
            "Host agent active on LAN & Tailscale. Right-click tray icon for QR & setup.",
        );

        let _ = Shell_NotifyIconW(NIM_ADD, &nid);

        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }

        let _ = Shell_NotifyIconW(NIM_DELETE, &nid);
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
            if lparam.0 as u32 == WM_RBUTTONUP {
                let mut pt = POINT::default();
                let _ = GetCursorPos(&mut pt);
                if let Ok(hmenu) = CreatePopupMenu() {
                    let _ = AppendMenuW(hmenu, MF_STRING, IDM_SHOW_QR, w!("Show Pairing JSON / QR"));
                    let _ = AppendMenuW(hmenu, MF_STRING, IDM_SETUP_CHECK, w!("Setup & Encoder Check"));
                    let _ = AppendMenuW(hmenu, MF_SEPARATOR, 0, PCWSTR::null());
                    let _ = AppendMenuW(hmenu, MF_STRING, IDM_EXIT, w!("Exit PocketDesk"));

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
                IDM_SHOW_QR => {
                    let body = TRAY_QR_SUMMARY
                        .get()
                        .map(|s| s.as_str())
                        .unwrap_or("Run pd-agent --print-qr for terminal QR.");
                    let wide = to_wide_null(body);
                    MessageBoxW(
                        hwnd,
                        PCWSTR(wide.as_ptr()),
                        w!("PocketDesk Pairing Payload"),
                        MB_OK | MB_ICONINFORMATION,
                    );
                }
                IDM_SETUP_CHECK => {
                    let body = TRAY_SETUP_SUMMARY
                        .get()
                        .map(|s| s.as_str())
                        .unwrap_or("Diagnostics unavailable.");
                    let wide = to_wide_null(body);
                    MessageBoxW(
                        hwnd,
                        PCWSTR(wide.as_ptr()),
                        w!("PocketDesk Setup Check"),
                        MB_OK | MB_ICONINFORMATION,
                    );
                }
                IDM_EXIT => {
                    PostQuitMessage(0);
                }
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
