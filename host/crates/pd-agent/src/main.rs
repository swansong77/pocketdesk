use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

mod autostart;
mod ui_assets;

#[cfg(target_os = "macos")]
mod tray_macos;
#[cfg(target_os = "windows")]
mod service_win;
#[cfg(target_os = "windows")]
mod tray_win;

use anyhow::Result;
use clap::Parser;
use pd_encode::probe_available_encoders;
use pd_protocol::auth::{unix_timestamp_now, PROTOCOL_VERSION};
use pd_protocol::{HostEndpoints, QrPairingPayload, ReplayGuard};
use pd_signaling::mdns::MdnsAdvertiser;
use pd_signaling::{run_signaling_server, SignalingState};
use pd_system::{
    check_host_permissions, current_os_name, detect_lan_ipv4_addrs, detect_mac_addresses,
    probe_tailscale_status, request_host_permissions, PeerStore,
};
use qrcode::render::unicode;
use qrcode::QrCode;
use tokio::sync::{Mutex, RwLock};
use uuid::Uuid;

#[derive(Debug, Parser)]
#[command(name = "pd-agent", version, about = "PocketDesk Host Agent & WoL Proxy")]
struct Cli {
    /// TCP port for TLS + Ed25519 signaling and control
    #[arg(long, default_value_t = 47989)]
    port: u16,

    /// Custom display name for this PC
    #[arg(long)]
    name: Option<String>,

    /// Optional hardware MAC address(es) to include in pairing QR
    #[arg(long)]
    mac: Vec<String>,

    /// Print a one-time pairing QR code to the terminal
    #[arg(long)]
    print_qr: bool,

    /// Start the signaling + WebRTC host server
    #[arg(long)]
    serve: bool,

    /// Run as a headless Wake-on-LAN proxy only (for Raspberry Pi / servers)
    #[arg(long)]
    headless_proxy: bool,

    /// Print guided OS permissions, encoders, and network diagnostics
    #[arg(long)]
    setup_check: bool,

    /// Trigger OS permission dialogs (macOS Screen Recording & Accessibility) and check status
    #[arg(long)]
    request_permissions: bool,

    /// List currently paired client devices
    #[arg(long)]
    list_peers: bool,

    /// Remove a paired device by UUID
    #[arg(long)]
    unpair: Option<Uuid>,

    /// Launch with native Menu Bar / System Tray UI and Pairing QR window
    #[arg(long)]
    tray: bool,

    /// Start tray mode in the background without popping up the Pairing QR window at launch
    #[arg(long)]
    background: bool,

    /// Enable automatic startup after server/PC reboot (LaunchAgent, systemd + linger, or Registry Run)
    #[arg(long)]
    enable_autostart: bool,

    /// Disable automatic startup after server/PC reboot
    #[arg(long)]
    disable_autostart: bool,

    /// Print whether host auto-start on restart is currently enabled
    #[arg(long)]
    autostart_status: bool,

    /// Export a 256x256 branded PocketDesk PNG icon to the given file path
    #[arg(long)]
    export_icon: Option<std::path::PathBuf>,

    /// Write current process OS permission checks as JSON to the given file path and exit
    #[arg(long)]
    probe_permissions_file: Option<std::path::PathBuf>,

    /// Run under Windows Service Control Manager (Session 0 lock-screen/UAC support)
    #[arg(long)]
    service: bool,

    /// Register PocketDesk as an automatic Windows Service (Administrator required)
    #[arg(long)]
    install_service: bool,

