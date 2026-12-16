use std::collections::HashMap;
use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};

use base64::{engine::general_purpose::STANDARD as B64, Engine};
use pd_protocol::auth::sha256_hex;
use sha2::{Digest, Sha256};
use uuid::Uuid;

struct PendingTransfer {
    final_path: PathBuf,
    temp_path: PathBuf,
    file: File,
    hasher: Sha256,
    expected_bytes: u64,
    received_bytes: u64,
    expected_sha256_hex: String,
}

pub struct FileTransferReceiver {
    inbox_dir: PathBuf,
    pending: HashMap<Uuid, PendingTransfer>,
}

impl FileTransferReceiver {
    pub fn new(inbox_dir: impl AsRef<Path>) -> Self {
        Self {
            inbox_dir: inbox_dir.as_ref().to_path_buf(),
            pending: HashMap::new(),
        }
    }

    pub fn default_inbox_dir() -> PathBuf {
        if let Some(profile) = std::env::var_os("USERPROFILE") {
            return PathBuf::from(profile).join("Downloads").join("PocketDesk");
        }
        if let Some(home) = std::env::var_os("HOME") {
            return PathBuf::from(home).join("Downloads").join("PocketDesk");
        }
        PathBuf::from("PocketDeskInbox")
    }

    pub fn begin_transfer(
        &mut self,
        transfer_id: Uuid,
        filename: &str,
        total_bytes: u64,
        sha256_hex_expected: &str,
    ) -> Result<(), String> {
        let safe_name = sanitize_filename(filename)
            .ok_or_else(|| format!("rejected unsafe filename: {filename}"))?;
        fs::create_dir_all(&self.inbox_dir).map_err(|e| e.to_string())?;

        let final_path = unique_target_path(&self.inbox_dir, &safe_name);
        let temp_path = self.inbox_dir.join(format!(".{transfer_id}.part"));
        let file = File::create(&temp_path).map_err(|e| e.to_string())?;

        self.pending.insert(
            transfer_id,
            PendingTransfer {
                final_path,
                temp_path,
                file,
                hasher: Sha256::new(),
                expected_bytes: total_bytes,
                received_bytes: 0,
                expected_sha256_hex: sha256_hex_expected.to_ascii_lowercase(),
            },
        );
        Ok(())
    }

    pub fn push_chunk(
        &mut self,
        transfer_id: Uuid,
        offset: u64,
        data_b64: &str,
        eof: bool,
    ) -> Result<Option<PathBuf>, String> {
        let entry = self
            .pending
            .get_mut(&transfer_id)
            .ok_or_else(|| format!("unknown transfer_id {transfer_id}"))?;

        if offset != entry.received_bytes {
            return Err(format!(
                "unexpected offset {offset} (expected {})",
                entry.received_bytes
            ));
        }

        let bytes = B64.decode(data_b64).map_err(|e| e.to_string())?;
        entry.file.write_all(&bytes).map_err(|e| e.to_string())?;
        entry.hasher.update(&bytes);
        entry.received_bytes += bytes.len() as u64;

        if !eof {
            return Ok(None);
        }

        let mut finished = self.pending.remove(&transfer_id).unwrap();
        finished.file.flush().map_err(|e| e.to_string())?;
        drop(finished.file);

        if finished.received_bytes != finished.expected_bytes {
            let _ = fs::remove_file(&finished.temp_path);
            return Err(format!(
                "byte count mismatch: got {} expected {}",
                finished.received_bytes, finished.expected_bytes
            ));
        }

        let actual_hash = finished
            .hasher
            .finalize()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>();
        if actual_hash != finished.expected_sha256_hex {
            let _ = fs::remove_file(&finished.temp_path);
            return Err("SHA-256 checksum mismatch".into());
        }

        fs::rename(&finished.temp_path, &finished.final_path).map_err(|e| e.to_string())?;
        let _ = sha256_hex;
        Ok(Some(finished.final_path))
    }
}

pub fn sanitize_filename(raw: &str) -> Option<String> {
    let file_only = Path::new(raw).file_name()?.to_str()?;
    let cleaned: String = file_only
        .chars()
        .filter(|c| !c.is_control() && !matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|'))
        .collect();
    let trimmed = cleaned.trim();
    if trimmed.is_empty() || trimmed == "." || trimmed == ".." {
        return None;
    }
    Some(trimmed.to_string())
}

fn unique_target_path(dir: &Path, safe_name: &str) -> PathBuf {
    let candidate = dir.join(safe_name);
    if !candidate.exists() {
        return candidate;
    }
    let stem = Path::new(safe_name)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("file");
    let ext = Path::new(safe_name).extension().and_then(|s| s.to_str());
    for idx in 1..1000 {
        let next_name = match ext {
            Some(e) => format!("{stem} ({idx}).{e}"),
            None => format!("{stem} ({idx})"),
        };
        let p = dir.join(next_name);
        if !p.exists() {
            return p;
        }
    }
    dir.join(format!("{}.bin", Uuid::new_v4()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sanitizes_traversal_and_verifies_sha256() {
        assert_eq!(sanitize_filename("../../etc/passwd").as_deref(), Some("passwd"));
        assert_eq!(sanitize_filename(".."), None);

        let dir = std::env::temp_dir().join(format!("pd_xfer_{}", Uuid::new_v4()));
        let mut rx = FileTransferReceiver::new(&dir);
        let id = Uuid::new_v4();
        let data = b"Hello PocketDesk File Drop!";
        let digest = sha256_hex(data);

        rx.begin_transfer(id, "notes.txt", data.len() as u64, &digest)
            .unwrap();
        assert!(rx
            .push_chunk(id, 0, &B64.encode(&data[..10]), false)
            .unwrap()
            .is_none());
        let saved = rx
            .push_chunk(id, 10, &B64.encode(&data[10..]), true)
            .unwrap()
            .unwrap();
        assert_eq!(fs::read(&saved).unwrap(), data);
        let _ = fs::remove_dir_all(&dir);
    }
}
