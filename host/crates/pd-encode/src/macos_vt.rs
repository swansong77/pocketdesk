#![cfg(target_os = "macos")]

use std::ffi::c_void;
use std::ptr;
use std::sync::{Arc, Mutex};

use pd_capture::CapturedFrame;

use crate::{EncodeError, EncodedPacket, EncoderConfig, VideoCodec, VideoEncoder};

type CFTypeRef = *const c_void;
type CFStringRef = *const c_void;
type CFDictionaryRef = *const c_void;
type CFArrayRef = *const c_void;
type CFAllocatorRef = *const c_void;
type CVPixelBufferRef = *mut c_void;
type CMBlockBufferRef = *mut c_void;
type CMSampleBufferRef = *mut c_void;
type CMFormatDescriptionRef = *mut c_void;
type VTCompressionSessionRef = *mut c_void;
type OSStatus = i32;

const K_CV_PIXEL_FORMAT_TYPE_32BGRA: u32 = 0x42475241; // 'BGRA'
const K_CM_VIDEO_CODEC_TYPE_H264: u32 = 0x61766331; // 'avc1'
const K_CF_NUMBER_SINT32_TYPE: isize = 3;

#[repr(C)]
#[derive(Debug, Clone, Copy)]
struct CMTime {
    value: i64,
    timescale: i32,
    flags: u32,
    epoch: i64,
}

impl CMTime {
    const fn make(value: i64, timescale: i32) -> Self {
        Self {
            value,
            timescale,
            flags: 1, // kCMTimeFlags_Valid
            epoch: 0,
        }
    }

    const fn invalid() -> Self {
        Self {
            value: 0,
            timescale: 0,
            flags: 0,
            epoch: 0,
        }
    }
}

type VTCompressionOutputCallback = extern "C" fn(
    output_callback_ref_con: *mut c_void,
    source_frame_ref_con: *mut c_void,
    status: OSStatus,
    info_flags: u32,
    sample_buffer: CMSampleBufferRef,
);

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    static kCFBooleanTrue: CFTypeRef;
    static kCFBooleanFalse: CFTypeRef;
    static kCFTypeDictionaryKeyCallBacks: c_void;
    static kCFTypeDictionaryValueCallBacks: c_void;
    fn CFRelease(cf: CFTypeRef);
    fn CFNumberCreate(
        allocator: CFAllocatorRef,
        the_type: isize,
        value_ptr: *const c_void,
    ) -> CFTypeRef;
    fn CFDictionaryCreate(
        allocator: CFAllocatorRef,
        keys: *const CFTypeRef,
        values: *const CFTypeRef,
        num_values: isize,
        key_callbacks: *const c_void,
        value_callbacks: *const c_void,
    ) -> CFDictionaryRef;
    fn CFArrayGetCount(the_array: CFArrayRef) -> isize;
    fn CFArrayGetValueAtIndex(the_array: CFArrayRef, idx: isize) -> *const c_void;
    fn CFDictionaryGetValueIfPresent(
        the_dict: CFDictionaryRef,
        key: *const c_void,
        value: *mut *const c_void,
    ) -> u8;
}

#[link(name = "CoreVideo", kind = "framework")]
extern "C" {
    fn CVPixelBufferCreate(
        allocator: CFAllocatorRef,
        width: usize,
        height: usize,
        pixel_format_type: u32,
        pixel_buffer_attributes: CFDictionaryRef,
        pixel_buffer_out: *mut CVPixelBufferRef,
    ) -> OSStatus;
    fn CVPixelBufferLockBaseAddress(pixel_buffer: CVPixelBufferRef, lock_flags: u64) -> OSStatus;
    fn CVPixelBufferUnlockBaseAddress(pixel_buffer: CVPixelBufferRef, unlock_flags: u64) -> OSStatus;
    fn CVPixelBufferGetBaseAddress(pixel_buffer: CVPixelBufferRef) -> *mut u8;
    fn CVPixelBufferGetBytesPerRow(pixel_buffer: CVPixelBufferRef) -> usize;
    fn CVPixelBufferRelease(pixel_buffer: CVPixelBufferRef);
}

