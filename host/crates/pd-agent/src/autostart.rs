use std::path::{Path, PathBuf};

use anyhow::{Context, Result};

#[cfg(target_os = "macos")]
const MACOS_AGENT_LABEL: &str = "dev.pocketdesk.agent";
#[cfg(target_os = "linux")]
const LINUX_SERVICE_NAME: &str = "pocketdesk-host.service";
#[cfg(target_os = "windows")]
const WINDOWS_RUN_KEY: &str = r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run";
#[cfg(target_os = "windows")]
const WINDOWS_RUN_VALUE: &str = "PocketDeskHost";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AutostartOptions {
    pub port: u16,
    pub headless_proxy: bool,
    pub background: bool,
}

impl Default for AutostartOptions {
    fn default() -> Self {
        Self {
            port: 47989,
            headless_proxy: false,
            background: true,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AutostartStatus {
    pub enabled: bool,
    pub mechanism: String,
    pub location: String,
}

pub fn resolve_program_args_for_os(os: &str, opts: &AutostartOptions) -> Vec<String> {
    if opts.headless_proxy {
        return vec![
            "--headless-proxy".to_string(),
            "--port".to_string(),
            opts.port.to_string(),
        ];
    }

    match os {
        "macos" | "windows" => {
            let mut args = vec!["--tray".to_string()];
            if opts.background {
                args.push("--background".to_string());
            }
            args.push("--port".to_string());
            args.push(opts.port.to_string());
            args
        }
        _ => vec![
            "--serve".to_string(),
            "--port".to_string(),
            opts.port.to_string(),
        ],
    }
}

fn canonicalize_if_exists(path: PathBuf) -> PathBuf {
    std::fs::canonicalize(&path).unwrap_or(path)
}

#[cfg(target_os = "macos")]
fn resolve_absolute_bundle_exe(base_dir: &str) -> Option<PathBuf> {
    let base = PathBuf::from(base_dir.trim());
    if !base.is_absolute() {
        return None;
    }
    let candidate = base.join("PocketDesk Host.app/Contents/MacOS/pd-agent");
    if candidate.is_file() {
        Some(canonicalize_if_exists(candidate))
    } else {
        None
    }
}

pub fn resolve_preferred_executable() -> Result<PathBuf> {
    let exe = canonicalize_if_exists(
        std::env::current_exe().context("cannot determine current pd-agent executable")?,
    );

    #[cfg(target_os = "macos")]
    {
        if exe.to_string_lossy().contains(".app/Contents/MacOS/") {
            return Ok(exe);
        }
        if let Some(bundle_exe) = find_macos_app_bundle_exe() {
            return Ok(bundle_exe);
        }
    }

    Ok(exe)
}

#[cfg(target_os = "macos")]
fn find_macos_app_bundle_exe() -> Option<PathBuf> {
    if let Some(home) = home_dir() {
        let paths_file = std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join(".config"))
            .join("pocketdesk")
            .join("install-paths");
        if let Ok(raw) = std::fs::read_to_string(paths_file) {
            for line in raw.lines() {
                if let Some(val) = line.strip_prefix("saved_apps=") {
                    let cleaned = val.trim().trim_matches('\'').trim_matches('"');
                    if let Some(resolved) = resolve_absolute_bundle_exe(cleaned) {
                        return Some(resolved);
                    }
                }
            }
        }
        let home_candidate =
            home.join("Applications/PocketDesk Host.app/Contents/MacOS/pd-agent");
        if home_candidate.is_file() {
            return Some(canonicalize_if_exists(home_candidate));
        }
    }

    let system_candidate = PathBuf::from("/Applications/PocketDesk Host.app/Contents/MacOS/pd-agent");
    if system_candidate.is_file() {
        Some(canonicalize_if_exists(system_candidate))
    } else {
        None
    }
}

#[cfg(any(target_os = "macos", target_os = "linux"))]
fn home_dir() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
}

#[allow(dead_code)]
fn xml_escape(input: &str) -> String {
    input
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&apos;")
}

#[allow(dead_code)]
pub fn build_macos_launchd_plist(
    label: &str,
    program: &str,
    args: &[String],
    interactive_gui: bool,
    log_dir: &str,
) -> String {
    let mut program_args = String::new();
    program_args.push_str(&format!("    <string>{}</string>\n", xml_escape(program)));
    for arg in args {
        program_args.push_str(&format!("    <string>{}</string>\n", xml_escape(arg)));
    }

    let process_type = if interactive_gui {
        "  <key>ProcessType</key>\n  <string>Interactive</string>\n"
    } else {
        ""
    };

    let stdout_path = Path::new(log_dir).join("pocketdesk-host.stdout.log");
    let stderr_path = Path::new(log_dir).join("pocketdesk-host.stderr.log");

    format!(
        concat!(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
            "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n",
            "<plist version=\"1.0\">\n",
            "<dict>\n",
            "  <key>Label</key>\n",
            "  <string>{}</string>\n",
            "  <key>ProgramArguments</key>\n",
            "  <array>\n",
            "{}",
            "  </array>\n",
            "  <key>RunAtLoad</key>\n",
            "  <true/>\n",
            "  <key>KeepAlive</key>\n",
            "  <true/>\n",
            "{}",
            "  <key>StandardOutPath</key>\n",
            "  <string>{}</string>\n",
            "  <key>StandardErrorPath</key>\n",
            "  <string>{}</string>\n",
            "</dict>\n",
            "</plist>\n"
        ),
        xml_escape(label),
        program_args,
        process_type,
        xml_escape(&stdout_path.to_string_lossy()),
        xml_escape(&stderr_path.to_string_lossy()),
    )
}

#[allow(dead_code)]
pub fn build_linux_systemd_unit(
    program: &str,
    args: &[String],
    description: &str,
    system_wide: bool,
) -> String {
    let mut exec_parts = Vec::with_capacity(args.len() + 1);
    exec_parts.push(quote_systemd_arg(program));
    for arg in args {
        exec_parts.push(quote_systemd_arg(arg));
    }
    let exec_line = exec_parts.join(" ");
    let wanted_by = if system_wide {
        "multi-user.target"
    } else {
        "default.target"
    };

    format!(
        "[Unit]\n\
Description={description}\n\
After=network-online.target\n\
Wants=network-online.target\n\
\n\
[Service]\n\
ExecStart={exec_line}\n\
Restart=always\n\
RestartSec=3\n\
\n\
[Install]\n\
WantedBy={wanted_by}\n"
    )
}

#[allow(dead_code)]
pub fn build_linux_xdg_desktop(program: &str, args: &[String]) -> String {
    let mut exec_parts = Vec::with_capacity(args.len() + 1);
    exec_parts.push(quote_systemd_arg(program));
    for arg in args {
        exec_parts.push(quote_systemd_arg(arg));
    }
    let exec_line = exec_parts.join(" ");
    format!(
        "[Desktop Entry]\n\
Type=Application\n\
Name=PocketDesk Host\n\
Comment=Auto-start PocketDesk Host Agent\n\
Exec={exec_line}\n\
Terminal=false\n\
X-GNOME-Autostart-enabled=true\n"
    )
}

#[allow(dead_code)]
pub fn build_windows_run_command(program: &str, args: &[String]) -> String {
    let mut cmd = format!("\"{}\"", program.replace('"', ""));
    for arg in args {
        if arg.contains(' ') {
            cmd.push_str(&format!(" \"{}\"", arg.replace('"', "")));
        } else {
            cmd.push(' ');
            cmd.push_str(arg);
        }
    }
    cmd
}

#[allow(dead_code)]
fn quote_systemd_arg(arg: &str) -> String {
    if arg.chars().any(|c| c.is_whitespace() || c == '"' || c == '\\') {
        format!("\"{}\"", arg.replace('\\', "\\\\").replace('"', "\\\""))
    } else {
        arg.to_string()
    }
}

#[cfg(any(target_os = "macos", target_os = "linux"))]
fn port_is_free(port: u16) -> bool {
    std::net::TcpListener::bind(("0.0.0.0", port)).is_ok()
}

pub fn status() -> AutostartStatus {
    #[cfg(target_os = "macos")]
    {
        return macos_status();
    }
    #[cfg(target_os = "linux")]
    {
        return linux_status();
    }
    #[cfg(target_os = "windows")]
    {
        return windows_status();
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "windows")))]
    {
        AutostartStatus {
            enabled: false,
            mechanism: "unsupported".into(),
            location: String::new(),
        }
    }
}

