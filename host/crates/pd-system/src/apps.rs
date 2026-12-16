#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux", test))]
use std::path::Path;
use std::process::Command;

use pd_protocol::AppEntry;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FocusedAppInfo {
    pub app_id: String,
    pub title: String,
    pub executable: String,
}

/// Lists installed GUI applications with optional base64-encoded PNG icons.
pub fn enumerate_installed_apps() -> Vec<AppEntry> {
    #[cfg(target_os = "windows")]
    {
        return enumerate_windows_start_menu_apps();
    }
    #[cfg(target_os = "macos")]
    {
        return enumerate_macos_apps();
    }
    #[cfg(target_os = "linux")]
    {
        return enumerate_linux_desktop_apps();
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    vec![]
}

/// Launches an installed app or custom command, focusing it if already running where supported.
pub fn launch_or_focus_app(app_id_or_command: &str) -> Result<String, String> {
    let target = app_id_or_command.trim();
    if target.is_empty() {
        return Err("empty app identifier or command".into());
    }

    #[cfg(target_os = "windows")]
    {
        let escaped = target.replace('\'', "''");
        let ps = format!(
            "Start-Process -FilePath '{escaped}' -ErrorAction Stop"
        );
        let status = Command::new("powershell")
            .args(["-NoProfile", "-Command", &ps])
            .status()
            .map_err(|e| e.to_string())?;
        return if status.success() {
            Ok(format!("Launched {target}"))
        } else {
            Err(format!("Failed to launch {target}"))
        };
    }

    #[cfg(target_os = "macos")]
    {
        let res = if target.ends_with(".app") || !target.contains('/') {
            Command::new("open").args(["-a", target]).status()
        } else {
            Command::new("sh").args(["-c", target]).spawn().map(|_| {
                std::process::ExitStatus::default()
            })
        };
        return match res {
            Ok(_) => Ok(format!("Launched {target}")),
            Err(e) => Err(e.to_string()),
        };
    }

    #[cfg(target_os = "linux")]
    {
        if target.ends_with(".desktop") {
            let status = Command::new("gtk-launch")
                .arg(target)
                .status()
                .map_err(|e| e.to_string())?;
            return if status.success() {
                Ok(format!("Launched {target}"))
            } else {
                Err(format!("gtk-launch failed for {target}"))
            };
        }
        Command::new("sh")
            .args(["-c", target])
            .spawn()
            .map_err(|e| e.to_string())?;
        return Ok(format!("Launched {target}"));
    }

    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    Err("unsupported OS".into())
}

/// Queries the currently focused foreground window/application on the host.
pub fn get_focused_app() -> Option<FocusedAppInfo> {
    #[cfg(target_os = "windows")]
    {
        return get_windows_focused_app();
    }
    #[cfg(target_os = "macos")]
    {
        let out = Command::new("osascript")
            .args([
                "-e",
                "tell application \"System Events\" to get {name, bundle identifier} of first application process whose frontmost is true",
            ])
            .output()
            .ok()?;
        if !out.status.success() {
            return None;
        }
        let line = String::from_utf8_lossy(&out.stdout).trim().to_string();
        let parts: Vec<&str> = line.split(',').map(|s| s.trim()).collect();
        let name = parts.first().copied().unwrap_or("").to_string();
        let bundle = parts.get(1).copied().unwrap_or(&name).to_string();
        if name.is_empty() {
            return None;
        }
        return Some(FocusedAppInfo {
            app_id: bundle,
            title: name.clone(),
            executable: name,
        });
    }
    #[cfg(target_os = "linux")]
    {
        let out = Command::new("xdotool")
            .args(["getactivewindow", "getwindowname"])
            .output()
            .ok()?;
        if !out.status.success() {
            return None;
        }
        let title = String::from_utf8_lossy(&out.stdout).trim().to_string();
        if title.is_empty() {
            return None;
        }
        return Some(FocusedAppInfo {
            app_id: title.clone(),
            title: title.clone(),
            executable: title,
        });
    }
    #[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
    None
}

#[cfg(target_os = "windows")]
fn enumerate_windows_start_menu_apps() -> Vec<AppEntry> {
    let script = r#"
Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue
$roots = @("$env:ProgramData\Microsoft\Windows\Start Menu\Programs", "$env:APPDATA\Microsoft\Windows\Start Menu\Programs")
$sh = New-Object -ComObject WScript.Shell
$seen = @{}
foreach ($r in $roots) {
  if (Test-Path $r) {
    Get-ChildItem -Path $r -Filter *.lnk -Recurse -ErrorAction SilentlyContinue | Select-Object -First 60 | ForEach-Object {
      try {
        $lnk = $sh.CreateShortcut($_.FullName)
        $target = $lnk.TargetPath
        if ($target -and (Test-Path $target) -and -not $seen.ContainsKey($target)) {
          $seen[$target] = $true
          $name = [IO.Path]::GetFileNameWithoutExtension($_.Name)
          $exe = [IO.Path]::GetFileName($target)
          $b64 = ""
          try {
            $icon = [System.Drawing.Icon]::ExtractAssociatedIcon($target)
            if ($icon) {
              $bmp = New-Object System.Drawing.Bitmap($icon.ToBitmap(), 48, 48)
              $ms = New-Object System.IO.MemoryStream
              $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
              $b64 = [Convert]::ToBase64String($ms.ToArray())
              $ms.Dispose(); $bmp.Dispose(); $icon.Dispose()
            }
          } catch {}
          Write-Output "$name|$target|$exe|$b64"
        }
      } catch {}
    }
  }
}
"#;
    let Ok(out) = Command::new("powershell")
        .args(["-NoProfile", "-Command", script])
        .output()
    else {
        return vec![];
    };
    if !out.status.success() {
        return vec![];
    }
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter_map(|line| {
            let parts: Vec<&str> = line.split('|').collect();
            if parts.len() >= 3 {
                let icon_png_b64 = parts
                    .get(3)
                    .map(|s| s.trim())
                    .filter(|s| !s.is_empty())
                    .map(|s| s.to_string());
                Some(AppEntry {
                    id: parts[1].to_string(),
                    name: parts[0].to_string(),
                    executable: parts[2].to_string(),
                    icon_png_b64,
                })
            } else {
                None
            }
        })
        .collect()
}

#[cfg(target_os = "windows")]
fn get_windows_focused_app() -> Option<FocusedAppInfo> {
    use windows::Win32::Foundation::MAX_PATH;
    use windows::Win32::System::Threading::{
        OpenProcess, QueryFullProcessImageNameW, PROCESS_NAME_WIN32,
        PROCESS_QUERY_LIMITED_INFORMATION,
    };
    use windows::Win32::UI::WindowsAndMessaging::{
        GetForegroundWindow, GetWindowTextW, GetWindowThreadProcessId,
    };
    use windows::core::PWSTR;

    unsafe {
        let hwnd = GetForegroundWindow();
        if hwnd.0.is_null() {
            return None;
        }
        let mut title_buf = [0u16; 256];
        let tlen = GetWindowTextW(hwnd, &mut title_buf);
        let title = String::from_utf16_lossy(&title_buf[..tlen as usize]);

        let mut pid = 0u32;
        GetWindowThreadProcessId(hwnd, Some(&mut pid));
        if pid == 0 {
            return None;
        }

        let proc_handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
        let mut path_buf = [0u16; MAX_PATH as usize];
        let mut size = path_buf.len() as u32;
        let ok = QueryFullProcessImageNameW(
            proc_handle,
            PROCESS_NAME_WIN32,
            PWSTR(path_buf.as_mut_ptr()),
            &mut size,
        )
        .is_ok();
        let _ = windows::Win32::Foundation::CloseHandle(proc_handle);
        if !ok {
            return None;
        }
        let full_path = String::from_utf16_lossy(&path_buf[..size as usize]);
        let exe = Path::new(&full_path)
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or(&full_path)
            .to_string();

        Some(FocusedAppInfo {
            app_id: exe.clone(),
            title,
            executable: exe,
        })
    }
}

#[cfg(target_os = "macos")]
fn extract_macos_app_icon_b64(app_bundle: &Path, stem: &str) -> Option<String> {
    use base64::Engine as _;

    let res_dir = app_bundle.join("Contents/Resources");
    if !res_dir.is_dir() {
        return None;
    }

    let direct_candidates = [
        res_dir.join(format!("{stem}.icns")),
        res_dir.join("AppIcon.icns"),
        res_dir.join("app.icns"),
    ];
    let mut icns_path = direct_candidates.into_iter().find(|p| p.is_file());
    if icns_path.is_none() {
        if let Ok(entries) = std::fs::read_dir(&res_dir) {
            icns_path = entries
                .flatten()
                .map(|e| e.path())
                .find(|p| p.extension().and_then(|ext| ext.to_str()) == Some("icns"));
        }
    }
    let icns = icns_path?;

    let tmp_png = std::env::temp_dir().join(format!(
        "pd_icon_{}_{}.png",
        std::process::id(),
        stem.replace(|c: char| !c.is_ascii_alphanumeric(), "_")
    ));
    let out = Command::new("sips")
        .args([
            "-s",
            "format",
            "png",
            "-z",
            "48",
            "48",
            icns.to_str()?,
            "--out",
            tmp_png.to_str()?,
        ])
        .output()
        .ok()?;
    let bytes = if out.status.success() {
        std::fs::read(&tmp_png).ok()
    } else {
        None
    };
    let _ = std::fs::remove_file(&tmp_png);
    bytes.map(|b| base64::engine::general_purpose::STANDARD.encode(b))
}

#[cfg(target_os = "macos")]
fn enumerate_macos_apps() -> Vec<AppEntry> {
    let mut apps = Vec::new();
    let dirs = ["/Applications", "/System/Applications"];
    for dir in dirs {
        if let Ok(entries) = std::fs::read_dir(dir) {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.extension().and_then(|e| e.to_str()) == Some("app") {
                    if let Some(stem) = path.file_stem().and_then(|s| s.to_str()) {
                        let icon_png_b64 = if apps.len() < 32 {
                            extract_macos_app_icon_b64(&path, stem)
                        } else {
                            None
                        };
                        apps.push(AppEntry {
                            id: path.to_string_lossy().to_string(),
                            name: stem.to_string(),
                            executable: format!("{stem}.app"),
                            icon_png_b64,
                        });
                    }
                }
            }
        }
    }
    apps.sort_by(|a, b| a.name.cmp(&b.name));
    apps
}

