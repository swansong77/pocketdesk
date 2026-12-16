#![cfg(target_os = "macos")]

use std::ffi::c_void;
use std::time::{SystemTime, UNIX_EPOCH};

use pd_protocol::MonitorInfo;

use crate::{CaptureError, CapturedFrame, PixelFormat, ScreenCapturer};

#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    fn CGPreflightScreenCaptureAccess() -> bool;
    fn CGGetActiveDisplayList(
        max_displays: u32,
        active_displays: *mut u32,
        display_count: *mut u32,
    ) -> i32;
    fn CGDisplayIsMain(display: u32) -> u32;
    fn CGDisplayPixelsWide(display: u32) -> usize;
    fn CGDisplayPixelsHigh(display: u32) -> usize;
    fn CGDisplayCreateImage(display_id: u32) -> *const c_void;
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
            return Err(CaptureError::NoMonitors);
        }
        let primary = displays
            .iter()
            .find(|(_, m)| m.is_primary)
            .unwrap_or(&displays[0]);
        Ok(Self {
            active_id: primary.1.id.clone(),
            active_did: primary.0,
            displays,
        })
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
        let Some((did, _)) = self.displays.iter().find(|(_, m)| m.id == monitor_id) else {
            return Err(CaptureError::MonitorNotFound(monitor_id.to_string()));
        };
        self.active_id = monitor_id.to_string();
        self.active_did = *did;
        Ok(())
    }

    fn active_monitor_id(&self) -> &str {
        &self.active_id
    }

    fn capture_frame(&mut self, _timeout_ms: u32) -> Result<Option<CapturedFrame>, CaptureError> {
        unsafe {
            let img = CGDisplayCreateImage(self.active_did);
            if img.is_null() {
                return Ok(None);
            }
            let width = CGImageGetWidth(img) as u32;
            let height = CGImageGetHeight(img) as u32;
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
            let dst_stride = (width * 4) as usize;
            let mut out = vec![0u8; dst_stride * height as usize];

            if !ptr.is_null() && len >= src_bpr * height as usize {
                let src_slice = std::slice::from_raw_parts(ptr, len);
                for y in 0..height as usize {
                    let s_off = y * src_bpr;
                    let d_off = y * dst_stride;
                    out[d_off..d_off + dst_stride]
                        .copy_from_slice(&src_slice[s_off..s_off + dst_stride]);
                }
            }

            CFRelease(cf_data);
            CFRelease(img);

            let timestamp_us = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_micros() as u64)
                .unwrap_or(0);

            Ok(Some(CapturedFrame {
                width,
                height,
                stride: dst_stride as u32,
                format: PixelFormat::Bgra8,
                data: out,
                timestamp_us,
            }))
        }
    }
}