pub fn enable(opts: &AutostartOptions, start_now: bool) -> Result<AutostartStatus> {
    #[cfg(target_os = "macos")]
    {
        return macos_enable(opts, start_now);
    }
    #[cfg(target_os = "linux")]
    {
        return linux_enable(opts, start_now);
    }
    #[cfg(target_os = "windows")]
    {
        return windows_enable(opts, start_now);
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "windows")))]
    {
        let _ = (opts, start_now);
        anyhow::bail!("auto-start is not implemented on this OS")
    }
}

pub fn disable(stop_now: bool) -> Result<()> {
    #[cfg(target_os = "macos")]
    {
        return macos_disable(stop_now);
    }
    #[cfg(target_os = "linux")]
    {
        return linux_disable(stop_now);
    }
    #[cfg(target_os = "windows")]
    {
        return windows_disable(stop_now);
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "windows")))]
    {
        let _ = stop_now;
        anyhow::bail!("auto-start is not implemented on this OS")
    }
}

pub fn toggle_from_tray(port: u16) -> Result<AutostartStatus> {
    let st = status();
    if st.enabled {
        disable(false)?;
        Ok(status())
    } else {
        enable(
            &AutostartOptions {
                port,
                headless_proxy: false,
                background: true,
            },
            false,
        )
    }
}

