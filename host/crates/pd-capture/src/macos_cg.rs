#![cfg(target_os = "macos")]

use std::ffi::c_void;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use pd_protocol::MonitorInfo;
use tracing::info;

use crate::macos_virtual_display::{
    is_display_asleep, sleep_macos_display, wake_macos_display, KeepAwakeGuard, VirtualDisplayGuard,
};
use crate::{CaptureError, CapturedFrame, PixelFormat, ScreenCapturer};

#[repr(C)]
#[derive(Debug, Clone, Copy)]
struct CGPoint {
    x: f64,
    y: f64,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
struct CGSize {
    width: f64,
    height: f64,
}

#[repr(C)]
#[derive(Debug, Clone, Copy)]
struct CGRect {
    origin: CGPoint,
    size: CGSize,
}

#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    fn CGPreflightScreenCaptureAccess() -> bool;
    fn CGGetActiveDisplayList(
        max_displays: u32,
        active_displays: *mut u32,
        display_count: *mut u32,
    ) -> i32;
    fn CGDisplayBounds(display: u32) -> CGRect;
    fn CGDisplayIsMain(display: u32) -> u32;
    fn CGDisplayPixelsWide(display: u32) -> usize;
    fn CGDisplayPixelsHigh(display: u32) -> usize;
    fn CGDisplayCreateImage(display_id: u32) -> *const c_void;
    fn CGEventCreate(source: *const c_void) -> *const c_void;
    fn CGEventGetLocation(event: *const c_void) -> CGPoint;
    fn CGImageGetWidth(image: *const c_void) -> usize;
    fn CGImageGetHeight(image: *const c_void) -> usize;
    fn CGImageGetBytesPerRow(image: *const c_void) -> usize;
    fn CGImageGetDataProvider(image: *const c_void) -> *const c_void;
    fn CGDataProviderCopyData(provider: *const c_void) -> *const c_void;
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFDataGetLength(the_data: *const c_void) -> isize;
    fn CFDataGetBytePtr(the_data: *const c_void) -> *const u8;
    fn CFRelease(cf: *const c_void);
}

pub fn has_screen_recording_permission() -> bool {
    unsafe { CGPreflightScreenCaptureAccess() }
}

pub fn enumerate_macos_displays() -> Vec<(u32, MonitorInfo)> {
    let mut ids = [0u32; 16];
    let mut count = 0u32;
    let err = unsafe { CGGetActiveDisplayList(16, ids.as_mut_ptr(), &mut count) };
    if err != 0 || count == 0 {
        return vec![];
    }
    ids[..count as usize]
        .iter()
        .enumerate()
        .map(|(idx, &did)| {
            let w = unsafe { CGDisplayPixelsWide(did) } as u32;
            let h = unsafe { CGDisplayPixelsHigh(did) } as u32;
            let primary = unsafe { CGDisplayIsMain(did) } != 0;
            let info = MonitorInfo {
                id: format!("cg-{did}"),
                name: if primary {
                    format!("Built-in / Main Display ({idx})")
                } else {
                    format!("macOS Display {idx}")
                },
                width: w.max(640),
                height: h.max(480),
                refresh_hz: 60,
                is_primary: primary,
            };
            (did, info)
        })
        .collect()
}

pub struct MacOsCapturer {
    displays: Vec<(u32, MonitorInfo)>,
    active_id: String,
    active_did: u32,
    physical_did: u32,
    physical_dims: (u32, u32),
    null_frames: u32,
    virtual_display: Option<VirtualDisplayGuard>,
    keep_awake: Option<KeepAwakeGuard>,
    last_vd_attempt: Option<Instant>,
    last_physical_probe: Option<Instant>,
    wake_suppress_until: Option<Instant>,
}

