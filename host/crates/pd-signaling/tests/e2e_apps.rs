use base64::Engine as _;
use pd_system::enumerate_installed_apps;

#[test]
fn host_app_enumeration_returns_apps_and_png_icons_on_macos() {
    let apps = enumerate_installed_apps();
    // On macOS /Applications + /System/Applications always has system apps.
    assert!(!apps.is_empty(), "expected at least 1 installed app");

    let with_icons: Vec<_> = apps.iter().filter_map(|a| a.icon_png_b64.as_ref()).collect();
    assert!(
        !with_icons.is_empty(),
        "expected at least 1 macOS app icon PNG extracted via sips"
    );
    let png = base64::engine::general_purpose::STANDARD
        .decode(with_icons[0])
        .expect("valid base64 icon");
    assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"), "expected PNG header");
}