// ---------- macOS (LaunchAgent / LaunchDaemon) ----------

#[cfg(target_os = "macos")]
fn macos_user_plist_path() -> Result<PathBuf> {
    let home = home_dir().ok_or_else(|| anyhow::anyhow!("HOME is not set"))?;
    Ok(home
        .join("Library/LaunchAgents")
        .join(format!("{MACOS_AGENT_LABEL}.plist")))
}

#[cfg(target_os = "macos")]
fn macos_system_plist_path() -> PathBuf {
    PathBuf::from("/Library/LaunchDaemons").join(format!("{MACOS_AGENT_LABEL}.plist"))
}

#[cfg(target_os = "macos")]
fn current_uid_string() -> String {
    std::process::Command::new("id")
        .arg("-u")
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "501".to_string())
}

#[cfg(target_os = "macos")]
fn running_as_root() -> bool {
    current_uid_string() == "0"
}

#[cfg(target_os = "macos")]
fn macos_status() -> AutostartStatus {
    let sys_plist = macos_system_plist_path();
    if sys_plist.is_file() {
        return AutostartStatus {
            enabled: true,
            mechanism: "macOS LaunchDaemon (system boot)".into(),
            location: sys_plist.display().to_string(),
        };
    }

    if let Ok(user_plist) = macos_user_plist_path() {
        if user_plist.is_file() {
            return AutostartStatus {
                enabled: true,
                mechanism: "macOS LaunchAgent (login + KeepAlive)".into(),
                location: user_plist.display().to_string(),
            };
        }
        return AutostartStatus {
            enabled: false,
            mechanism: "macOS LaunchAgent".into(),
            location: user_plist.display().to_string(),
        };
    }

    AutostartStatus {
        enabled: false,
        mechanism: "macOS LaunchAgent".into(),
        location: String::new(),
    }
}

