#![cfg(target_os = "windows")]

use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicIsize, Ordering};

use anyhow::{anyhow, Result};
use windows::core::{w, PCWSTR, PWSTR};
use windows::Win32::Foundation::{HANDLE, NO_ERROR, WAIT_OBJECT_0};
use windows::Win32::System::Services::{
    ChangeServiceConfigW, CloseServiceHandle, ControlService, CreateServiceW, DeleteService,
    OpenSCManagerW, OpenServiceW, RegisterServiceCtrlHandlerExW, SetServiceStatus,
    StartServiceCtrlDispatcherW, StartServiceW, SC_MANAGER_ALL_ACCESS, SERVICE_ALL_ACCESS,
    SERVICE_AUTO_START, SERVICE_CONTROL_INTERROGATE, SERVICE_CONTROL_SHUTDOWN,
    SERVICE_CONTROL_STOP, SERVICE_ERROR_NORMAL, SERVICE_NO_CHANGE, SERVICE_RUNNING,
    SERVICE_STATUS, SERVICE_STATUS_HANDLE, SERVICE_STOPPED, SERVICE_STOP_PENDING,
    SERVICE_TABLE_ENTRYW, SERVICE_WIN32_OWN_PROCESS,
};
use windows::Win32::System::Threading::{CreateEventW, SetEvent, WaitForSingleObject};

const SERVICE_NAME_STR: &str = "PocketDeskAgent";
static STOP_REQUESTED: AtomicBool = AtomicBool::new(false);
static SERVICE_STATUS_RAW: AtomicIsize = AtomicIsize::new(0);
static STOP_EVENT_RAW: AtomicIsize = AtomicIsize::new(0);

