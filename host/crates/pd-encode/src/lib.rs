use openh264::encoder::{Encoder, EncoderConfig as OpenH264Config};
use openh264::formats::{BgraSliceU8, YUVBuffer};
use pd_capture::CapturedFrame;
use thiserror::Error;

#[cfg(target_os = "macos")]
pub mod macos_vt;
#[cfg(target_os = "windows")]
pub mod windows_mf;

#[derive(Debug, Error)]
pub enum EncodeError {
    #[error("unsupported frame dimensions: {0}x{1}")]
    InvalidDimensions(u32, u32),
    #[error("encoder initialization failed: {0}")]
    Init(String),
    #[error("encode step failed: {0}")]
    Encode(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VideoCodec {
    H264,
    Hevc,
}

impl VideoCodec {
    pub fn as_str(&self) -> &'static str {
        match self {
            VideoCodec::H264 => "H264",
            VideoCodec::Hevc => "HEVC",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EncoderConfig {
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub bitrate_kbps: u32,
}

#[derive(Debug, Clone)]
pub struct EncodedPacket {
    pub data: Vec<u8>,
    pub is_keyframe: bool,
    pub timestamp_us: u64,
    pub codec: VideoCodec,
}

pub trait VideoEncoder: Send {
    fn backend_name(&self) -> &'static str;
    fn codec(&self) -> VideoCodec;
    fn configure(&mut self, cfg: EncoderConfig) -> Result<(), EncodeError>;
    fn force_keyframe(&mut self);
    fn encode(&mut self, frame: &CapturedFrame) -> Result<EncodedPacket, EncodeError>;
}

pub struct OpenH264Encoder {
    encoder: Encoder,
    config: EncoderConfig,
    force_idr: bool,
}

impl OpenH264Encoder {
    pub fn new(cfg: EncoderConfig) -> Result<Self, EncodeError> {
        let encoder = build_openh264(cfg)?;
        Ok(Self {
            encoder,
            config: cfg,
            force_idr: true,
        })
    }
}

fn build_openh264(cfg: EncoderConfig) -> Result<Encoder, EncodeError> {
    if cfg.width < 16 || cfg.height < 16 || cfg.width % 2 != 0 || cfg.height % 2 != 0 {
        return Err(EncodeError::InvalidDimensions(cfg.width, cfg.height));
    }
    let oh_cfg = OpenH264Config::new()
        .max_frame_rate(cfg.fps.max(1) as f32)
        .set_bitrate_bps(cfg.bitrate_kbps.saturating_mul(1000))
        .enable_skip_frame(false);
    Encoder::with_api_config(openh264::OpenH264API::from_source(), oh_cfg)
        .map_err(|e| EncodeError::Init(format!("{e:?}")))
}

impl VideoEncoder for OpenH264Encoder {
    fn backend_name(&self) -> &'static str {
        "openh264-sw"
    }

    fn codec(&self) -> VideoCodec {
        VideoCodec::H264
    }

    fn configure(&mut self, cfg: EncoderConfig) -> Result<(), EncodeError> {
        if cfg != self.config {
            self.encoder = build_openh264(cfg)?;
            self.config = cfg;
            self.force_idr = true;
        }
        Ok(())
    }

    fn force_keyframe(&mut self) {
        self.force_idr = true;
        self.encoder.force_intra_frame();
    }

    fn encode(&mut self, frame: &CapturedFrame) -> Result<EncodedPacket, EncodeError> {
        if frame.width != self.config.width || frame.height != self.config.height {
            let mut updated = self.config;
            updated.width = frame.width;
            updated.height = frame.height;
            self.configure(updated)?;
        }

        if self.force_idr {
            self.encoder.force_intra_frame();
            self.force_idr = false;
        }

        let bgra = BgraSliceU8::new(
            &frame.data,
            (frame.width as usize, frame.height as usize),
        );
        let yuv = YUVBuffer::from_rgb_source(bgra);
        let bitstream = self
            .encoder
            .encode(&yuv)
            .map_err(|e| EncodeError::Encode(format!("{e:?}")))?;

        let frame_type = bitstream.frame_type();
        let is_keyframe = matches!(
            frame_type,
            openh264::encoder::FrameType::IDR | openh264::encoder::FrameType::I
        );

        Ok(EncodedPacket {
            data: bitstream.to_vec(),
            is_keyframe,
            timestamp_us: frame.timestamp_us,
            codec: VideoCodec::H264,
        })
    }
}

pub fn probe_available_encoders() -> Vec<String> {
    #[allow(unused_mut)]
    let mut found = Vec::new();
    #[cfg(target_os = "windows")]
    {
        found.extend(windows_mf::enumerate_hw_h264_encoders());
    }
    #[cfg(target_os = "macos")]
    {
        found.push("videotoolbox-hw (H264 Apple VideoToolbox)".to_string());
    }
    #[cfg(target_os = "linux")]
    {
        if std::path::Path::new("/dev/dri/renderD128").exists() {
            found.push("VAAPI (/dev/dri/renderD128)".to_string());
        }
        if std::path::Path::new("/dev/nvidia0").exists() {
            found.push("NVENC (/dev/nvidia0)".to_string());
        }
    }
    found.push("openh264-sw (H264)".to_string());
    found
}

pub fn create_default_encoder(cfg: EncoderConfig) -> Result<Box<dyn VideoEncoder>, EncodeError> {
    #[cfg(target_os = "macos")]
    {
        match macos_vt::VideoToolboxEncoder::new(cfg) {
            Ok(vt) => return Ok(Box::new(vt)),
            Err(err) => {
                tracing::warn!("VideoToolbox unavailable ({err}), falling back to OpenH264");
            }
        }
    }
    Ok(Box::new(OpenH264Encoder::new(cfg)?))
}

#[cfg(test)]
mod tests {
    use super::*;
    use pd_capture::{ScreenCapturer, SyntheticCapturer};

    #[test]
    fn openh264_encodes_synthetic_frames_with_keyframe() {
        let mut cap = SyntheticCapturer::new(640, 360);
        let mut enc = OpenH264Encoder::new(EncoderConfig {
            width: 640,
            height: 360,
            fps: 60,
            bitrate_kbps: 2_500,
        })
        .unwrap();

        let f1 = cap.capture_frame(16).unwrap().unwrap();
        let pkt1 = enc.encode(&f1).unwrap();
        assert!(!pkt1.data.is_empty());
        assert!(pkt1.is_keyframe);
        assert_eq!(pkt1.codec, VideoCodec::H264);

        let f2 = cap.capture_frame(16).unwrap().unwrap();
        let pkt2 = enc.encode(&f2).unwrap();
        assert!(!pkt2.data.is_empty());
    }
}