impl MacOsCapturer {
    pub fn new() -> Result<Self, CaptureError> {
        if !has_screen_recording_permission() {
            return Err(CaptureError::Backend(
                "macOS Screen Recording permission not granted".into(),
            ));
        }
        let displays = enumerate_macos_displays();
        if displays.is_empty() {
            // External HDMI/DP display may be completely asleep or disconnected at session start.
            // Boot straight into a virtual display instead of falling back to SyntheticCapturer.
            if let Some(vd) = VirtualDisplayGuard::create(1920, 1080, 60.0) {
                let vdid = vd.display_id();
                let info = MonitorInfo {
                    id: format!("cg-{vdid}"),
                    name: "PocketDesk Virtual Display (Dark Screen)".into(),
                    width: vd.width(),
                    height: vd.height(),
                    refresh_hz: 60,
                    is_primary: false,
                };
                info!(
                    "No active physical displays at startup; capturing dark-screen virtual display cg-{vdid}"
                );
                return Ok(Self {
                    displays: vec![(vdid, info)],
                    active_id: format!("cg-{vdid}"),
                    active_did: vdid,
                    physical_did: 0,
                    physical_dims: (1920, 1080),
                    null_frames: 0,
                    virtual_display: Some(vd),
                    keep_awake: None,
                    last_vd_attempt: Some(Instant::now()),
                    last_physical_probe: Some(Instant::now()),
                    wake_suppress_until: None,
                });
            }
            return Err(CaptureError::NoMonitors);
        }
        let primary = displays
            .iter()
            .find(|(_, m)| m.is_primary)
            .unwrap_or(&displays[0]);
        Ok(Self {
            active_id: primary.1.id.clone(),
            active_did: primary.0,
            physical_did: primary.0,
            physical_dims: (primary.1.width, primary.1.height),
            displays,
            null_frames: 0,
            virtual_display: None,
            keep_awake: None,
            last_vd_attempt: None,
            last_physical_probe: None,
            wake_suppress_until: None,
        })
    }

    fn is_physical_asleep(&self) -> bool {
        self.physical_did == 0 || is_display_asleep(self.physical_did)
    }

    fn refresh_displays_after_wake(&mut self) {
        let mut fresh = enumerate_macos_displays();
        let vd_id = self.virtual_display.as_ref().map(|vd| vd.display_id());
        if let Some((real_did, real_info)) = fresh
            .iter()
            .find(|(did, _)| Some(*did) != vd_id && !is_display_asleep(*did))
            .or_else(|| fresh.iter().find(|(did, _)| Some(*did) != vd_id))
        {
            if self.physical_did == 0 || !fresh.iter().any(|(did, _)| *did == self.physical_did) {
                self.physical_did = *real_did;
                self.physical_dims = (real_info.width, real_info.height);
            }
        }

        if let Some(vd) = &self.virtual_display {
            let vdid = vd.display_id();
            if let Some((_, info)) = fresh.iter_mut().find(|(did, _)| *did == vdid) {
                info.name = "PocketDesk Virtual Display (Dark Screen)".into();
            } else {
                fresh.push((
                    vdid,
                    MonitorInfo {
                        id: format!("cg-{vdid}"),
                        name: "PocketDesk Virtual Display (Dark Screen)".into(),
                        width: vd.width(),
                        height: vd.height(),
                        refresh_hz: 60,
                        is_primary: false,
                    },
                ));
            }
        }
        if fresh.is_empty() {
            return;
        }
        if !fresh.iter().any(|(did, _)| *did == self.active_did) {
            let primary = fresh.iter().find(|(_, m)| m.is_primary).unwrap_or(&fresh[0]);
            self.active_did = primary.0;
            self.active_id = primary.1.id.clone();
        }
        self.displays = fresh;
    }

