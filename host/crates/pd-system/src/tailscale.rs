use std::collections::HashMap;
use std::process::Command;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct TailscaleStatus {
    pub available: bool,
    pub self_ip: Option<String>,
    pub self_dns_name: Option<String>,
    pub peers: Vec<TailscalePeerInfo>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TailscalePeerInfo {
    pub host_name: String,
    pub dns_name: String,
    pub tailscale_ips: Vec<String>,
    pub online: bool,
}

#[derive(Debug, Deserialize)]
struct CliStatusJson {
    #[serde(rename = "Self")]
    self_node: Option<CliNode>,
    #[serde(rename = "Peer")]
    peer: Option<HashMap<String, CliNode>>,
}

#[derive(Debug, Deserialize)]
struct CliNode {
    #[serde(rename = "HostName")]
    host_name: Option<String>,
    #[serde(rename = "DNSName")]
    dns_name: Option<String>,
    #[serde(rename = "TailscaleIPs")]
    tailscale_ips: Option<Vec<String>>,
    #[serde(rename = "Online")]
    online: Option<bool>,
}

pub fn parse_tailscale_status_json(raw: &str) -> TailscaleStatus {
    let Ok(parsed) = serde_json::from_str::<CliStatusJson>(raw) else {
        return TailscaleStatus::default();
    };
    let (self_ip, self_dns_name) = if let Some(s) = parsed.self_node {
        let ip = s
            .tailscale_ips
            .as_ref()
            .and_then(|ips| ips.iter().find(|ip| ip.contains('.')).cloned())
            .or_else(|| s.tailscale_ips.as_ref().and_then(|ips| ips.first().cloned()));
        let dns = s.dns_name.map(|d| d.trim_end_matches('.').to_string());
        (ip, dns)
    } else {
        (None, None)
    };

    let peers = parsed
        .peer
        .unwrap_or_default()
        .into_values()
        .map(|p| TailscalePeerInfo {
            host_name: p.host_name.unwrap_or_default(),
            dns_name: p
                .dns_name
                .unwrap_or_default()
                .trim_end_matches('.')
                .to_string(),
            tailscale_ips: p.tailscale_ips.unwrap_or_default(),
            online: p.online.unwrap_or(false),
        })
        .collect();

    TailscaleStatus {
        available: self_ip.is_some(),
        self_ip,
        self_dns_name,
        peers,
    }
}

fn tailscale_cli_candidates() -> Vec<&'static str> {
    #[cfg(target_os = "macos")]
    {
        vec![
            "tailscale",
            "/usr/local/bin/tailscale",
            "/opt/homebrew/bin/tailscale",
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        ]
    }
    #[cfg(target_os = "windows")]
    {
        vec![
            "tailscale",
            r"C:\Program Files\Tailscale\tailscale.exe",
            r"C:\Program Files (x86)\Tailscale\tailscale.exe",
        ]
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        vec!["tailscale", "/usr/bin/tailscale", "/usr/local/bin/tailscale"]
    }
}

pub fn probe_tailscale_status() -> TailscaleStatus {
    for bin in tailscale_cli_candidates() {
        let output = Command::new(bin).args(["status", "--json"]).output();
        if let Ok(out) = output {
            if out.status.success() {
                let txt = String::from_utf8_lossy(&out.stdout);
                let parsed = parse_tailscale_status_json(&txt);
                if parsed.available || !parsed.peers.is_empty() {
                    return parsed;
                }
            }
        }
    }
    TailscaleStatus::default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_tailscale_status_json() {
        let sample = r#"{
            "Self": {
                "HostName": "my-pc",
                "DNSName": "my-pc.tailnet.ts.net.",
                "TailscaleIPs": ["100.80.10.5", "fd7a:115c::1"]
            },
            "Peer": {
                "k1": {
                    "HostName": "pi-proxy",
                    "DNSName": "pi-proxy.tailnet.ts.net.",
                    "TailscaleIPs": ["100.80.10.9"],
                    "Online": true
                }
            }
        }"#;
        let status = parse_tailscale_status_json(sample);
        assert!(status.available);
        assert_eq!(status.self_ip.as_deref(), Some("100.80.10.5"));
        assert_eq!(
            status.self_dns_name.as_deref(),
            Some("my-pc.tailnet.ts.net")
        );
        assert_eq!(status.peers.len(), 1);
        assert!(status.peers[0].online);
    }
}
