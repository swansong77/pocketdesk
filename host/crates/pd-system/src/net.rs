#[cfg(any(target_os = "windows", target_os = "macos"))]
use std::process::Command;

use pd_protocol::pairing::parse_mac_bytes;

/// Detects local physical MAC addresses in canonical `AA:BB:CC:DD:EE:FF` format.
pub fn detect_mac_addresses() -> Vec<String> {
    #[cfg(target_os = "windows")]
    {
        if let Ok(out) = Command::new("getmac").args(["/fo", "csv", "/nh"]).output() {
            if out.status.success() {
                return parse_getmac_csv(&String::from_utf8_lossy(&out.stdout));
            }
        }
        return vec![];
    }

    #[cfg(target_os = "macos")]
    {
        let ifconfig_out = Command::new("/sbin/ifconfig")
            .output()
            .or_else(|_| Command::new("ifconfig").output())
            .ok()
            .filter(|o| o.status.success())
            .map(|o| String::from_utf8_lossy(&o.stdout).into_owned())
            .unwrap_or_default();

        let ns_out = Command::new("/usr/sbin/networksetup")
            .arg("-listallhardwareports")
            .output()
            .or_else(|_| Command::new("networksetup").arg("-listallhardwareports").output())
            .ok()
            .filter(|o| o.status.success())
            .map(|o| String::from_utf8_lossy(&o.stdout).into_owned())
            .unwrap_or_default();

        return parse_macos_macs(&ifconfig_out, &ns_out);
    }

    #[cfg(target_os = "linux")]
    {
        let mut macs = Vec::new();
        if let Ok(entries) = std::fs::read_dir("/sys/class/net") {
            for entry in entries.flatten() {
                let iface = entry.file_name().to_string_lossy().to_string();
                if iface == "lo" || iface.starts_with("tailscale") || iface.starts_with("docker") {
                    continue;
                }
                if let Ok(raw) = std::fs::read_to_string(entry.path().join("address")) {
                    if let Some(norm) = normalize_mac(raw.trim()) {
                        if !macs.contains(&norm) {
                            macs.push(norm);
                        }
                    }
                }
            }
        }
        return macs;
    }

    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    vec![]
}

pub fn normalize_mac(raw: &str) -> Option<String> {
    let bytes = parse_mac_bytes(raw).ok()?;
    if bytes == [0, 0, 0, 0, 0, 0] {
        return None;
    }
    Some(format!(
        "{:02X}:{:02X}:{:02X}:{:02X}:{:02X}:{:02X}",
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5]
    ))
}

pub fn parse_getmac_csv(csv: &str) -> Vec<String> {
    let mut macs = Vec::new();
    for line in csv.lines() {
        let first_col = line.split(',').next().unwrap_or("").trim().trim_matches('"');
        if let Some(norm) = normalize_mac(first_col) {
            if !macs.contains(&norm) {
                macs.push(norm);
            }
        }
    }
    macs
}

pub fn parse_ifconfig_macs(stdout: &str) -> Vec<String> {
    let mut active_macs = Vec::new();
    let mut fallback_macs = Vec::new();
    let mut current_iface = String::new();
    let mut current_mac: Option<String> = None;
    let mut current_active = false;

    let flush = |iface: &str,
                 mac: Option<String>,
                 active: bool,
                 active_out: &mut Vec<String>,
                 fallback_out: &mut Vec<String>| {
        if iface.starts_with("en") {
            if let Some(m) = mac {
                if m == "02:00:00:00:00:00" {
                    return;
                }
                let target = if active { active_out } else { fallback_out };
                if !target.contains(&m) {
                    target.push(m);
                }
            }
        }
    };

    for line in stdout.lines() {
        if !line.starts_with('\t') && !line.starts_with(' ') {
            flush(
                &current_iface,
                current_mac.take(),
                current_active,
                &mut active_macs,
                &mut fallback_macs,
            );
            current_iface = line.split(':').next().unwrap_or("").to_string();
            current_active = false;
        } else {
            let trimmed = line.trim();
            if let Some(rest) = trimmed.strip_prefix("ether ") {
                let candidate = rest.split_whitespace().next().unwrap_or("");
                current_mac = normalize_mac(candidate);
            } else if trimmed == "status: active" || trimmed.starts_with("inet ") {
                current_active = true;
            }
        }
    }
    flush(
        &current_iface,
        current_mac,
        current_active,
        &mut active_macs,
        &mut fallback_macs,
    );

    active_macs.extend(fallback_macs);
    active_macs
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct MacPortEntry {
    port_name: String,
    device: String,
    mac: String,
}

fn parse_active_ifconfig_en_ifaces(stdout: &str) -> Vec<String> {
    let mut active = Vec::new();
    let mut current_iface = String::new();
    let mut current_active = false;
    for line in stdout.lines() {
        if !line.starts_with('\t') && !line.starts_with(' ') {
            if current_active && current_iface.starts_with("en") && !active.contains(&current_iface) {
                active.push(current_iface.clone());
            }
            current_iface = line.split(':').next().unwrap_or("").to_string();
            current_active = false;
        } else {
            let trimmed = line.trim();
            if trimmed == "status: active" || trimmed.starts_with("inet ") {
                current_active = true;
            }
        }
    }
    if current_active && current_iface.starts_with("en") && !active.contains(&current_iface) {
        active.push(current_iface);
    }
    active
}

fn parse_networksetup_ports(stdout: &str) -> Vec<MacPortEntry> {
    let mut out = Vec::new();
    let mut port_name = String::new();
    let mut device = String::new();
    let mut mac: Option<String> = None;

    let flush = |port_name: &mut String,
                 device: &mut String,
                 mac: &mut Option<String>,
                 out: &mut Vec<MacPortEntry>| {
        if device.starts_with("en") {
            if let Some(m) = mac.take() {
                if m != "02:00:00:00:00:00" {
                    out.push(MacPortEntry {
                        port_name: port_name.clone(),
                        device: device.clone(),
                        mac: m,
                    });
                }
            }
        }
        port_name.clear();
        device.clear();
        *mac = None;
    };

    for line in stdout.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            flush(&mut port_name, &mut device, &mut mac, &mut out);
        } else if let Some(rest) = trimmed.strip_prefix("Hardware Port:") {
            flush(&mut port_name, &mut device, &mut mac, &mut out);
            port_name = rest.trim().to_string();
        } else if let Some(rest) = trimmed.strip_prefix("Device:") {
            device = rest.trim().to_string();
        } else if let Some(rest) = trimmed.strip_prefix("Ethernet Address:") {
            mac = normalize_mac(rest.trim());
        }
    }
    flush(&mut port_name, &mut device, &mut mac, &mut out);
    out
}

