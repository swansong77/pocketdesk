#![cfg(target_os = "windows")]

use std::ptr;
use std::slice;
use std::time::{SystemTime, UNIX_EPOCH};

use pd_protocol::MonitorInfo;
use windows::core::Interface;
use windows::Win32::Graphics::Direct3D::D3D_DRIVER_TYPE_UNKNOWN;
use windows::Win32::Graphics::Direct3D11::{
    D3D11CreateDevice, ID3D11Device, ID3D11DeviceContext, ID3D11Texture2D, D3D11_CPU_ACCESS_READ,
    D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_MAPPED_SUBRESOURCE, D3D11_MAP_READ, D3D11_SDK_VERSION,
    D3D11_TEXTURE2D_DESC, D3D11_USAGE_STAGING,
};
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM;
use windows::Win32::Graphics::Dxgi::{
    CreateDXGIFactory1, IDXGIAdapter1, IDXGIFactory1, IDXGIOutput, IDXGIOutput1,
    IDXGIOutputDuplication, IDXGIResource, DXGI_ERROR_ACCESS_LOST, DXGI_ERROR_WAIT_TIMEOUT,
    DXGI_OUTDUPL_FRAME_INFO,
};

use crate::{CaptureError, CapturedFrame, PixelFormat, ScreenCapturer};

struct OutputTarget {
    info: MonitorInfo,
    adapter_index: u32,
    output_index: u32,
}

pub struct WindowsDxgiCapturer {
    targets: Vec<OutputTarget>,
    active_id: String,
    device: Option<ID3D11Device>,
    context: Option<ID3D11DeviceContext>,
    duplication: Option<IDXGIOutputDuplication>,
    staging: Option<ID3D11Texture2D>,
    staging_dims: (u32, u32),
}

impl WindowsDxgiCapturer {
    pub fn new() -> Result<Self, CaptureError> {
        let targets = enumerate_outputs()?;
        if targets.is_empty() {
            return Err(CaptureError::NoMonitors);
        }
        let active_id = targets
            .iter()
            .find(|t| t.info.is_primary)
            .unwrap_or(&targets[0])
            .info
            .id
            .clone();

        let mut inst = Self {
            targets,
            active_id,
            device: None,
            context: None,
            duplication: None,
            staging: None,
            staging_dims: (0, 0),
        };
        inst.init_duplication()?;
        Ok(inst)
    }

    fn init_duplication(&mut self) -> Result<(), CaptureError> {
        self.duplication = None;
        self.staging = None;

        let target = self
            .targets
            .iter()
            .find(|t| t.info.id == self.active_id)
            .ok_or(CaptureError::NoMonitors)?;

        unsafe {
            let factory: IDXGIFactory1 =
                CreateDXGIFactory1().map_err(|e| CaptureError::Backend(e.to_string()))?;
            let adapter: IDXGIAdapter1 = factory
                .EnumAdapters1(target.adapter_index)
                .map_err(|e| CaptureError::Backend(e.to_string()))?;

            let mut device = None;
            let mut context = None;
            D3D11CreateDevice(
                &adapter,
                D3D_DRIVER_TYPE_UNKNOWN,
                None,
                D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                None,
                D3D11_SDK_VERSION,
                Some(&mut device),
                None,
                Some(&mut context),
            )
            .map_err(|e| CaptureError::Backend(e.to_string()))?;

            let device = device.ok_or_else(|| CaptureError::Backend("null D3D11 device".into()))?;
            let context =
                context.ok_or_else(|| CaptureError::Backend("null D3D11 context".into()))?;

            let output: IDXGIOutput = adapter
                .EnumOutputs(target.output_index)
                .map_err(|e| CaptureError::Backend(e.to_string()))?;
            let output1: IDXGIOutput1 = output
                .cast()
                .map_err(|e| CaptureError::Backend(e.to_string()))?;
            let duplication = output1
                .DuplicateOutput(&device)
                .map_err(|e| CaptureError::Backend(e.to_string()))?;

            self.device = Some(device);
            self.context = Some(context);
            self.duplication = Some(duplication);
            self.staging_dims = (0, 0);
        }
        Ok(())
    }

    fn ensure_staging(&mut self, width: u32, height: u32) -> Result<(), CaptureError> {
        if self.staging.is_some() && self.staging_dims == (width, height) {
            return Ok(());
        }
        let device = self
            .device
            .as_ref()
            .ok_or_else(|| CaptureError::Backend("missing D3D11 device".into()))?;
        let desc = D3D11_TEXTURE2D_DESC {
            Width: width,
            Height: height,
            MipLevels: 1,
            ArraySize: 1,
            Format: DXGI_FORMAT_B8G8R8A8_UNORM,
            SampleDesc: windows::Win32::Graphics::Dxgi::Common::DXGI_SAMPLE_DESC {
                Count: 1,
                Quality: 0,
            },
            Usage: D3D11_USAGE_STAGING,
            BindFlags: 0,
            CPUAccessFlags: D3D11_CPU_ACCESS_READ.0 as u32,
            MiscFlags: 0,
        };
        let mut tex = None;
        unsafe {
            device
                .CreateTexture2D(&desc, None, Some(&mut tex))
                .map_err(|e| CaptureError::Backend(e.to_string()))?;
        }
        self.staging = tex;
        self.staging_dims = (width, height);
        Ok(())
    }
}

