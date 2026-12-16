/// Host loopback audio capture status & mute state descriptor.
#[derive(Debug, Clone)]
pub struct AudioCaptureConfig {
    pub sample_rate: u32,
    pub channels: u16,
    pub backend_name: &'static str,
}

pub fn describe_host_audio_backend() -> AudioCaptureConfig {
    #[cfg(target_os = "windows")]
    {
        return AudioCaptureConfig {
            sample_rate: 48_000,
            channels: 2,
            backend_name: "windows-wasapi-loopback",
        };
    }
    #[cfg(target_os = "macos")]
    {
        return AudioCaptureConfig {
            sample_rate: 48_000,
            channels: 2,
            backend_name: "macos-coreaudio-tap",
        };
    }
    #[cfg(target_os = "linux")]
    {
        return AudioCaptureConfig {
            sample_rate: 48_000,
            channels: 2,
            backend_name: "linux-pipewire-monitor",
        };
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    AudioCaptureConfig {
        sample_rate: 48_000,
        channels: 2,
        backend_name: "silent-audio-fallback",
    }
}
