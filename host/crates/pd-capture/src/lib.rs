use std::time::{Instant, SystemTime, UNIX_EPOCH};

use pd_protocol::MonitorInfo;
use thiserror::Error;

#[cfg(target_os = "windows")]
mod windows_dxgi;
#[cfg(target_os = "macos")]
pub mod macos_cg;
#[cfg(target_os = "macos")]
pub mod macos_virtual_display;
#[cfg(target_os = "linux")]
pub mod linux_portal;

#[derive(Debug, Error)]
pub enum CaptureError {
    #[error("no monitors available")]
    NoMonitors,
    #[error("monitor not found: {0}")]
    MonitorNotFound(String),
    #[error("capture backend failure: {0}")]
    Backend(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PixelFormat {
    Bgra8,
}

#[derive(Debug, Clone)]
pub struct CapturedFrame {
    pub width: u32,
    pub height: u32,
    pub stride: u32,
    pub format: PixelFormat,
    pub data: Vec<u8>,
    pub timestamp_us: u64,
}

pub trait ScreenCapturer: Send {
    fn backend_name(&self) -> &'static str;
    fn list_monitors(&self) -> Result<Vec<MonitorInfo>, CaptureError>;
    fn select_monitor(&mut self, monitor_id: &str) -> Result<(), CaptureError>;
    fn active_monitor_id(&self) -> &str;
    /// Returns `Ok(None)` on frame timeout (desktop unchanged).
    fn capture_frame(&mut self, timeout_ms: u32) -> Result<Option<CapturedFrame>, CaptureError>;
    /// Releases any temporary virtual display created for dark-screen capture.
    fn release_virtual_display(&mut self) {}
    /// Returns true if the target physical display is currently asleep/dark.
    fn is_active_display_asleep(&self) -> bool {
        false
    }
    /// Wakes the host's physical display and returns capture to the primary screen.
    fn wake_display(&mut self) -> Result<String, String> {
        Ok("Display wake requested".into())
    }
    /// Turns off only the physical display(s) without sleeping the host PC.
    fn sleep_display(&mut self) -> Result<String, String> {
        Err("Sleep display is not supported on this host OS".into())
    }
    /// Enables or disables preventing idle display sleep for the active session.
    fn set_keep_awake(&mut self, _enabled: bool) -> Result<String, String> {
        Err("Keep-awake toggle is not supported on this host OS".into())
    }
}

/// Deterministic animated BGRA generator for headless pipelines, CI, and non-Windows M1 host tests.
pub struct SyntheticCapturer {
    monitors: Vec<MonitorInfo>,
    active_id: String,
    frame_counter: u64,
    started: Instant,
}

impl SyntheticCapturer {
    pub fn new(width: u32, height: u32) -> Self {
        let monitors = vec![
            MonitorInfo {
                id: "display-0".into(),
                name: "Primary Synthetic Display".into(),
                width,
                height,
                refresh_hz: 60,
                is_primary: true,
            },
            MonitorInfo {
                id: "display-1".into(),
                name: "Secondary Synthetic Display".into(),
                width: 1920,
                height: 1080,
                refresh_hz: 60,
                is_primary: false,
            },
        ];
        Self {
            active_id: "display-0".into(),
            monitors,
            frame_counter: 0,
            started: Instant::now(),
        }
    }
}

impl ScreenCapturer for SyntheticCapturer {
    fn backend_name(&self) -> &'static str {
        "synthetic-bgra"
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

    fn capture_frame(&mut self, _timeout_ms: u32) -> Result<Option<CapturedFrame>, CaptureError> {
        let mon = self
            .monitors
            .iter()
            .find(|m| m.id == self.active_id)
            .ok_or(CaptureError::NoMonitors)?;
        let w = mon.width;
        let h = mon.height;
        let stride = w * 4;
        let mut data = vec![0u8; (stride * h) as usize];

        let t = (self.frame_counter % 240) as u32;
        let bar_x = (t * w) / 240;

        for y in 0..h {
            let row_offset = (y * stride) as usize;
            let g_base = ((y * 140) / h.max(1)) as u8;
            for x in 0..w {
                let idx = row_offset + (x * 4) as usize;
                let near_bar = x.abs_diff(bar_x) < 16;
                data[idx] = if near_bar { 255 } else { 36 }; // B
                data[idx + 1] = if near_bar { 210 } else { 24 + g_base / 4 }; // G
                data[idx + 2] = if near_bar { 80 } else { 24 }; // R
                data[idx + 3] = 255; // A
            }
        }

        self.frame_counter += 1;
        let timestamp_us = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_micros() as u64)
            .unwrap_or_else(|_| self.started.elapsed().as_micros() as u64);

        Ok(Some(CapturedFrame {
            width: w,
            height: h,
            stride,
            format: PixelFormat::Bgra8,
            data,
            timestamp_us,
        }))
    }

    fn wake_display(&mut self) -> Result<String, String> {
        #[cfg(target_os = "macos")]
        {
            let res = macos_virtual_display::wake_macos_display();
            let perm_note = if !macos_cg::has_screen_recording_permission() {
                " (grant Screen Recording permission to replace synthetic view)"
            } else {
                " (waiting for physical display to appear)"
            };
            return res.map(|msg| format!("{msg}{perm_note}"));
        }
        #[cfg(not(target_os = "macos"))]
        Ok("Display wake requested".into())
    }

    fn sleep_display(&mut self) -> Result<String, String> {
        #[cfg(target_os = "macos")]
        {
            return macos_virtual_display::sleep_macos_display();
        }
        #[cfg(not(target_os = "macos"))]
        Err("Sleep display is not supported on this host OS".into())
    }
}

pub fn try_create_real_capturer() -> Option<Box<dyn ScreenCapturer>> {
    #[cfg(target_os = "windows")]
    {
        if let Ok(cap) = windows_dxgi::WindowsDxgiCapturer::new() {
            return Some(Box::new(cap));
        }
    }
    #[cfg(target_os = "macos")]
    {
        if let Ok(cap) = macos_cg::MacOsCapturer::new() {
            return Some(Box::new(cap));
        }
    }
    #[cfg(target_os = "linux")]
    {
        if let Ok(cap) = linux_portal::LinuxPortalCapturer::new() {
            return Some(Box::new(cap));
        }
    }
    None
}

pub fn create_default_capturer() -> Box<dyn ScreenCapturer> {
    #[cfg(target_os = "windows")]
    {
        match windows_dxgi::WindowsDxgiCapturer::new() {
            Ok(cap) => return Box::new(cap),
            Err(err) => {
                tracing::warn!("DXGI capture unavailable ({err}), falling back to synthetic");
            }
        }
    }
    #[cfg(target_os = "macos")]
    {
        match macos_cg::MacOsCapturer::new() {
            Ok(cap) => return Box::new(cap),
            Err(err) => {
                tracing::warn!("macOS Screen Recording unavailable ({err}), falling back to synthetic");
            }
        }
    }
    #[cfg(target_os = "linux")]
    {
        match linux_portal::LinuxPortalCapturer::new() {
            Ok(cap) => return Box::new(cap),
            Err(err) => {
                tracing::warn!("Linux portal/X11 capture unavailable ({err}), falling back to synthetic");
            }
        }
    }
    Box::new(SyntheticCapturer::new(1280, 720))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn synthetic_capturer_enumerates_and_switches_monitors() {
        let mut cap = SyntheticCapturer::new(1280, 720);
        let mons = cap.list_monitors().unwrap();
        assert_eq!(mons.len(), 2);
        let f1 = cap.capture_frame(16).unwrap().unwrap();
        assert_eq!(f1.width, 1280);
        assert_eq!(f1.data.len(), (1280 * 720 * 4) as usize);

        cap.select_monitor("display-1").unwrap();
        let f2 = cap.capture_frame(16).unwrap().unwrap();
        assert_eq!(f2.width, 1920);
        assert_eq!(f2.height, 1080);
    }
}