#[cfg(target_os = "macos")]
fn macos_enable(opts: &AutostartOptions, start_now: bool) -> Result<AutostartStatus> {
    let is_root = running_as_root();
    let exe = resolve_preferred_executable()?;
    let args = resolve_program_args_for_os("macos", opts);
    let log_dir = if is_root {
        PathBuf::from("/Library/Logs/PocketDesk")
    } else {
        home_dir()
            .ok_or_else(|| anyhow::anyhow!("HOME is not set"))?
            .join("Library/Logs/PocketDesk")
    };
    std::fs::create_dir_all(&log_dir)?;

    let plist_path = if is_root {
        macos_system_plist_path()
    } else {
        macos_user_plist_path()?
    };
    if let Some(parent) = plist_path.parent() {
        std::fs::create_dir_all(parent)?;
    }

    let plist_content = build_macos_launchd_plist(
        MACOS_AGENT_LABEL,
        &exe.to_string_lossy(),
        &args,
        !opts.headless_proxy && !is_root,
        &log_dir.to_string_lossy(),
    );
    std::fs::write(&plist_path, plist_content)?;

    let domain = if is_root {
        "system".to_string()
    } else {
        format!("gui/{}", current_uid_string())
    };
    let _ = std::process::Command::new("launchctl")
        .args(["enable", &format!("{domain}/{MACOS_AGENT_LABEL}")])
        .output();

    if start_now && port_is_free(opts.port) {
        let _ = std::process::Command::new("launchctl")
            .args(["bootout", &domain, &plist_path.to_string_lossy()])
            .output();
        let boot = std::process::Command::new("launchctl")
            .args(["bootstrap", &domain, &plist_path.to_string_lossy()])
            .output();
        let ok = boot.as_ref().map(|o| o.status.success()).unwrap_or(false);
        if !ok {
            let _ = std::process::Command::new("launchctl")
                .args(["load", "-w", &plist_path.to_string_lossy()])
                .output();
        }
    }

    Ok(macos_status())
}

#[cfg(target_os = "macos")]
fn macos_disable(stop_now: bool) -> Result<()> {
    let uid = current_uid_string();
    if let Ok(user_plist) = macos_user_plist_path() {
        if stop_now {
            let _ = std::process::Command::new("launchctl")
                .args(["bootout", &format!("gui/{uid}"), &user_plist.to_string_lossy()])
                .output();
            let _ = std::process::Command::new("launchctl")
                .args(["unload", "-w", &user_plist.to_string_lossy()])
                .output();
        }
        if user_plist.exists() {
            std::fs::remove_file(&user_plist)?;
        }
    }

    let sys_plist = macos_system_plist_path();
    if running_as_root() && sys_plist.exists() {
        if stop_now {
            let _ = std::process::Command::new("launchctl")
                .args(["bootout", "system", &sys_plist.to_string_lossy()])
                .output();
        }
        std::fs::remove_file(&sys_plist)?;
    }

    Ok(())
}

// ---------- Linux (systemd + enable-linger, with XDG autostart fallback) ----------

#[cfg(target_os = "linux")]
fn linux_user_unit_path() -> Result<PathBuf> {
    let home = home_dir().ok_or_else(|| anyhow::anyhow!("HOME is not set"))?;
    let config_dir = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".config"));
    Ok(config_dir.join("systemd/user").join(LINUX_SERVICE_NAME))
}

#[cfg(target_os = "linux")]
fn linux_system_unit_path() -> PathBuf {
    PathBuf::from("/etc/systemd/system").join(LINUX_SERVICE_NAME)
}

#[cfg(target_os = "linux")]
fn linux_xdg_desktop_path() -> Result<PathBuf> {
    let home = home_dir().ok_or_else(|| anyhow::anyhow!("HOME is not set"))?;
    let config_dir = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".config"));
    Ok(config_dir.join("autostart/pocketdesk-host.desktop"))
}

#[cfg(target_os = "linux")]
fn running_as_root() -> bool {
    std::process::Command::new("id")
        .arg("-u")
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| s.trim() == "0")
        .unwrap_or(false)
}

#[cfg(target_os = "linux")]
fn has_systemctl() -> bool {
    std::process::Command::new("systemctl")
        .arg("--version")
        .output()
        .map(|o| o.status.success())
        .unwrap_or(false)
}