/// Combines macOS `ifconfig` (active status + fallback) with `networksetup -listallhardwareports`
/// because modern macOS redacts `ifconfig` MACs to `02:00:00:00:00:00` for unentitled processes.
pub fn parse_macos_macs(ifconfig_stdout: &str, networksetup_stdout: &str) -> Vec<String> {
    let active_ifaces = parse_active_ifconfig_en_ifaces(ifconfig_stdout);
    let ports = parse_networksetup_ports(networksetup_stdout);
    let mut ordered = Vec::new();

    // 1. Active hardware Ethernet / Wi-Fi interfaces from networksetup first.
    for p in &ports {
        if active_ifaces.contains(&p.device) && !ordered.contains(&p.mac) {
            ordered.push(p.mac.clone());
        }
    }
    // 2. Non-active non-Thunderbolt physical interfaces (e.g. disconnected built-in Ethernet).
    for p in &ports {
        let lower = p.port_name.to_lowercase();
        if !lower.contains("thunderbolt") && !ordered.contains(&p.mac) {
            ordered.push(p.mac.clone());
        }
    }
    // 3. Any non-redacted MACs reported directly by ifconfig.
    for mac in parse_ifconfig_macs(ifconfig_stdout) {
        if !ordered.contains(&mac) {
            ordered.push(mac);
        }
    }
    // 4. Remaining Thunderbolt interfaces as last fallback.
    for p in &ports {
        if !ordered.contains(&p.mac) {
            ordered.push(p.mac.clone());
        }
    }
    ordered
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_windows_getmac_and_macos_ifconfig() {
        let win_csv = "\"AA-BB-CC-DD-EE-FF\",\"\\Device\\Tcpip_{123}\"\n\"Media disconnected\",\"N/A\"\n\"00-00-00-00-00-00\",\"Loop\"";
        assert_eq!(parse_getmac_csv(win_csv), vec!["AA:BB:CC:DD:EE:FF"]);

        let mac_if = "lo0: flags=8049\n\tinet 127.0.0.1\nen0: flags=8863\n\tether 02:00:00:00:00:00\n\tstatus: inactive\nen1: flags=8863\n\tether 14:98:77:aa:bb:cc\n\tstatus: active\nutun0: flags=8051\n\tinet 100.64.0.1\n";
        assert_eq!(parse_ifconfig_macs(mac_if), vec!["14:98:77:AA:BB:CC"]);

        let redacted_if = "en0: flags=8863\n\tether 02:00:00:00:00:00\n\tstatus: inactive\nen9: flags=8863\n\tether 02:00:00:00:00:00\n\tinet 192.168.1.11\n\tstatus: active\n";
        let ns_out = "\nHardware Port: Ethernet\nDevice: en0\nEthernet Address: 1c:f6:4c:3d:cc:c4\n\nHardware Port: USB 2.5G LAN\nDevice: en9\nEthernet Address: 00:e0:4c:68:03:71\n\nHardware Port: Thunderbolt 1\nDevice: en2\nEthernet Address: 36:14:a0:e7:bf:c0\n";
        assert_eq!(
            parse_macos_macs(redacted_if, ns_out),
            vec![
                "00:E0:4C:68:03:71",
                "1C:F6:4C:3D:CC:C4",
                "36:14:A0:E7:BF:C0",
            ]
        );
    }
}