#[link(name = "CoreMedia", kind = "framework")]
extern "C" {
    static kCMSampleAttachmentKey_NotSync: CFStringRef;
    fn CMSampleBufferGetDataBuffer(sbuf: CMSampleBufferRef) -> CMBlockBufferRef;
    fn CMSampleBufferGetFormatDescription(sbuf: CMSampleBufferRef) -> CMFormatDescriptionRef;
    fn CMSampleBufferGetSampleAttachmentsArray(
        sbuf: CMSampleBufferRef,
        create_if_necessary: u8,
    ) -> CFArrayRef;
    fn CMBlockBufferGetDataLength(the_buffer: CMBlockBufferRef) -> usize;
    fn CMBlockBufferCopyDataBytes(
        the_source_buffer: CMBlockBufferRef,
        offset_to_data: usize,
        data_length: usize,
        destination: *mut u8,
    ) -> OSStatus;
    fn CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        video_desc: CMFormatDescriptionRef,
        parameter_set_index: usize,
        parameter_set_pointer_out: *mut *const u8,
        parameter_set_size_out: *mut usize,
        parameter_set_count_out: *mut usize,
        nal_unit_header_length_out: *mut i32,
    ) -> OSStatus;
}

#[link(name = "VideoToolbox", kind = "framework")]
extern "C" {
    static kVTCompressionPropertyKey_RealTime: CFStringRef;
    static kVTCompressionPropertyKey_AllowFrameReordering: CFStringRef;
    static kVTCompressionPropertyKey_AverageBitRate: CFStringRef;
    static kVTCompressionPropertyKey_ExpectedFrameRate: CFStringRef;
    static kVTCompressionPropertyKey_MaxKeyFrameInterval: CFStringRef;
    static kVTCompressionPropertyKey_ProfileLevel: CFStringRef;
    static kVTProfileLevel_H264_Baseline_AutoLevel: CFStringRef;
    static kVTEncodeFrameOptionKey_ForceKeyFrame: CFStringRef;

    fn VTCompressionSessionCreate(
        allocator: CFAllocatorRef,
        width: i32,
        height: i32,
        codec_type: u32,
        encoder_specification: CFDictionaryRef,
        source_image_buffer_attributes: CFDictionaryRef,
        compressed_data_allocator: CFAllocatorRef,
        output_callback: Option<VTCompressionOutputCallback>,
        output_callback_ref_con: *mut c_void,
        compression_session_out: *mut VTCompressionSessionRef,
    ) -> OSStatus;
    fn VTSessionSetProperty(
        session: *mut c_void,
        property_key: CFStringRef,
        property_value: CFTypeRef,
    ) -> OSStatus;
    fn VTCompressionSessionPrepareToEncodeFrames(session: VTCompressionSessionRef) -> OSStatus;
    fn VTCompressionSessionEncodeFrame(
        session: VTCompressionSessionRef,
        image_buffer: CVPixelBufferRef,
        presentation_time_stamp: CMTime,
        duration: CMTime,
        frame_properties: CFDictionaryRef,
        source_frame_refcon: *mut c_void,
        info_flags_out: *mut u32,
    ) -> OSStatus;
    fn VTCompressionSessionCompleteFrames(
        session: VTCompressionSessionRef,
        complete_until_presentation_time_stamp: CMTime,
    ) -> OSStatus;
    fn VTCompressionSessionInvalidate(session: VTCompressionSessionRef);
}

#[derive(Default)]
struct CallbackOutput {
    latest: Option<(Vec<u8>, bool)>,
    error: Option<String>,
}

/// Hardware-accelerated macOS VideoToolbox H.264 encoder emitting Annex-B byte streams.
pub struct VideoToolboxEncoder {
    session: VTCompressionSessionRef,
    config: EncoderConfig,
    force_idr: bool,
    frame_index: i64,
    output: Arc<Mutex<CallbackOutput>>,
}

// SAFETY: `VTCompressionSessionRef` access is serialized by `&mut self` inside `VideoEncoder`,
// and callbacks execute deterministically within `VTCompressionSessionCompleteFrames`.
unsafe impl Send for VideoToolboxEncoder {}

impl VideoToolboxEncoder {
    pub fn new(cfg: EncoderConfig) -> Result<Self, EncodeError> {
        let output = Arc::new(Mutex::new(CallbackOutput::default()));
        let session = create_vt_session(cfg, &output)?;
        Ok(Self {
            session,
            config: cfg,
            force_idr: true,
            frame_index: 0,
            output,
        })
    }

    fn recreate_session(&mut self, cfg: EncoderConfig) -> Result<(), EncodeError> {
        unsafe {
            if !self.session.is_null() {
                VTCompressionSessionInvalidate(self.session);
                CFRelease(self.session as CFTypeRef);
                self.session = ptr::null_mut();
            }
        }
        self.session = create_vt_session(cfg, &self.output)?;
        self.config = cfg;
        self.force_idr = true;
        Ok(())
    }
}