    /// Unregister the PocketDesk Windows Service
    #[arg(long)]
    uninstall_service: bool,
}

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "info,webrtc=warn".into()),
        )
        .init();

    let cli = Cli::parse();
    let store = PeerStore::open(PeerStore::default_data_dir())?;
    let default_name = cli.name.clone().unwrap_or_else(hostname_fallback);
    let identity = store.load_or_create_identity(&default_name)?;

    if cli.install_service {
        #[cfg(target_os = "windows")]
        return service_win::install_windows_service();
        #[cfg(not(target_os = "windows"))]
        anyhow::bail!("--install-service is only supported on Windows");
    }

    if cli.uninstall_service {
        #[cfg(target_os = "windows")]
        return service_win::uninstall_windows_service();
        #[cfg(not(target_os = "windows"))]
        anyhow::bail!("--uninstall-service is only supported on Windows");
    }

    if cli.service {
        #[cfg(target_os = "windows")]
        return service_win::run_windows_service_dispatcher();
        #[cfg(not(target_os = "windows"))]
        anyhow::bail!("--service is only supported on Windows");
    }

    if cli.list_peers {
        let peers = store.list_peers();
        println!("Paired devices ({}):", peers.len());
        for p in peers {
            println!("  - {} ({}) pub={}", p.name, p.device_id, p.ed25519_pub_b64);
        }
        return Ok(());
    }

    if let Some(id) = cli.unpair {
        let removed = store.remove_peer(&id)?;
        println!("Unpair {id}: {}", if removed { "removed" } else { "not found" });
        return Ok(());
    }

    if let Some(icon_path) = &cli.export_icon {
        let rgba = ui_assets::generate_branded_icon_rgba(256);
        let png = ui_assets::encode_rgba_to_png(256, 256, &rgba);
        if let Some(parent) = icon_path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)?;
            }
        }
        std::fs::write(icon_path, png)?;
        return Ok(());
    }

    if cli.enable_autostart {
        let st = autostart::enable(
            &autostart::AutostartOptions {
                port: cli.port,
                headless_proxy: cli.headless_proxy,
                background: true,
            },
            !cli.tray && !cli.serve,
        )?;
        println!(
            "Auto-start enabled: {} ({})",
            st.mechanism, st.location
        );
        #[cfg(target_os = "windows")]
        println!(
            "Tip: For pre-login boot / Lock Screen / UAC control on Windows servers, also run `pd-agent --install-service` as Administrator."
        );
        if !cli.setup_check && !cli.serve && !cli.print_qr && !cli.tray {
            return Ok(());
        }
    }

    if cli.disable_autostart {
        autostart::disable(true)?;
        println!("Auto-start disabled.");
        if !cli.setup_check && !cli.serve && !cli.print_qr && !cli.tray && !cli.headless_proxy {
            return Ok(());
        }
    }

    if cli.autostart_status {
        let st = autostart::status();
        println!(
            "Auto-start: {} ({}{})",
            if st.enabled { "ENABLED" } else { "DISABLED" },
            st.mechanism,
            if st.location.is_empty() {
                String::new()
            } else {
                format!(" @ {}", st.location)
            }
        );
        if !cli.setup_check && !cli.serve && !cli.print_qr && !cli.tray && !cli.headless_proxy {
            return Ok(());
        }
    }

    if cli.request_permissions {
        println!("Requesting OS permissions...");
        let perms = request_host_permissions();
        for perm in &perms {
            let badge = if perm.granted { "PASS" } else { "ACTION NEEDED" };
            println!("  [{badge}] {} — {}", perm.title, perm.details);
        }
        if cli.probe_permissions_file.is_none()
            && !cli.setup_check
            && !cli.serve
            && !cli.print_qr
            && !cli.headless_proxy
        {
            return Ok(());
        }
    }

    if let Some(perm_path) = &cli.probe_permissions_file {
        let perms = check_host_permissions();
        if let Some(parent) = perm_path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)?;
            }
        }
        std::fs::write(perm_path, serde_json::to_string_pretty(&perms)?)?;
        if !cli.setup_check && !cli.serve && !cli.print_qr && !cli.headless_proxy {
            return Ok(());
        }
    }

    if cli.setup_check {
        print_guided_setup(&identity.name, &identity.device_id);
        if !cli.serve && !cli.print_qr && !cli.headless_proxy {
            return Ok(());
        }
    }

    let state = SignalingState {
        identity: identity.clone(),
        store,
        pair_token: Arc::new(RwLock::new(None)),
        replay_guard: Arc::new(Mutex::new(ReplayGuard::default())),
        headless_proxy_only: cli.headless_proxy,
    };

    // When launched without CLI action flags (e.g., double-clicking PocketDesk Host.app),
    // open the Menu Bar / System Tray host UI on macOS & Windows automatically.
    let no_action_flags = !cli.serve
        && !cli.headless_proxy
        && !cli.print_qr
        && !cli.setup_check
        && !cli.request_permissions
        && cli.probe_permissions_file.is_none()
        && !cli.tray
        && !cli.enable_autostart
        && !cli.disable_autostart
        && !cli.autostart_status;
    let use_tray = cli.tray || (no_action_flags && cfg!(any(target_os = "macos", target_os = "windows")));

    if use_tray {
        let notify = Arc::new(tokio::sync::Notify::new());
        let notify_bg = Arc::clone(&notify);
        let serve_state = state.clone();
        let port = cli.port;
        let host_name = identity.name.clone();
        let host_id = identity.device_id;
        let pub_b64 = identity.public_key_b64();

        tokio::spawn(async move {
            let _mdns = MdnsAdvertiser::start(port, host_id, &host_name, &pub_b64, current_os_name());
            let addr: SocketAddr = format!("0.0.0.0:{port}").parse().expect("valid addr");
            tokio::select! {
                res = run_signaling_server(addr, serve_state) => {
                    if let Err(err) = res {
                        tracing::error!("signaling server failed: {err}");
                    }
                }
                _ = notify_bg.notified() => {}
            }
        });

        let lan_ips = detect_lan_ipv4_addrs();
        let lan_summary = lan_ips.join(", ");
        let ts = probe_tailscale_status();
        let tailscale_summary = match (&ts.self_ip, &ts.self_dns_name) {
            (Some(ip), Some(dns)) => format!("{ip} ({dns})"),
            (Some(ip), None) => ip.clone(),
            _ => "Not connected".into(),
        };
        let _preferred_address = format!(
            "{}:{}",
            ts.self_dns_name
                .clone()
                .or_else(|| ts.self_ip.clone())
                .or_else(|| lan_ips.first().cloned())
                .unwrap_or_else(|| "127.0.0.1".into()),
            cli.port
        );

        let qr_state = state.clone();
        let qr_identity = identity.clone();
        let qr_port = cli.port;
        let qr_macs = cli.mac.clone();
        let generate_qr: Box<dyn Fn() -> Result<(String, String)> + Send + Sync> =
            Box::new(move || {
                let token = qr_state.rotate_pair_token(300);
                let json = build_qr_json_parts(
                    qr_port,
                    &qr_macs,
                    &qr_identity,
                    &token.token_b64,
                    token.expires_at,
                )?;
                Ok((json, token.short_code))
            });

        #[cfg(target_os = "macos")]
        {
            return tray_macos::run_macos_tray(tray_macos::MacTrayCallbacks {
                host_name: identity.name.clone(),
                port: cli.port,
                lan_summary,
                tailscale_summary,
                preferred_address: _preferred_address,
                generate_qr,
                show_qr_on_start: !cli.background,
                shutdown_tx: notify,
            });
        }

        #[cfg(target_os = "windows")]
        {
            let setup_summary = format_guided_setup(&identity.name, &identity.device_id);
            return tray_win::run_windows_tray(tray_win::TrayCallbacks {
                host_name: identity.name.clone(),
                port: cli.port,
                lan_summary,
                tailscale_summary,
                generate_qr,
                setup_summary,
                show_qr_on_start: !cli.background,
                shutdown_tx: notify,
            });
        }

        #[cfg(not(any(target_os = "macos", target_os = "windows")))]
        {
            let _ = notify;
            let (json, short_code) = generate_qr()?;
            let rendered = ui_assets::render_qr_terminal(&json)?;
            println!("\n=== PocketDesk Pairing (expires in 5m) ===");
            println!("Quick Pair Code (no camera): {}", format_pair_code(&short_code));
            println!("{rendered}");
            println!("Pairing JSON:\n{json}\n");
            let addr: SocketAddr = format!("0.0.0.0:{}", cli.port).parse()?;
            return run_signaling_server(addr, state).await;
        }
    }

    if cli.print_qr {
        let token = state.rotate_pair_token(300);
        let json = build_qr_json(&cli, &identity, &token.token_b64, token.expires_at)?;
        let code = QrCode::new(json.as_bytes())?;
        let rendered = code
            .render::<unicode::Dense1x2>()
            .dark_color(unicode::Dense1x2::Light)
            .light_color(unicode::Dense1x2::Dark)
            .build();
        println!("\n=== PocketDesk Pairing (expires in 5m) ===");
        println!("Quick Pair Code (no camera): {}", format_pair_code(&token.short_code));
        println!("{rendered}");
        println!("Pairing JSON:\n{json}\n");
    } else if cli.serve || cli.headless_proxy {
        let token = state.rotate_pair_token(300);
        tracing::info!(
            "Quick Pair Code (no camera, expires in 5m): {}",
            format_pair_code(&token.short_code)
        );
    }

    if cli.serve || cli.headless_proxy {
        let _mdns = MdnsAdvertiser::start(
            cli.port,
            identity.device_id,
            &identity.name,
            &identity.public_key_b64(),
            current_os_name(),
        )?;
        let addr: SocketAddr = format!("0.0.0.0:{}", cli.port).parse()?;
        run_signaling_server(addr, state).await?;
    } else if !cli.print_qr {
        print_guided_setup(&identity.name, &identity.device_id);
        println!("\nRun with --serve --print-qr to start hosting and pair a device.");
    }

    Ok(())
}

