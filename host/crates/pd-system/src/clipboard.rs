use std::io::Write;
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};

pub trait ClipboardProvider: Send + Sync {
    fn read_text(&self) -> Result<String, String>;
    fn write_text(&self, text: &str) -> Result<(), String>;
}

pub struct OsClipboard;

impl ClipboardProvider for OsClipboard {
    fn read_text(&self) -> Result<String, String> {
        #[cfg(target_os = "macos")]
        {
            let out = Command::new("pbpaste").output().map_err(|e| e.to_string())?;
            if out.status.success() {
                return Ok(String::from_utf8_lossy(&out.stdout).to_string());
            }
            return Err("pbpaste failed".into());
        }
        #[cfg(target_os = "windows")]
        {
            let out = Command::new("powershell")
                .args(["-NoProfile", "-Command", "Get-Clipboard -Raw"])
                .output()
                .map_err(|e| e.to_string())?;
            if out.status.success() {
                return Ok(String::from_utf8_lossy(&out.stdout).to_string());
            }
            return Err("Get-Clipboard failed".into());
        }
        #[cfg(target_os = "linux")]
        {
            if let Ok(out) = Command::new("wl-paste").args(["--no-newline"]).output() {
                if out.status.success() {
                    return Ok(String::from_utf8_lossy(&out.stdout).to_string());
                }
            }
            let out = Command::new("xclip")
                .args(["-o", "-selection", "clipboard"])
                .output()
                .map_err(|e| e.to_string())?;
            if out.status.success() {
                return Ok(String::from_utf8_lossy(&out.stdout).to_string());
            }
            return Err("clipboard read failed".into());
        }
        #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
        Err("unsupported OS".into())
    }

    fn write_text(&self, text: &str) -> Result<(), String> {
        #[cfg(target_os = "macos")]
        {
            let mut child = Command::new("pbcopy")
                .stdin(Stdio::piped())
                .spawn()
                .map_err(|e| e.to_string())?;
            if let Some(mut stdin) = child.stdin.take() {
                stdin
                    .write_all(text.as_bytes())
                    .map_err(|e| e.to_string())?;
            }
            let st = child.wait().map_err(|e| e.to_string())?;
            return if st.success() {
                Ok(())
            } else {
                Err("pbcopy failed".into())
            };
        }
        #[cfg(target_os = "windows")]
        {
            let mut child = Command::new("powershell")
                .args([
                    "-NoProfile",
                    "-Command",
                    "[Console]::In.ReadToEnd() | Set-Clipboard",
                ])
                .stdin(Stdio::piped())
                .spawn()
                .map_err(|e| e.to_string())?;
            if let Some(mut stdin) = child.stdin.take() {
                stdin
                    .write_all(text.as_bytes())
                    .map_err(|e| e.to_string())?;
            }
            let st = child.wait().map_err(|e| e.to_string())?;
            return if st.success() {
                Ok(())
            } else {
                Err("Set-Clipboard failed".into())
            };
        }
        #[cfg(target_os = "linux")]
        {
            if let Ok(mut child) = Command::new("wl-copy").stdin(Stdio::piped()).spawn() {
                if let Some(mut stdin) = child.stdin.take() {
                    let _ = stdin.write_all(text.as_bytes());
                }
                if child.wait().map(|s| s.success()).unwrap_or(false) {
                    return Ok(());
                }
            }
            let mut child = Command::new("xclip")
                .args(["-i", "-selection", "clipboard"])
                .stdin(Stdio::piped())
                .spawn()
                .map_err(|e| e.to_string())?;
            if let Some(mut stdin) = child.stdin.take() {
                stdin
                    .write_all(text.as_bytes())
                    .map_err(|e| e.to_string())?;
            }
            let st = child.wait().map_err(|e| e.to_string())?;
            return if st.success() {
                Ok(())
            } else {
                Err("xclip failed".into())
            };
        }
        #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
        Err("unsupported OS".into())
    }
}

#[derive(Debug, Default, Clone)]
pub struct MemoryClipboard {
    content: Arc<Mutex<String>>,
}

impl ClipboardProvider for MemoryClipboard {
    fn read_text(&self) -> Result<String, String> {
        Ok(self.content.lock().expect("clip lock").clone())
    }

    fn write_text(&self, text: &str) -> Result<(), String> {
        *self.content.lock().expect("clip lock") = text.to_string();
        Ok(())
    }
}