impl Drop for VideoToolboxEncoder {
    fn drop(&mut self) {
        unsafe {
            if !self.session.is_null() {
                VTCompressionSessionInvalidate(self.session);
                CFRelease(self.session as CFTypeRef);
                self.session = ptr::null_mut();
            }
        }
    }
}

fn create_vt_session(
    cfg: EncoderConfig,
    output: &Arc<Mutex<CallbackOutput>>,
) -> Result<VTCompressionSessionRef, EncodeError> {
    if cfg.width < 16 || cfg.height < 16 || cfg.width % 2 != 0 || cfg.height % 2 != 0 {
        return Err(EncodeError::InvalidDimensions(cfg.width, cfg.height));
    }

    let mut session: VTCompressionSessionRef = ptr::null_mut();
    let refcon = Arc::as_ptr(output) as *mut c_void;

    unsafe {
        let status = VTCompressionSessionCreate(
            ptr::null(),
            cfg.width as i32,
            cfg.height as i32,
            K_CM_VIDEO_CODEC_TYPE_H264,
            ptr::null(),
            ptr::null(),
            ptr::null(),
            Some(vt_output_callback),
            refcon,
            &mut session,
        );
        if status != 0 || session.is_null() {
            return Err(EncodeError::Init(format!(
                "VTCompressionSessionCreate failed with OSStatus {status}"
            )));
        }

        let _ = VTSessionSetProperty(session, kVTCompressionPropertyKey_RealTime, kCFBooleanTrue);
        let _ = VTSessionSetProperty(
            session,
            kVTCompressionPropertyKey_AllowFrameReordering,
            kCFBooleanFalse,
        );
        let _ = VTSessionSetProperty(
            session,
            kVTCompressionPropertyKey_ProfileLevel,
            kVTProfileLevel_H264_Baseline_AutoLevel,
        );

        let bitrate = cfg.bitrate_kbps.saturating_mul(1000).max(200_000) as i32;
        set_cf_i32_property(session, kVTCompressionPropertyKey_AverageBitRate, bitrate);

        let fps = cfg.fps.clamp(1, 120) as i32;
        set_cf_i32_property(session, kVTCompressionPropertyKey_ExpectedFrameRate, fps);
        set_cf_i32_property(
            session,
            kVTCompressionPropertyKey_MaxKeyFrameInterval,
            fps * 2,
        );

        let prep = VTCompressionSessionPrepareToEncodeFrames(session);
        if prep != 0 {
            VTCompressionSessionInvalidate(session);
            CFRelease(session as CFTypeRef);
            return Err(EncodeError::Init(format!(
                "VTCompressionSessionPrepareToEncodeFrames failed with OSStatus {prep}"
            )));
        }
    }

    Ok(session)
}

unsafe fn set_cf_i32_property(session: VTCompressionSessionRef, key: CFStringRef, val: i32) {
    let num = CFNumberCreate(ptr::null(), K_CF_NUMBER_SINT32_TYPE, (&val as *const i32).cast());
    if !num.is_null() {
        let _ = VTSessionSetProperty(session, key, num);
        CFRelease(num);
    }
}

extern "C" fn vt_output_callback(
    output_callback_ref_con: *mut c_void,
    _source_frame_ref_con: *mut c_void,
    status: OSStatus,
    _info_flags: u32,
    sample_buffer: CMSampleBufferRef,
) {
    if output_callback_ref_con.is_null() {
        return;
    }
    let output_arc = unsafe { &*(output_callback_ref_con as *const Mutex<CallbackOutput>) };
    let mut guard = match output_arc.lock() {
        Ok(g) => g,
        Err(poisoned) => poisoned.into_inner(),
    };

    if status != 0 || sample_buffer.is_null() {
        guard.error = Some(format!("VideoToolbox callback OSStatus={status}"));
        return;
    }

    match extract_annex_b(sample_buffer) {
        Ok(pkt) => {
            guard.latest = Some(pkt);
            guard.error = None;
        }
        Err(err) => {
            guard.error = Some(err);
        }
    }
}