#[cfg(target_os = "linux")]
fn linux_status() -> AutostartStatus {
    let sys_unit = linux_system_unit_path();
    if sys_unit.is_file() {
        return AutostartStatus {
            enabled: true,
            mechanism: "systemd system service (boot)".into(),
            location: sys_unit.display().to_string(),
        };
    }

    if let Ok(user_unit) = linux_user_unit_path() {
        if user_unit.is_file() {
            let is_enabled = std::process::Command::new("systemctl")
                .args(["--user", "is-enabled", LINUX_SERVICE_NAME])
                .output()
                .map(|o| o.status.success())
                .unwrap_or(true);
            return AutostartStatus {
                enabled: is_enabled,
                mechanism: "systemd user service (linger on boot)".into(),
                location: user_unit.display().to_string(),
            };
        }
    }

    if let Ok(xdg) = linux_xdg_desktop_path() {
        if xdg.is_file() {
            return AutostartStatus {
                enabled: true,
                mechanism: "XDG autostart desktop entry".into(),
                location: xdg.display().to_string(),
            };
        }
    }

    let default_loc = linux_user_unit_path()
        .map(|p| p.display().to_string())
        .unwrap_or_default();
    AutostartStatus {
        enabled: false,
        mechanism: "systemd user service".into(),
        location: default_loc,
    }
}

#[cfg(target_os = "linux")]
fn linux_enable(opts: &AutostartOptions, start_now: bool) -> Result<AutostartStatus> {
    let exe = resolve_preferred_executable()?;
    let args = resolve_program_args_for_os("linux", opts);
    let desc = if opts.headless_proxy {
        "PocketDesk Headless Tailscale WoL Proxy"
    } else {
        "PocketDesk Host Agent"
    };

    if has_systemctl() {
        if running_as_root() {
            let unit_path = linux_system_unit_path();
            if let Some(parent) = unit_path.parent() {
                std::fs::create_dir_all(parent)?;
            }
            let content = build_linux_systemd_unit(&exe.to_string_lossy(), &args, desc, true);
            std::fs::write(&unit_path, content)?;
            let _ = std::process::Command::new("systemctl")
                .arg("daemon-reload")
                .output();
            let enable_arg = if start_now && port_is_free(opts.port) {
                vec!["enable", "--now", LINUX_SERVICE_NAME]
            } else {
                vec!["enable", LINUX_SERVICE_NAME]
            };
            let out = std::process::Command::new("systemctl")
                .args(enable_arg)
                .output()?;
            if out.status.success() {
                return Ok(linux_status());
            }
        } else {
            let unit_path = linux_user_unit_path()?;
            if let Some(parent) = unit_path.parent() {
                std::fs::create_dir_all(parent)?;
            }
            let content = build_linux_systemd_unit(&exe.to_string_lossy(), &args, desc, false);
            std::fs::write(&unit_path, content)?;

            let reload = std::process::Command::new("systemctl")
                .args(["--user", "daemon-reload"])
                .output();
            if reload.as_ref().map(|o| o.status.success()).unwrap_or(false) {
                let enable_args = if start_now && port_is_free(opts.port) {
                    vec!["--user", "enable", "--now", LINUX_SERVICE_NAME]
                } else {
                    vec!["--user", "enable", LINUX_SERVICE_NAME]
                };
                let en = std::process::Command::new("systemctl")
                    .args(enable_args)
                    .output();
                if en.as_ref().map(|o| o.status.success()).unwrap_or(false) {
                    // Enable user lingering so systemd --user runs at server boot without interactive login.
                    if let Ok(user) = std::env::var("USER") {
                        let _ = std::process::Command::new("loginctl")
                            .args(["enable-linger", &user])
                            .output();
                    }
                    return Ok(linux_status());
                }
            }
        }
    }

    // Fallback for desktop environments without an active systemd --user session
    let xdg_path = linux_xdg_desktop_path()?;
    if let Some(parent) = xdg_path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let content = build_linux_xdg_desktop(&exe.to_string_lossy(), &args);
    std::fs::write(&xdg_path, content)?;
    Ok(linux_status())
}