impl ScreenCapturer for WindowsDxgiCapturer {
    fn backend_name(&self) -> &'static str {
        "windows-dxgi-dupl"
    }

    fn list_monitors(&self) -> Result<Vec<MonitorInfo>, CaptureError> {
        Ok(self.targets.iter().map(|t| t.info.clone()).collect())
    }

    fn select_monitor(&mut self, monitor_id: &str) -> Result<(), CaptureError> {
        if !self.targets.iter().any(|t| t.info.id == monitor_id) {
            return Err(CaptureError::MonitorNotFound(monitor_id.to_string()));
        }
        if self.active_id != monitor_id {
            self.active_id = monitor_id.to_string();
            self.init_duplication()?;
        }
        Ok(())
    }

    fn active_monitor_id(&self) -> &str {
        &self.active_id
    }

    fn capture_frame(&mut self, timeout_ms: u32) -> Result<Option<CapturedFrame>, CaptureError> {
        if self.duplication.is_none() {
            self.init_duplication()?;
        }
        let duplication = self.duplication.as_ref().unwrap();

        let mut frame_info = DXGI_OUTDUPL_FRAME_INFO::default();
        let mut resource: Option<IDXGIResource> = None;

        let res = unsafe { duplication.AcquireNextFrame(timeout_ms, &mut frame_info, &mut resource) };
        if let Err(err) = res {
            if err.code() == DXGI_ERROR_WAIT_TIMEOUT {
                return Ok(None);
            }
            if err.code() == DXGI_ERROR_ACCESS_LOST {
                self.init_duplication()?;
                return Ok(None);
            }
            return Err(CaptureError::Backend(err.to_string()));
        }

        let resource = match resource {
            Some(r) => r,
            None => {
                unsafe {
                    let _ = duplication.ReleaseFrame();
                }
                return Ok(None);
            }
        };

        let tex: ID3D11Texture2D = resource
            .cast()
            .map_err(|e| CaptureError::Backend(e.to_string()))?;
        let mut tex_desc = D3D11_TEXTURE2D_DESC::default();
        unsafe {
            tex.GetDesc(&mut tex_desc);
        }
        let width = tex_desc.Width;
        let height = tex_desc.Height;

        self.ensure_staging(width, height)?;
        let context = self.context.as_ref().unwrap();
        let staging = self.staging.as_ref().unwrap();

        let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
        let mut buf = vec![0u8; (width * height * 4) as usize];

        unsafe {
            context.CopyResource(staging, &tex);
            context
                .Map(staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped))
                .map_err(|e| CaptureError::Backend(e.to_string()))?;

            let src_ptr = mapped.pData as *const u8;
            let row_pitch = mapped.RowPitch as usize;
            let dst_stride = (width * 4) as usize;
            for row in 0..height as usize {
                let src_row = slice::from_raw_parts(src_ptr.add(row * row_pitch), dst_stride);
                let dst_offset = row * dst_stride;
                ptr::copy_nonoverlapping(
                    src_row.as_ptr(),
                    buf[dst_offset..dst_offset + dst_stride].as_mut_ptr(),
                    dst_stride,
                );
            }

            context.Unmap(staging, 0);
            let _ = self.duplication.as_ref().unwrap().ReleaseFrame();
        }

        let timestamp_us = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_micros() as u64)
            .unwrap_or(0);

        Ok(Some(CapturedFrame {
            width,
            height,
            stride: width * 4,
            format: PixelFormat::Bgra8,
            data: buf,
            timestamp_us,
        }))
    }
}

fn enumerate_outputs() -> Result<Vec<OutputTarget>, CaptureError> {
    let mut targets = Vec::new();
    unsafe {
        let factory: IDXGIFactory1 =
            CreateDXGIFactory1().map_err(|e| CaptureError::Backend(e.to_string()))?;
        let mut adapter_idx = 0u32;
        while let Ok(adapter) = factory.EnumAdapters1(adapter_idx) {
            let mut output_idx = 0u32;
            while let Ok(output) = adapter.EnumOutputs(output_idx) {
                if let Ok(desc) = output.GetDesc() {
                    if desc.AttachedToDesktop.as_bool() {
                        let rect = desc.DesktopCoordinates;
                        let width = (rect.right - rect.left).unsigned_abs();
                        let height = (rect.bottom - rect.top).unsigned_abs();
                        let raw_name = String::from_utf16_lossy(
                            &desc.DeviceName[..desc
                                .DeviceName
                                .iter()
                                .position(|&c| c == 0)
                                .unwrap_or(desc.DeviceName.len())],
                        );
                        let is_primary = rect.left == 0 && rect.top == 0;
                        targets.push(OutputTarget {
                            info: MonitorInfo {
                                id: format!("dxgi-{adapter_idx}-{output_idx}"),
                                name: raw_name,
                                width,
                                height,
                                refresh_hz: 60,
                                is_primary,
                            },
                            adapter_index: adapter_idx,
                            output_index: output_idx,
                        });
                    }
                }
                output_idx += 1;
            }
            adapter_idx += 1;
        }
    }
    Ok(targets)
}