fn extract_annex_b(sample_buffer: CMSampleBufferRef) -> Result<(Vec<u8>, bool), String> {
    unsafe {
        let mut is_keyframe = true;
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample_buffer, 0);
        if !attachments.is_null() && CFArrayGetCount(attachments) > 0 {
            let dict = CFArrayGetValueAtIndex(attachments, 0);
            if !dict.is_null() {
                let mut not_sync: *const c_void = ptr::null();
                if CFDictionaryGetValueIfPresent(
                    dict,
                    kCMSampleAttachmentKey_NotSync,
                    &mut not_sync,
                ) != 0
                    && not_sync == kCFBooleanTrue
                {
                    is_keyframe = false;
                }
            }
        }

        let mut annex_b = Vec::with_capacity(4096);
        let mut nal_header_len = 4i32;

        if is_keyframe {
            let fmt = CMSampleBufferGetFormatDescription(sample_buffer);
            if !fmt.is_null() {
                let mut ps_count: usize = 0;
                let mut ps_ptr: *const u8 = ptr::null();
                let mut ps_len: usize = 0;
                let st = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    fmt,
                    0,
                    &mut ps_ptr,
                    &mut ps_len,
                    &mut ps_count,
                    &mut nal_header_len,
                );
                if st == 0 {
                    for idx in 0..ps_count {
                        let mut ptr_i: *const u8 = ptr::null();
                        let mut len_i: usize = 0;
                        if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                            fmt,
                            idx,
                            &mut ptr_i,
                            &mut len_i,
                            ptr::null_mut(),
                            ptr::null_mut(),
                        ) == 0
                            && !ptr_i.is_null()
                            && len_i > 0
                        {
                            annex_b.extend_from_slice(&[0, 0, 0, 1]);
                            annex_b.extend_from_slice(std::slice::from_raw_parts(ptr_i, len_i));
                        }
                    }
                }
            }
        }

        let data_buf = CMSampleBufferGetDataBuffer(sample_buffer);
        if data_buf.is_null() {
            return Err("CMSampleBufferGetDataBuffer returned null".into());
        }
        let total_len = CMBlockBufferGetDataLength(data_buf);
        let mut avcc = vec![0u8; total_len];
        let copy_status =
            CMBlockBufferCopyDataBytes(data_buf, 0, total_len, avcc.as_mut_ptr());
        if copy_status != 0 {
            return Err(format!("CMBlockBufferCopyDataBytes failed: {copy_status}"));
        }

        let header_size = (nal_header_len.max(1) as usize).min(4);
        let mut offset = 0usize;
        while offset + header_size <= avcc.len() {
            let nal_len = match header_size {
                4 => u32::from_be_bytes([
                    avcc[offset],
                    avcc[offset + 1],
                    avcc[offset + 2],
                    avcc[offset + 3],
                ]) as usize,
                2 => u16::from_be_bytes([avcc[offset], avcc[offset + 1]]) as usize,
                _ => avcc[offset] as usize,
            };
            offset += header_size;
            if offset + nal_len > avcc.len() {
                break;
            }
            annex_b.extend_from_slice(&[0, 0, 0, 1]);
            annex_b.extend_from_slice(&avcc[offset..offset + nal_len]);
            offset += nal_len;
        }

        Ok((annex_b, is_keyframe))
    }
}

