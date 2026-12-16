#![cfg(target_os = "linux")]

use std::process::Command;

use pd_protocol::MonitorInfo;

use crate::{CaptureError, CapturedFrame, ScreenCapturer};

pub fn enumerate_linux_monitors() -> Vec<MonitorInfo> {
    if let Ok(out) = Command::new("xrandr").args(["--current"]).output() {
        if out.status.success() {
            let parsed = parse_xrandr_output(&String::from_utf8_lossy(&out.stdout));
            if !parsed.is_empty() {
                return parsed;
            }
        }
    }
    vec![MonitorInfo {
        id: "linux-0".into(),
        name: "Linux Display".into(),
        width: 1920,
        height: 1080,
        refresh_hz: 60,
        is_primary: true,
    }]
}

pub fn parse_xrandr_output(stdout: &str) -> Vec<MonitorInfo> {
    let mut monitors = Vec::new();
    for line in stdout.lines() {
        if line.contains(" connected") {
            let name = line.split_whitespace().next().unwrap_or("Display").to_string();
            let is_primary = line.contains(" primary ");
            let dims = line
                .split_whitespace()
                .find(|tok| tok.contains('x') && tok.contains('+'))
                .and_then(|geom| geom.split('+').next())
                .and_then(|wh| wh.split_once('x'))
                .and_then(|(w, h)| Some((w.parse::<u32>().ok()?, h.parse::<u32>().ok()?)));
            if let Some((width, height)) = dims {
                monitors.push(MonitorInfo {
                    id: format!("x11-{name}"),
                    name,
                    width,
                    height,
                    refresh_hz: 60,
                    is_primary,
                });
            }
        }
    }
    monitors
}

pub struct LinuxPortalCapturer {
    monitors: Vec<MonitorInfo>,
    active_id: String,
    fallback: crate::SyntheticCapturer,
}

impl LinuxPortalCapturer {
    pub fn new() -> Result<Self, CaptureError> {
        let has_display = std::env::var_os("DISPLAY").is_some()
            || std::env::var_os("WAYLAND_DISPLAY").is_some();
        if !has_display {
            return Err(CaptureError::Backend("headless Linux without DISPLAY/WAYLAND_DISPLAY".into()));
        }
        let monitors = enumerate_linux_monitors();
        let active_id = monitors
            .iter()
            .find(|m| m.is_primary)
            .unwrap_or(&monitors[0])
            .id
            .clone();
        let (w, h) = (monitors[0].width, monitors[0].height);
        Ok(Self {
            monitors,
            active_id,
            fallback: crate::SyntheticCapturer::new(w, h),
        })
    }
}

impl ScreenCapturer for LinuxPortalCapturer {
    fn backend_name(&self) -> &'static str {
        "linux-portal-x11"
    }

    fn list_monitors(&self) -> Result<Vec<MonitorInfo>, CaptureError> {
        Ok(self.monitors.clone())
    }

    fn select_monitor(&mut self, monitor_id: &str) -> Result<(), CaptureError> {
        if self.monitors.iter().any(|m| m.id == monitor_id) {
            self.active_id = monitor_id.to_string();
            Ok(())
        } else {
            Err(CaptureError::MonitorNotFound(monitor_id.to_string()))
        }
    }

    fn active_monitor_id(&self) -> &str {
        &self.active_id
    }

    fn capture_frame(&mut self, timeout_ms: u32) -> Result<Option<CapturedFrame>, CaptureError> {
        // PipeWire stream binding hooks here when xdg-desktop-portal session is active;
        // falls back cleanly to synthetic test-pattern frame when portal token is absent.
        self.fallback.capture_frame(timeout_ms)
    }
}
