#![cfg(target_os = "windows")]

use windows::Win32::Media::MediaFoundation::{
    IMFActivate, MFTEnumEx, MFT_CATEGORY_VIDEO_ENCODER, MFT_ENUM_FLAG_HARDWARE,
    MFT_FRIENDLY_NAME_Attribute, MFT_REGISTER_TYPE_INFO, MFMediaType_Video, MFVideoFormat_H264,
};
use windows::Win32::System::Com::{CoInitializeEx, CoTaskMemFree, COINIT_MULTITHREADED};

pub fn enumerate_hw_h264_encoders() -> Vec<String> {
    let mut names = Vec::new();
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let output_type = MFT_REGISTER_TYPE_INFO {
            guidMajorType: MFMediaType_Video,
            guidSubtype: MFVideoFormat_H264,
        };
        let mut activates: *mut Option<IMFActivate> = std::ptr::null_mut();
        let mut count = 0u32;
        if MFTEnumEx(
            MFT_CATEGORY_VIDEO_ENCODER,
            MFT_ENUM_FLAG_HARDWARE,
            None,
            Some(&output_type),
            &mut activates,
            &mut count,
        )
        .is_ok()
            && !activates.is_null()
        {
            let slice = std::slice::from_raw_parts(activates, count as usize);
            for item in slice {
                if let Some(act) = item {
                    let mut pwstr = windows::core::PWSTR::null();
                    let mut len = 0u32;
                    if act
                        .GetAllocatedString(&MFT_FRIENDLY_NAME_Attribute, &mut pwstr, &mut len)
                        .is_ok()
                        && !pwstr.is_null()
                    {
                        if let Ok(name) = pwstr.to_string() {
                            names.push(format!("{name} (HW H264)"));
                        }
                        CoTaskMemFree(Some(pwstr.0 as *const _));
                    }
                }
            }
            CoTaskMemFree(Some(activates as *const _));
        }
    }
    names
}