    fn ensure_virtual_display_if_asleep(&mut self) {
        if self.virtual_display.is_some() {
            if self.physical_did == 0 {
                // Re-probe periodically in case a physical display woke up / reconnected.
                if self
                    .last_physical_probe
                    .is_some_and(|t| t.elapsed() < Duration::from_secs(1))
                {
                    return;
                }
                self.last_physical_probe = Some(Instant::now());
                let vd_id = self.virtual_display.as_ref().map(|vd| vd.display_id());
                let fresh = enumerate_macos_displays();
                if let Some((real_did, real_info)) = fresh
                    .iter()
                    .find(|(did, _)| Some(*did) != vd_id && !is_display_asleep(*did))
                {
                    info!(
                        "Physical display {} appeared awake; tearing down dark-screen virtual display",
                        real_did
                    );
                    self.physical_did = *real_did;
                    self.physical_dims = (real_info.width, real_info.height);
                    self.virtual_display = None;
                    self.active_did = *real_did;
                    self.active_id = format!("cg-{real_did}");
                    self.null_frames = 0;
                    self.refresh_displays_after_wake();
                }
                return;
            }
            if !is_display_asleep(self.physical_did) {
                info!(
                    "Physical display {} woke up; tearing down dark-screen virtual display",
                    self.physical_did
                );
                self.virtual_display = None;
                self.active_did = self.physical_did;
                self.active_id = format!("cg-{}", self.physical_did);
                self.null_frames = 0;
                self.refresh_displays_after_wake();
            }
            return;
        }

        if !self.is_physical_asleep() {
            return;
        }

        if self
            .wake_suppress_until
            .is_some_and(|until| Instant::now() < until)
        {
            return;
        }

        if self
            .last_vd_attempt
            .is_some_and(|t| t.elapsed() < Duration::from_secs(2))
        {
            return;
        }
        self.last_vd_attempt = Some(Instant::now());

        let (w, h) = self.physical_dims;
        if let Some(vd) = VirtualDisplayGuard::create(w, h, 60.0) {
            let vdid = vd.display_id();
            info!(
                "Physical display {} is asleep; capturing dark-screen virtual display cg-{}",
                self.physical_did, vdid
            );
            self.active_did = vdid;
            self.active_id = format!("cg-{vdid}");
            self.virtual_display = Some(vd);
            self.null_frames = 0;
            self.refresh_displays_after_wake();
        }
    }
}

impl Drop for MacOsCapturer {
    fn drop(&mut self) {
        self.virtual_display = None;
        self.keep_awake = None;
    }
}

