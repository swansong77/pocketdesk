pub mod app_commands;
pub mod apps;
pub mod audio;
pub mod clipboard;
pub mod files;
pub mod net;
pub mod power;
pub mod store;
pub mod tailscale;
pub mod wol;

use std::net::UdpSocket;

use serde::{Deserialize, Serialize};

pub use app_commands::commands_for_app;
pub use apps::{enumerate_installed_apps, get_focused_app, launch_or_focus_app, FocusedAppInfo};
pub use audio::describe_host_audio_backend;
pub use clipboard::{ClipboardProvider, MemoryClipboard, OsClipboard};
pub use files::FileTransferReceiver;
pub use net::detect_mac_addresses;
pub use power::execute_power_action;
pub use store::PeerStore;
pub use tailscale::{probe_tailscale_status, TailscalePeerInfo, TailscaleStatus};
pub use wol::{build_magic_packet, send_magic_packet};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PermissionCheck {
    pub id: String,
    pub title: String,
    pub granted: bool,
    pub details: String,
}

pub fn current_os_name() -> &'static str {
    std::env::consts::OS
}

pub fn detect_lan_ipv4_addrs() -> Vec<String> {
    let mut ips = Vec::new();
    if let Ok(sock) = UdpSocket::bind("0.0.0.0:0") {
        if sock.connect("192.168.1.1:80").is_ok() || sock.connect("10.0.0.1:80").is_ok() {
            if let Ok(addr) = sock.local_addr() {
                let ip = addr.ip().to_string();
                if !ip.starts_with("127.") && !ip.starts_with("100.") {
                    ips.push(ip);
                }
            }
        }
    }
    if ips.is_empty() {
        ips.push("127.0.0.1".to_string());
    }
    ips
}

pub fn check_host_permissions() -> Vec<PermissionCheck> {
    #[cfg(target_os = "windows")]
    {
        return vec![
            PermissionCheck {
                id: "dxgi_capture".into(),
                title: "Desktop Duplication (DXGI)".into(),
                granted: true,
                details: "Runs in interactive user session.".into(),
            },
            PermissionCheck {
                id: "firewall_tcp".into(),
                title: "Firewall Inbound Port 47989".into(),
                granted: true,
                details: "Ensure Private & Tailscale profiles permit TCP 47989 + UDP WebRTC."
                    .into(),
            },
        ];
    }
    #[cfg(target_os = "macos")]
    {
        #[link(name = "CoreGraphics", kind = "framework")]
        extern "C" {
            fn CGPreflightScreenCaptureAccess() -> bool;
        }
        #[link(name = "ApplicationServices", kind = "framework")]
        extern "C" {
            fn AXIsProcessTrusted() -> bool;
        }
        let screen_ok = unsafe { CGPreflightScreenCaptureAccess() };
        let ax_ok = unsafe { AXIsProcessTrusted() };
        vec![
            PermissionCheck {
                id: "screen_recording".into(),
                title: "Screen Recording".into(),
                granted: screen_ok,
                details: if screen_ok {
                    "Screen Recording granted (CoreGraphics / ScreenCaptureKit active).".into()
                } else {
                    "Enable in System Settings -> Privacy & Security -> Screen & System Audio Recording for your terminal app (e.g. Terminal / iTerm) or PocketDesk Host.app (run `pd-agent --request-permissions` to prompt).".into()
                },
            },
            PermissionCheck {
                id: "accessibility".into(),
                title: "Accessibility".into(),
                granted: ax_ok,
                details: if ax_ok {
                    "Accessibility granted (CGEvent mouse/keyboard injection active).".into()
                } else {
                    "Enable in System Settings -> Privacy & Security -> Accessibility for your terminal app (e.g. Terminal / iTerm) or PocketDesk Host.app (run `pd-agent --request-permissions` to prompt).".into()
                },
            },
        ]
    }
    #[cfg(target_os = "linux")]
    {
        let display_ok = std::env::var_os("DISPLAY").is_some()
            || std::env::var_os("WAYLAND_DISPLAY").is_some();
        let uinput_ok = std::fs::OpenOptions::new()
            .write(true)
            .open("/dev/uinput")
            .is_ok();
        vec![
            PermissionCheck {
                id: "portal_screencast".into(),
                title: "Display Server / XDG Desktop Portal".into(),
                granted: display_ok,
                details: if display_ok {
                    "DISPLAY / WAYLAND_DISPLAY detected.".into()
                } else {
                    "No active graphical display session found (use --headless-proxy for WoL proxy).".into()
                },
            },
            PermissionCheck {
                id: "uinput_access".into(),
                title: "Input Injection (/dev/uinput or xdotool)".into(),
                granted: uinput_ok,
                details: if uinput_ok {
                    "/dev/uinput writable.".into()
                } else {
                    "Add user to 'input' group + udev rule for /dev/uinput, or install xdotool.".into()
                },
            },
        ]
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    {
        vec![]
    }
}

/// Triggers native OS permission prompts where supported (macOS Screen Recording
/// & Accessibility) so the host app or parent Terminal registers in System Settings,
/// then returns the updated permission status checks.
pub fn request_host_permissions() -> Vec<PermissionCheck> {
    #[cfg(target_os = "macos")]
    {
        #[link(name = "CoreGraphics", kind = "framework")]
        extern "C" {
            fn CGPreflightScreenCaptureAccess() -> bool;
            fn CGRequestScreenCaptureAccess() -> bool;
        }
        #[link(name = "ApplicationServices", kind = "framework")]
        extern "C" {
            static kAXTrustedCheckOptionPrompt: *const std::ffi::c_void;
            fn AXIsProcessTrusted() -> bool;
            fn AXIsProcessTrustedWithOptions(options: *const std::ffi::c_void) -> bool;
        }
        #[link(name = "CoreFoundation", kind = "framework")]
        extern "C" {
            static kCFBooleanTrue: *const std::ffi::c_void;
            static kCFTypeDictionaryKeyCallBacks: u8;
            static kCFTypeDictionaryValueCallBacks: u8;
            fn CFDictionaryCreate(
                allocator: *const std::ffi::c_void,
                keys: *const *const std::ffi::c_void,
                values: *const *const std::ffi::c_void,
                num_values: isize,
                key_callbacks: *const u8,
                value_callbacks: *const u8,
            ) -> *const std::ffi::c_void;
            fn CFRelease(cf: *const std::ffi::c_void);
        }

        unsafe {
            if !CGPreflightScreenCaptureAccess() {
                CGRequestScreenCaptureAccess();
            }
            if !AXIsProcessTrusted() {
                let keys = [kAXTrustedCheckOptionPrompt];
                let vals = [kCFBooleanTrue];
                let opts = CFDictionaryCreate(
                    std::ptr::null(),
                    keys.as_ptr(),
                    vals.as_ptr(),
                    1,
                    &kCFTypeDictionaryKeyCallBacks,
                    &kCFTypeDictionaryValueCallBacks,
                );
                AXIsProcessTrustedWithOptions(opts);
                if !opts.is_null() {
                    CFRelease(opts);
                }
            }
        }
    }
    check_host_permissions()
}