#[cfg(any(target_os = "linux", test))]
pub fn parse_desktop_entry(id: &str, contents: &str) -> Option<AppEntry> {
    let mut in_desktop_entry = false;
    let mut name: Option<String> = None;
    let mut exec: Option<String> = None;
    let mut icon_key: Option<String> = None;
    let mut no_display = false;
    let mut entry_type: Option<String> = None;

    for raw_line in contents.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if line.starts_with('[') {
            in_desktop_entry = line == "[Desktop Entry]";
            continue;
        }
        if !in_desktop_entry {
            continue;
        }
        if let Some((k, v)) = line.split_once('=') {
            match k.trim() {
                "Name" if name.is_none() => name = Some(v.trim().to_string()),
                "Exec" => exec = Some(v.trim().to_string()),
                "Icon" => icon_key = Some(v.trim().to_string()),
                "NoDisplay" => no_display = v.trim().eq_ignore_ascii_case("true"),
                "Type" => entry_type = Some(v.trim().to_string()),
                _ => {}
            }
        }
    }

    if no_display || entry_type.as_deref() != Some("Application") {
        return None;
    }

    let name = name?;
    let exec = exec?;
    let exe_name = exec
        .split_whitespace()
        .next()
        .and_then(|p| Path::new(p).file_name().and_then(|s| s.to_str()))
        .unwrap_or(&exec)
        .to_string();

    let icon_png_b64 = icon_key.and_then(|k| resolve_linux_icon_png(&k));

    Some(AppEntry {
        id: id.to_string(),
        name,
        executable: exe_name,
        icon_png_b64,
    })
}