#[cfg(target_os = "linux")]
fn linux_disable(stop_now: bool) -> Result<()> {
    if has_systemctl() {
        if running_as_root() && linux_system_unit_path().exists() {
            let args = if stop_now {
                vec!["disable", "--now", LINUX_SERVICE_NAME]
            } else {
                vec!["disable", LINUX_SERVICE_NAME]
            };
            let _ = std::process::Command::new("systemctl").args(args).output();
            let _ = std::fs::remove_file(linux_system_unit_path());
            let _ = std::process::Command::new("systemctl")
                .arg("daemon-reload")
                .output();
        }
        if let Ok(user_unit) = linux_user_unit_path() {
            if user_unit.exists() {
                let args = if stop_now {
                    vec!["--user", "disable", "--now", LINUX_SERVICE_NAME]
                } else {
                    vec!["--user", "disable", LINUX_SERVICE_NAME]
                };
                let _ = std::process::Command::new("systemctl").args(args).output();
                let _ = std::fs::remove_file(&user_unit);
                let _ = std::process::Command::new("systemctl")
                    .args(["--user", "daemon-reload"])
                    .output();
            }
        }
    }

    if let Ok(xdg_path) = linux_xdg_desktop_path() {
        if xdg_path.exists() {
            let _ = std::fs::remove_file(xdg_path);
        }
    }
    Ok(())
}

// ---------- Windows (HKCU Run Registry + Windows Boot Service awareness) ----------

#[cfg(target_os = "windows")]
fn hidden_command(program: &str) -> std::process::Command {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    let mut cmd = std::process::Command::new(program);
    cmd.creation_flags(CREATE_NO_WINDOW);
    cmd
}

#[cfg(target_os = "windows")]
fn windows_run_entry_exists() -> bool {
    hidden_command("reg")
        .args(["query", WINDOWS_RUN_KEY, "/v", WINDOWS_RUN_VALUE])
        .output()
        .map(|o| o.status.success())
        .unwrap_or(false)
}

#[cfg(target_os = "windows")]
fn windows_service_autostart_exists() -> bool {
    hidden_command("sc")
        .args(["qc", "PocketDeskAgent"])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|out| out.contains("AUTO_START"))
        .unwrap_or(false)
}

#[cfg(target_os = "windows")]
fn windows_status() -> AutostartStatus {
    let run_ok = windows_run_entry_exists();
    let svc_ok = windows_service_autostart_exists();
    match (run_ok, svc_ok) {
        (true, true) => AutostartStatus {
            enabled: true,
            mechanism: "Windows Login Tray + Boot Service (PocketDeskAgent)".into(),
            location: format!(r"{WINDOWS_RUN_KEY}\{WINDOWS_RUN_VALUE} + Service PocketDeskAgent"),
        },
        (true, false) => AutostartStatus {
            enabled: true,
            mechanism: "Windows Registry Run (User Login)".into(),
            location: format!(r"{WINDOWS_RUN_KEY}\{WINDOWS_RUN_VALUE}"),
        },
        (false, true) => AutostartStatus {
            enabled: true,
            mechanism: "Windows Service (Pre-login Boot AUTO_START)".into(),
            location: "Service: PocketDeskAgent".into(),
        },
        (false, false) => AutostartStatus {
            enabled: false,
            mechanism: "Windows Registry Run / Service".into(),
            location: format!(r"{WINDOWS_RUN_KEY}\{WINDOWS_RUN_VALUE}"),
        },
    }
}

