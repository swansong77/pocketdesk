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
        if let Ok(out) = Command::new("ifconfig").output() {
            if out.status.success() {
                return parse_ifconfig_macs(&String::from_utf8_lossy(&out.stdout));
            }
        }
        return vec![];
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_windows_getmac_and_macos_ifconfig() {
        let win_csv = "\"AA-BB-CC-DD-EE-FF\",\"\\Device\\Tcpip_{123}\"\n\"Media disconnected\",\"N/A\"\n\"00-00-00-00-00-00\",\"Loop\"";
        assert_eq!(parse_getmac_csv(win_csv), vec!["AA:BB:CC:DD:EE:FF"]);

        let mac_if = "lo0: flags=8049\n\tinet 127.0.0.1\nen0: flags=8863\n\tether 02:00:00:00:00:00\n\tstatus: inactive\nen1: flags=8863\n\tether 14:98:77:aa:bb:cc\n\tstatus: active\nutun0: flags=8051\n\tinet 100.64.0.1\n";
        assert_eq!(parse_ifconfig_macs(mac_if), vec!["14:98:77:AA:BB:CC"]);
    }
}