#[cfg(any(target_os = "linux", test))]
fn resolve_linux_icon_png(icon: &str) -> Option<String> {
    use base64::Engine as _;

    let p = Path::new(icon);
    if p.is_absolute() && p.extension().and_then(|e| e.to_str()) == Some("png") {
        let bytes = std::fs::read(p).ok()?;
        return Some(base64::engine::general_purpose::STANDARD.encode(bytes));
    }

    let candidates = [
        format!("/usr/share/icons/hicolor/64x64/apps/{icon}.png"),
        format!("/usr/share/icons/hicolor/48x48/apps/{icon}.png"),
        format!("/usr/share/icons/hicolor/128x128/apps/{icon}.png"),
        format!("/usr/share/pixmaps/{icon}.png"),
    ];
    for c in candidates {
        if let Ok(bytes) = std::fs::read(c) {
            return Some(base64::engine::general_purpose::STANDARD.encode(bytes));
        }
    }
    None
}

#[cfg(target_os = "linux")]
fn enumerate_linux_desktop_apps() -> Vec<AppEntry> {
    let mut apps = Vec::new();
    let mut dirs = vec![std::path::PathBuf::from("/usr/share/applications")];
    if let Some(home) = std::env::var_os("HOME") {
        dirs.push(Path::new(&home).join(".local/share/applications"));
    }
    for dir in dirs {
        if let Ok(entries) = std::fs::read_dir(dir) {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.extension().and_then(|e| e.to_str()) == Some("desktop") {
                    if let Ok(raw) = std::fs::read_to_string(&path) {
                        if let Some(id) = path.file_name().and_then(|s| s.to_str()) {
                            if let Some(app) = parse_desktop_entry(id, &raw) {
                                apps.push(app);
                            }
                        }
                    }
                }
            }
        }
    }
    apps.sort_by(|a, b| a.name.cmp(&b.name));
    apps
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_linux_desktop_file_and_skips_nodisplay() {
        let valid = "[Desktop Entry]\nType=Application\nName=Visual Studio Code\nExec=/usr/share/code/code %F\n";
        let app = parse_desktop_entry("code.desktop", valid).unwrap();
        assert_eq!(app.name, "Visual Studio Code");
        assert_eq!(app.executable, "code");

        let hidden = "[Desktop Entry]\nType=Application\nName=Helper\nExec=/bin/true\nNoDisplay=true\n";
        assert!(parse_desktop_entry("helper.desktop", hidden).is_none());
    }
}