#[cfg(target_os = "windows")]
fn windows_enable(opts: &AutostartOptions, _start_now: bool) -> Result<AutostartStatus> {
    let exe = resolve_preferred_executable()?;
    let args = resolve_program_args_for_os("windows", opts);
    let cmd_str = build_windows_run_command(&exe.to_string_lossy(), &args);
    let out = hidden_command("reg")
        .args([
            "add",
            WINDOWS_RUN_KEY,
            "/v",
            WINDOWS_RUN_VALUE,
            "/t",
            "REG_SZ",
            "/d",
            &cmd_str,
            "/f",
        ])
        .output()
        .context("failed to run reg.exe")?;
    if !out.status.success() {
        let stderr = String::from_utf8_lossy(&out.stderr);
        anyhow::bail!("reg add failed: {stderr}");
    }
    Ok(windows_status())
}

#[cfg(target_os = "windows")]
fn windows_disable(_stop_now: bool) -> Result<()> {
    if windows_run_entry_exists() {
        let out = hidden_command("reg")
            .args(["delete", WINDOWS_RUN_KEY, "/v", WINDOWS_RUN_VALUE, "/f"])
            .output()
            .context("failed to run reg.exe")?;
        if !out.status.success() {
            let stderr = String::from_utf8_lossy(&out.stderr);
            anyhow::bail!("reg delete failed: {stderr}");
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_platform_program_args_cleanly() {
        let opts = AutostartOptions {
            port: 47989,
            headless_proxy: false,
            background: true,
        };
        assert_eq!(
            resolve_program_args_for_os("macos", &opts),
            vec!["--tray", "--background", "--port", "47989"]
        );
        assert_eq!(
            resolve_program_args_for_os("windows", &opts),
            vec!["--tray", "--background", "--port", "47989"]
        );
        assert_eq!(
            resolve_program_args_for_os("linux", &opts),
            vec!["--serve", "--port", "47989"]
        );

        let proxy_opts = AutostartOptions {
            port: 48000,
            headless_proxy: true,
            background: true,
        };
        assert_eq!(
            resolve_program_args_for_os("macos", &proxy_opts),
            vec!["--headless-proxy", "--port", "48000"]
        );
    }

    #[test]
    fn generates_valid_macos_plist_and_systemd_unit_and_win_cmd() {
        let args = vec![
            "--tray".to_string(),
            "--background".to_string(),
            "--port".to_string(),
            "47989".to_string(),
        ];
        let plist = build_macos_launchd_plist(
            "dev.pocketdesk.agent",
            "/Applications/PocketDesk Host.app/Contents/MacOS/pd-agent",
            &args,
            true,
            "/Users/alice/Library/Logs/PocketDesk",
        );
        assert!(plist.contains("<string>dev.pocketdesk.agent</string>"));
        assert!(plist.contains("<key>RunAtLoad</key>\n  <true/>"));
        assert!(plist.contains("<key>KeepAlive</key>\n  <true/>"));
        assert!(plist.contains("<key>ProcessType</key>\n  <string>Interactive</string>"));
        assert!(plist.contains("<string>--background</string>"));

        let unit = build_linux_systemd_unit(
            "/usr/local/bin/pd-agent",
            &["--serve".into(), "--port".into(), "47989".into()],
            "PocketDesk Host Agent",
            false,
        );
        assert!(unit.contains("ExecStart=/usr/local/bin/pd-agent --serve --port 47989"));
        assert!(unit.contains("Restart=always"));
        assert!(unit.contains("WantedBy=default.target"));

        let xdg = build_linux_xdg_desktop(
            "/usr/local/bin/pd-agent",
            &["--serve".into(), "--port".into(), "47989".into()],
        );
        assert!(xdg.contains("Exec=/usr/local/bin/pd-agent --serve --port 47989"));

        let win_cmd = build_windows_run_command(
            r"C:\Program Files\PocketDesk\pd-agent.exe",
            &args,
        );
        assert_eq!(
            win_cmd,
            r#""C:\Program Files\PocketDesk\pd-agent.exe" --tray --background --port 47989"#
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn ignores_relative_saved_apps_paths_in_macos_bundle_lookup() {
        assert!(resolve_absolute_bundle_exe(".").is_none());
        assert!(resolve_absolute_bundle_exe("./apps").is_none());
        assert!(resolve_absolute_bundle_exe("").is_none());
    }
}
