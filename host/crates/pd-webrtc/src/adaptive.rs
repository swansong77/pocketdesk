use pd_encode::EncoderConfig;

/// Adjusts FPS and bitrate smoothly based on RTT, packet loss, and client focus requests.
#[derive(Debug, Clone)]
pub struct AdaptiveQualityController {
    pub width: u32,
    pub height: u32,
    pub target_fps: u32,
    pub bitrate_kbps: u32,
    pub max_bitrate_kbps: u32,
    pub min_bitrate_kbps: u32,
}

impl AdaptiveQualityController {
    pub fn new(width: u32, height: u32) -> Self {
        Self {
            width,
            height,
            target_fps: 60,
            bitrate_kbps: 15_000,
            max_bitrate_kbps: 30_000,
            min_bitrate_kbps: 1_000,
        }
    }

    pub fn set_client_cap(&mut self, fps: u32, max_bitrate_kbps: u32) {
        self.target_fps = fps.clamp(10, 120);
        self.max_bitrate_kbps = max_bitrate_kbps.max(self.min_bitrate_kbps);
        self.bitrate_kbps = self.bitrate_kbps.min(self.max_bitrate_kbps);
    }

    /// Updates bitrate and FPS tier using observed packet loss [0.0..1.0] and RTT in ms.
    pub fn update_network_sample(&mut self, packet_loss: f32, rtt_ms: f32) -> EncoderConfig {
        if packet_loss > 0.03 || rtt_ms > 120.0 {
            self.bitrate_kbps = ((self.bitrate_kbps as f32) * 0.70)
                .round()
                .max(self.min_bitrate_kbps as f32) as u32;
            if self.bitrate_kbps < 4_000 && self.target_fps > 30 {
                self.target_fps = 30;
            }
        } else if packet_loss < 0.005 && rtt_ms < 45.0 {
            self.bitrate_kbps = ((self.bitrate_kbps as f32) * 1.15)
                .round()
                .min(self.max_bitrate_kbps as f32) as u32;
            if self.bitrate_kbps >= 6_000 && self.target_fps < 60 {
                self.target_fps = 60;
            }
        }
        self.current_config()
    }

    pub fn current_config(&self) -> EncoderConfig {
        EncoderConfig {
            width: self.width,
            height: self.height,
            fps: self.target_fps,
            bitrate_kbps: self.bitrate_kbps,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn adaptive_controller_steps_down_on_loss_and_recovers() {
        let mut ctrl = AdaptiveQualityController::new(1920, 1080);
        for _ in 0..5 {
            ctrl.update_network_sample(0.08, 160.0);
        }
        assert!(ctrl.bitrate_kbps < 4_000);
        assert_eq!(ctrl.target_fps, 30);

        for _ in 0..15 {
            ctrl.update_network_sample(0.0, 12.0);
        }
        assert!(ctrl.bitrate_kbps >= 6_000);
        assert_eq!(ctrl.target_fps, 60);
    }
}