impl ScreenCapturer for MacOsCapturer {
    fn backend_name(&self) -> &'static str {
        "macos-coregraphics"
    }

    fn list_monitors(&self) -> Result<Vec<MonitorInfo>, CaptureError> {
        Ok(self.displays.iter().map(|(_, m)| m.clone()).collect())
    }

    fn select_monitor(&mut self, monitor_id: &str) -> Result<(), CaptureError> {
        let Some((did, info)) = self.displays.iter().find(|(_, m)| m.id == monitor_id) else {
            return Err(CaptureError::MonitorNotFound(monitor_id.to_string()));
        };
        let selected_did = *did;
        let selected_dims = (info.width, info.height);
        self.active_id = monitor_id.to_string();
        self.active_did = selected_did;
        if self
            .virtual_display
            .as_ref()
            .is_none_or(|vd| vd.display_id() != selected_did)
        {
            self.physical_did = selected_did;
            self.physical_dims = selected_dims;
        }
        Ok(())
    }

    fn active_monitor_id(&self) -> &str {
        &self.active_id
    }

    fn release_virtual_display(&mut self) {
        self.keep_awake = None;
        if self.virtual_display.take().is_some() && self.physical_did != 0 {
            self.active_did = self.physical_did;
            self.active_id = format!("cg-{}", self.physical_did);
        }
    }

    fn is_active_display_asleep(&self) -> bool {
        self.virtual_display.is_none() && self.is_physical_asleep()
    }

    fn wake_display(&mut self) -> Result<String, String> {
        let res = wake_macos_display();
        let vd_id = self.virtual_display.as_ref().map(|vd| vd.display_id());
        let awake_real = enumerate_macos_displays()
            .into_iter()
            .find(|(did, _)| Some(*did) != vd_id && !is_display_asleep(*did));

        if let Some((real_did, real_info)) = awake_real {
            self.physical_did = real_did;
            self.physical_dims = (real_info.width, real_info.height);
            self.virtual_display = None;
            self.active_did = real_did;
            self.active_id = format!("cg-{real_did}");
            self.wake_suppress_until = Some(Instant::now() + Duration::from_secs(15));
            self.null_frames = 0;
            self.refresh_displays_after_wake();
            return res;
        }

        // Physical display hasn't come up yet (e.g., HDMI handshake after deep sleep).
        // If we already know a physical display ID, drop VD and give it a wake window;
        // if no physical display exists yet, keep VD alive so the stream never goes blank.
        self.last_physical_probe = None;
        if self.physical_did != 0 {
            self.virtual_display = None;
            self.active_did = self.physical_did;
            self.active_id = format!("cg-{}", self.physical_did);
            self.wake_suppress_until = Some(Instant::now() + Duration::from_secs(10));
            self.null_frames = 0;
            self.refresh_displays_after_wake();
            res.map(|_| "Display wake requested — waiting for monitor signal".into())
        } else {
            self.refresh_displays_after_wake();
            res.map(|_| {
                "Display wake requested — staying on virtual display until monitor wakes".into()
            })
        }
    }

    fn sleep_display(&mut self) -> Result<String, String> {
        self.wake_suppress_until = None;
        self.keep_awake = None;
        sleep_macos_display()
    }

    fn set_keep_awake(&mut self, enabled: bool) -> Result<String, String> {
        if enabled {
            if self.keep_awake.is_none() {
                self.keep_awake = Some(KeepAwakeGuard::acquire()?);
            }
            Ok("Keep Display Awake enabled for this session".into())
        } else {
            self.keep_awake = None;
            Ok("Keep Display Awake disabled".into())
        }
    }

    fn capture_frame(&mut self, _timeout_ms: u32) -> Result<Option<CapturedFrame>, CaptureError> {
        self.ensure_virtual_display_if_asleep();
        unsafe {
            let img = CGDisplayCreateImage(self.active_did);
            if img.is_null() {
                self.null_frames = self.null_frames.saturating_add(1);
                if self.null_frames >= 15 {
                    self.null_frames = 0;
                    self.refresh_displays_after_wake();
                }
                return Ok(None);
            }
            self.null_frames = 0;
            let width = CGImageGetWidth(img);
            let height = CGImageGetHeight(img);
            if width == 0 || height == 0 {
                CFRelease(img);
                return Ok(None);
            }
            let src_bpr = CGImageGetBytesPerRow(img);
            let provider = CGImageGetDataProvider(img);
            if provider.is_null() {
                CFRelease(img);
                return Ok(None);
            }
            let cf_data = CGDataProviderCopyData(provider);
            if cf_data.is_null() {
                CFRelease(img);
                return Ok(None);
            }
            let len = CFDataGetLength(cf_data) as usize;
            let ptr = CFDataGetBytePtr(cf_data);

            // Downscale Retina (>2200px wide) captures 2x so frame size matches logical
            // display dimensions and avoids saturating mobile Wi-Fi / H.264 decoders.
            let step = if width > 2200 { 2 } else { 1 };
            let out_w = ((width / step) & !1).max(16);
            let out_h = ((height / step) & !1).max(16);
            let dst_stride = out_w * 4;
            let mut out = vec![0u8; dst_stride * out_h];

            if !ptr.is_null() && len >= src_bpr * height {
                let src_slice = std::slice::from_raw_parts(ptr, len);
                if step == 1 {
                    for y in 0..out_h {
                        let s_off = y * src_bpr;
                        let d_off = y * dst_stride;
                        out[d_off..d_off + dst_stride]
                            .copy_from_slice(&src_slice[s_off..s_off + dst_stride]);
                    }
                } else {
                    for y in 0..out_h {
                        let sy = (y * step).min(height - 1);
                        let row_base = sy * src_bpr;
                        let d_row = y * dst_stride;
                        for x in 0..out_w {
                            let sx = (x * step).min(width - 1) * 4;
                            let dx = d_row + x * 4;
                            out[dx..dx + 4].copy_from_slice(&src_slice[row_base + sx..row_base + sx + 4]);
                        }
                    }
                }
            }

            CFRelease(cf_data);
            CFRelease(img);

            overlay_cursor_if_inside(self.active_did, &mut out, out_w, out_h);

            let timestamp_us = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_micros() as u64)
                .unwrap_or(0);

            Ok(Some(CapturedFrame {
                width: out_w as u32,
                height: out_h as u32,
                stride: dst_stride as u32,
                format: PixelFormat::Bgra8,
                data: out,
                timestamp_us,
            }))
        }
    }
}