impl VideoEncoder for VideoToolboxEncoder {
    fn backend_name(&self) -> &'static str {
        "videotoolbox-hw"
    }

    fn codec(&self) -> VideoCodec {
        VideoCodec::H264
    }

    fn configure(&mut self, cfg: EncoderConfig) -> Result<(), EncodeError> {
        if cfg.width != self.config.width || cfg.height != self.config.height {
            return self.recreate_session(cfg);
        }
        if cfg != self.config {
            unsafe {
                let bitrate = cfg.bitrate_kbps.saturating_mul(1000).max(200_000) as i32;
                set_cf_i32_property(
                    self.session,
                    kVTCompressionPropertyKey_AverageBitRate,
                    bitrate,
                );
                let fps = cfg.fps.clamp(1, 120) as i32;
                set_cf_i32_property(self.session, kVTCompressionPropertyKey_ExpectedFrameRate, fps);
            }
            self.config = cfg;
        }
        Ok(())
    }

    fn force_keyframe(&mut self) {
        self.force_idr = true;
    }

    fn encode(&mut self, frame: &CapturedFrame) -> Result<EncodedPacket, EncodeError> {
        if frame.width != self.config.width || frame.height != self.config.height {
            let mut updated = self.config;
            updated.width = frame.width;
            updated.height = frame.height;
            self.recreate_session(updated)?;
        }

        unsafe {
            let mut pixel_buffer: CVPixelBufferRef = ptr::null_mut();
            let cv_status = CVPixelBufferCreate(
                ptr::null(),
                frame.width as usize,
                frame.height as usize,
                K_CV_PIXEL_FORMAT_TYPE_32BGRA,
                ptr::null(),
                &mut pixel_buffer,
            );
            if cv_status != 0 || pixel_buffer.is_null() {
                return Err(EncodeError::Encode(format!(
                    "CVPixelBufferCreate failed: {cv_status}"
                )));
            }

            CVPixelBufferLockBaseAddress(pixel_buffer, 0);
            let dst_ptr = CVPixelBufferGetBaseAddress(pixel_buffer);
            let dst_stride = CVPixelBufferGetBytesPerRow(pixel_buffer);
            let src_stride = (frame.width as usize) * 4;
            for row in 0..(frame.height as usize) {
                let src_off = row * src_stride;
                let dst_off = row * dst_stride;
                if src_off + src_stride <= frame.data.len() && !dst_ptr.is_null() {
                    ptr::copy_nonoverlapping(
                        frame.data.as_ptr().add(src_off),
                        dst_ptr.add(dst_off),
                        src_stride,
                    );
                }
            }
            CVPixelBufferUnlockBaseAddress(pixel_buffer, 0);

            let mut frame_props: CFDictionaryRef = ptr::null();
            if self.force_idr {
                let keys = [kVTEncodeFrameOptionKey_ForceKeyFrame as CFTypeRef];
                let values = [kCFBooleanTrue];
                frame_props = CFDictionaryCreate(
                    ptr::null(),
                    keys.as_ptr(),
                    values.as_ptr(),
                    1,
                    &kCFTypeDictionaryKeyCallBacks as *const _ as *const c_void,
                    &kCFTypeDictionaryValueCallBacks as *const _ as *const c_void,
                );
                self.force_idr = false;
            }

            if let Ok(mut guard) = self.output.lock() {
                guard.latest = None;
                guard.error = None;
            }

            let pts = CMTime::make(self.frame_index, self.config.fps.max(1) as i32);
            self.frame_index += 1;
            let duration = CMTime::make(1, self.config.fps.max(1) as i32);
            let enc_status = VTCompressionSessionEncodeFrame(
                self.session,
                pixel_buffer,
                pts,
                duration,
                frame_props,
                ptr::null_mut(),
                ptr::null_mut(),
            );
            if !frame_props.is_null() {
                CFRelease(frame_props);
            }
            CVPixelBufferRelease(pixel_buffer);

            if enc_status != 0 {
                return Err(EncodeError::Encode(format!(
                    "VTCompressionSessionEncodeFrame failed: {enc_status}"
                )));
            }

            let complete_status =
                VTCompressionSessionCompleteFrames(self.session, CMTime::invalid());
            if complete_status != 0 {
                return Err(EncodeError::Encode(format!(
                    "VTCompressionSessionCompleteFrames failed: {complete_status}"
                )));
            }
        }

        let guard = self
            .output
            .lock()
            .map_err(|_| EncodeError::Encode("VideoToolbox output lock poisoned".into()))?;
        if let Some(err) = &guard.error {
            return Err(EncodeError::Encode(err.clone()));
        }
        if let Some((data, is_keyframe)) = &guard.latest {
            Ok(EncodedPacket {
                data: data.clone(),
                is_keyframe: *is_keyframe,
                timestamp_us: frame.timestamp_us,
                codec: VideoCodec::H264,
            })
        } else {
            Err(EncodeError::Encode(
                "VideoToolbox produced no compressed output".into(),
            ))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pd_capture::{ScreenCapturer, SyntheticCapturer};

    #[test]
    fn videotoolbox_encodes_synthetic_frames_with_annex_b_keyframe() {
        let mut cap = SyntheticCapturer::new(640, 360);
        let mut enc = VideoToolboxEncoder::new(EncoderConfig {
            width: 640,
            height: 360,
            fps: 60,
            bitrate_kbps: 2_500,
        })
        .expect("VideoToolbox encoder creation should succeed on macOS");
        assert_eq!(enc.backend_name(), "videotoolbox-hw");

        let f1 = cap.capture_frame(16).unwrap().unwrap();
        let pkt1 = enc.encode(&f1).unwrap();
        assert!(!pkt1.data.is_empty());
        assert!(pkt1.is_keyframe);
        assert!(pkt1.data.starts_with(&[0, 0, 0, 1]));

        let f2 = cap.capture_frame(16).unwrap().unwrap();
        let pkt2 = enc.encode(&f2).unwrap();
        assert!(!pkt2.data.is_empty());
        assert!(pkt2.data.starts_with(&[0, 0, 0, 1]));
    }
}