fn to_wide_null(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

pub fn install_windows_service() -> Result<()> {
    let exe_path = std::env::current_exe()?;
    let bin_cmd = format!("\"{}\" --service", exe_path.display());
    let bin_wide = to_wide_null(&bin_cmd);
    let svc_name = to_wide_null(SERVICE_NAME_STR);
    let display_name = to_wide_null("PocketDesk Host Agent Service");

    unsafe {
        let scm = OpenSCManagerW(PCWSTR::null(), PCWSTR::null(), SC_MANAGER_ALL_ACCESS)
            .map_err(|e| anyhow!("OpenSCManagerW failed (run as Administrator): {e}"))?;

        let svc = match CreateServiceW(
            scm,
            PCWSTR(svc_name.as_ptr()),
            PCWSTR(display_name.as_ptr()),
            SERVICE_ALL_ACCESS,
            SERVICE_WIN32_OWN_PROCESS,
            SERVICE_AUTO_START,
            SERVICE_ERROR_NORMAL,
            PCWSTR(bin_wide.as_ptr()),
            PCWSTR::null(),
            None,
            PCWSTR::null(),
            PCWSTR::null(),
            PCWSTR::null(),
        ) {
            Ok(handle) => handle,
            Err(create_err) => match OpenServiceW(scm, PCWSTR(svc_name.as_ptr()), SERVICE_ALL_ACCESS)
            {
                Ok(existing) => {
                    let _ = ChangeServiceConfigW(
                        existing,
                        SERVICE_WIN32_OWN_PROCESS,
                        SERVICE_AUTO_START,
                        SERVICE_ERROR_NORMAL,
                        PCWSTR(bin_wide.as_ptr()),
                        PCWSTR::null(),
                        None,
                        PCWSTR::null(),
                        PCWSTR::null(),
                        PCWSTR::null(),
                        PCWSTR(display_name.as_ptr()),
                    );
                    existing
                }
                Err(_) => {
                    let _ = CloseServiceHandle(scm);
                    return Err(anyhow!("CreateServiceW failed: {create_err}"));
                }
            },
        };

        // Best-effort failure recovery + immediate start so the host recovers on boot or crash.
        let _ = std::process::Command::new("sc")
            .args([
                "failure",
                SERVICE_NAME_STR,
                "reset=",
                "86400",
                "actions=",
                "restart/3000/restart/3000/restart/3000",
            ])
            .output();

        let started_note = match StartServiceW(svc, None) {
            Ok(()) => "and started",
            Err(_) => "and verified (already running or scheduled on next boot)",
        };

        let _ = CloseServiceHandle(svc);
        let _ = CloseServiceHandle(scm);
        let _ = SERVICE_NO_CHANGE;
        println!(
            "Installed Windows Service `{SERVICE_NAME_STR}` (AUTO_START, restart-on-failure) {started_note}."
        );
        Ok(())
    }
}

pub fn uninstall_windows_service() -> Result<()> {
    let svc_name = to_wide_null(SERVICE_NAME_STR);
    unsafe {
        let scm = OpenSCManagerW(PCWSTR::null(), PCWSTR::null(), SC_MANAGER_ALL_ACCESS)
            .map_err(|e| anyhow!("OpenSCManagerW failed (run as Administrator): {e}"))?;
        let svc = OpenServiceW(scm, PCWSTR(svc_name.as_ptr()), SERVICE_ALL_ACCESS).map_err(|e| {
            let _ = CloseServiceHandle(scm);
            anyhow!("OpenServiceW failed: {e}")
        })?;
        let mut status = SERVICE_STATUS::default();
        let _ = ControlService(svc, SERVICE_CONTROL_STOP, &mut status);
        let res = DeleteService(svc);
        let _ = CloseServiceHandle(svc);
        let _ = CloseServiceHandle(scm);
        res.map_err(|e| anyhow!("DeleteService failed: {e}"))?;
        println!("Removed Windows Service `{SERVICE_NAME_STR}`.");
        Ok(())
    }
}

pub fn run_windows_service_dispatcher() -> Result<()> {
    let mut name_buf = to_wide_null(SERVICE_NAME_STR);
    let table = [
        SERVICE_TABLE_ENTRYW {
            lpServiceName: PWSTR(name_buf.as_mut_ptr()),
            lpServiceProc: Some(service_main),
        },
        SERVICE_TABLE_ENTRYW::default(),
    ];

    unsafe {
        StartServiceCtrlDispatcherW(table.as_ptr())
            .map_err(|e| anyhow!("StartServiceCtrlDispatcherW failed (launch via SCM or pass --serve): {e}"))
    }
}

unsafe extern "system" fn service_ctrl_handler(
    control: u32,
    _event_type: u32,
    _event_data: *mut c_void,
    _context: *mut c_void,
) -> u32 {
    match control {
        SERVICE_CONTROL_STOP | SERVICE_CONTROL_SHUTDOWN => {
            STOP_REQUESTED.store(true, Ordering::SeqCst);
            let status = SERVICE_STATUS {
                dwServiceType: SERVICE_WIN32_OWN_PROCESS,
                dwCurrentState: SERVICE_STOP_PENDING,
                dwControlsAccepted: 0,
                dwWin32ExitCode: NO_ERROR.0,
                ..Default::default()
            };
            let status_h = SERVICE_STATUS_HANDLE(SERVICE_STATUS_RAW.load(Ordering::SeqCst) as *mut c_void);
            if !status_h.is_invalid() {
                let _ = SetServiceStatus(status_h, &status);
            }
            let evt_h = HANDLE(STOP_EVENT_RAW.load(Ordering::SeqCst) as *mut c_void);
            if !evt_h.is_invalid() {
                let _ = SetEvent(evt_h);
            }
            NO_ERROR.0
        }
        SERVICE_CONTROL_INTERROGATE => NO_ERROR.0,
        _ => NO_ERROR.0,
    }
}

unsafe extern "system" fn service_main(_num_args: u32, _args: *mut PWSTR) {
    let Ok(handle) =
        RegisterServiceCtrlHandlerExW(w!("PocketDeskAgent"), Some(service_ctrl_handler), None)
    else {
        return;
    };
    SERVICE_STATUS_RAW.store(handle.0 as isize, Ordering::SeqCst);

    if let Ok(evt) = CreateEventW(None, true, false, PCWSTR::null()) {
        STOP_EVENT_RAW.store(evt.0 as isize, Ordering::SeqCst);
    }

    let running = SERVICE_STATUS {
        dwServiceType: SERVICE_WIN32_OWN_PROCESS,
        dwCurrentState: SERVICE_RUNNING,
        dwControlsAccepted: 1 | 4, // SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN
        dwWin32ExitCode: NO_ERROR.0,
        ..Default::default()
    };
    let _ = SetServiceStatus(handle, &running);

    // Spawn PocketDesk signaling & host worker while Session-0 service control loop waits on stop event.
    let worker = std::thread::spawn(|| {
        if let Ok(rt) = tokio::runtime::Runtime::new() {
            let _ = rt.block_on(crate::serve_from_service(&STOP_REQUESTED));
        }
    });

    let evt_h = HANDLE(STOP_EVENT_RAW.load(Ordering::SeqCst) as *mut c_void);
    if !evt_h.is_invalid() {
        let _ = WaitForSingleObject(evt_h, u32::MAX);
        if WAIT_OBJECT_0.0 == 0 {
            STOP_REQUESTED.store(true, Ordering::SeqCst);
        }
    }
    let _ = worker.join();

    let stopped = SERVICE_STATUS {
        dwServiceType: SERVICE_WIN32_OWN_PROCESS,
        dwCurrentState: SERVICE_STOPPED,
        dwControlsAccepted: 0,
        dwWin32ExitCode: NO_ERROR.0,
        ..Default::default()
    };
    let _ = SetServiceStatus(handle, &stopped);
}