/// Composites a crisp cursor arrow into the captured BGRA buffer because
/// `CGDisplayCreateImage` omits the hardware mouse pointer on macOS.
fn overlay_cursor_if_inside(display_id: u32, buf: &mut [u8], width: usize, height: usize) {
    unsafe {
        let evt = CGEventCreate(std::ptr::null());
        if evt.is_null() {
            return;
        }
        let pt = CGEventGetLocation(evt);
        CFRelease(evt);

        let bounds = CGDisplayBounds(display_id);
        if bounds.size.width <= 0.0 || bounds.size.height <= 0.0 {
            return;
        }
        let rel_x = (pt.x - bounds.origin.x) / bounds.size.width;
        let rel_y = (pt.y - bounds.origin.y) / bounds.size.height;
        if !(0.0..=1.0).contains(&rel_x) || !(0.0..=1.0).contains(&rel_y) {
            return;
        }

        let cx = (rel_x * width as f64).round() as isize;
        let cy = (rel_y * height as f64).round() as isize;

        // 12x18 crisp pointer: 0 = transparent, 1 = black border, 2 = white fill.
        #[rustfmt::skip]
        const CURSOR: [[u8; 12]; 18] = [
            [1,0,0,0,0,0,0,0,0,0,0,0],
            [1,1,0,0,0,0,0,0,0,0,0,0],
            [1,2,1,0,0,0,0,0,0,0,0,0],
            [1,2,2,1,0,0,0,0,0,0,0,0],
            [1,2,2,2,1,0,0,0,0,0,0,0],
            [1,2,2,2,2,1,0,0,0,0,0,0],
            [1,2,2,2,2,2,1,0,0,0,0,0],
            [1,2,2,2,2,2,2,1,0,0,0,0],
            [1,2,2,2,2,2,2,2,1,0,0,0],
            [1,2,2,2,2,2,2,2,2,1,0,0],
            [1,2,2,2,2,2,2,2,2,2,1,0],
            [1,2,2,2,2,2,2,1,1,1,1,1],
            [1,2,2,2,1,2,2,1,0,0,0,0],
            [1,2,2,1,0,1,2,2,1,0,0,0],
            [1,2,1,0,0,1,2,2,1,0,0,0],
            [1,1,0,0,0,0,1,2,2,1,0,0],
            [1,0,0,0,0,0,1,2,2,1,0,0],
            [0,0,0,0,0,0,0,1,1,0,0,0],
        ];

        for (ry, row) in CURSOR.iter().enumerate() {
            let py = cy + ry as isize;
            if py < 0 || py >= height as isize {
                continue;
            }
            for (rx, &pix) in row.iter().enumerate() {
                if pix == 0 {
                    continue;
                }
                let px = cx + rx as isize;
                if px < 0 || px >= width as isize {
                    continue;
                }
                let off = (py as usize * width + px as usize) * 4;
                if off + 4 <= buf.len() {
                    if pix == 1 {
                        buf[off] = 16;
                        buf[off + 1] = 16;
                        buf[off + 2] = 16;
                        buf[off + 3] = 255;
                    } else {
                        buf[off] = 255;
                        buf[off + 1] = 255;
                        buf[off + 2] = 255;
                        buf[off + 3] = 255;
                    }
                }
            }
        }
    }
}