fn print_guided_setup(name: &str, host_id: &Uuid) {
    println!("{}", format_guided_setup(name, host_id));
}

fn format_guided_setup(name: &str, host_id: &Uuid) -> String {
    let mut out = String::new();
    out.push_str("=== PocketDesk Host Diagnostics ===\n");
    out.push_str(&format!("Host Version: v{}\n", env!("CARGO_PKG_VERSION")));
    out.push_str(&format!("Host: {name} ({host_id}) on {}\n", current_os_name()));
    out.push_str(&format!("LAN IPs: {:?}\n", detect_lan_ipv4_addrs()));
    out.push_str(&format!("MAC Addresses: {:?}\n", detect_mac_addresses()));
    let ts = probe_tailscale_status();
    out.push_str(&format!(
        "Tailscale: available={} ip={:?} dns={:?}\n",
        ts.available, ts.self_ip, ts.self_dns_name
    ));
    out.push_str("Video Encoders:\n");
    for enc in probe_available_encoders() {
        out.push_str(&format!("  [OK] {enc}\n"));
    }
    let auto = autostart::status();
    if auto.enabled {
        out.push_str(&format!(
            "Auto-Start on Restart: [ENABLED] {} ({})\n",
            auto.mechanism, auto.location
        ));
    } else {
        out.push_str("Auto-Start on Restart: [DISABLED] Enable via `pd-agent --enable-autostart` or the Menu Bar / Tray menu\n");
    }
    out.push_str("Permissions & Setup Checks:\n");
    for perm in check_host_permissions() {
        let badge = if perm.granted { "PASS" } else { "ACTION NEEDED" };
        out.push_str(&format!("  [{badge}] {} — {}\n", perm.title, perm.details));
    }
    out
}

fn build_qr_json(
    cli: &Cli,
    identity: &pd_protocol::DeviceIdentity,
    token_b64: &str,
    expires_at: i64,
) -> Result<String> {
    build_qr_json_parts(cli.port, &cli.mac, identity, token_b64, expires_at)
}

fn build_qr_json_parts(
    port: u16,
    explicit_macs: &[String],
    identity: &pd_protocol::DeviceIdentity,
    token_b64: &str,
    expires_at: i64,
) -> Result<String> {
    let lan_ips = detect_lan_ipv4_addrs();
    let mut mac_addrs = explicit_macs.to_vec();
    for detected in detect_mac_addresses() {
        if !mac_addrs.contains(&detected) {
            mac_addrs.push(detected);
        }
    }
    let ts = probe_tailscale_status();
    let qr_payload = QrPairingPayload {
        v: PROTOCOL_VERSION,
        host_id: identity.device_id,
        name: identity.name.clone(),
        ed25519_pub: identity.public_key_b64(),
        endpoints: HostEndpoints {
            lan: lan_ips.iter().map(|ip| format!("{ip}:{port}")).collect(),
            tailscale_ip: ts.self_ip,
            magic_dns: ts.self_dns_name,
        },
        mac_addrs,
        pair_token: token_b64.to_string(),
        exp: expires_at.max(unix_timestamp_now() + 300),
    };
    Ok(qr_payload.to_qr_json()?)
}

#[allow(dead_code)]
pub async fn serve_from_service(stop_flag: &AtomicBool) -> Result<()> {
    let store = PeerStore::open(PeerStore::default_data_dir())?;
    let identity = store.load_or_create_identity(&hostname_fallback())?;
    let state = SignalingState {
        identity: identity.clone(),
        store,
        pair_token: Arc::new(RwLock::new(None)),
        replay_guard: Arc::new(Mutex::new(ReplayGuard::default())),
        headless_proxy_only: false,
    };
    let port = 47989;
    let _mdns = MdnsAdvertiser::start(
        port,
        identity.device_id,
        &identity.name,
        &identity.public_key_b64(),
        current_os_name(),
    )?;
    let addr: SocketAddr = format!("0.0.0.0:{port}").parse()?;
    let srv = tokio::spawn(async move { run_signaling_server(addr, state).await });
    while !stop_flag.load(Ordering::SeqCst) {
        tokio::time::sleep(std::time::Duration::from_millis(250)).await;
    }
    srv.abort();
    Ok(())
}

fn format_pair_code(digits: &str) -> String {
    if digits.len() == 6 {
        format!("{}-{}", &digits[..3], &digits[3..])
    } else {
        digits.to_string()
    }
}

fn hostname_fallback() -> String {
    std::env::var("COMPUTERNAME")
        .or_else(|_| std::env::var("HOSTNAME"))
        .unwrap_or_else(|_| format!("PocketDesk-{}", current_os_name()))
}
