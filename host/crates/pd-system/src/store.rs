use std::collections::HashMap;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use anyhow::Result;
use pd_protocol::auth::StoredIdentity;
use pd_protocol::{DeviceIdentity, PeerRecord};
use uuid::Uuid;

#[derive(Clone)]
pub struct PeerStore {
    dir: PathBuf,
    peers: Arc<Mutex<HashMap<Uuid, PeerRecord>>>,
}

impl PeerStore {
    pub fn open(dir: impl AsRef<Path>) -> Result<Self> {
        let dir = dir.as_ref().to_path_buf();
        fs::create_dir_all(&dir)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&dir, fs::Permissions::from_mode(0o700));
        }
        let peers_path = dir.join("peers.json");
        let peers_map = if peers_path.exists() {
            let raw = fs::read_to_string(&peers_path)?;
            let list: Vec<PeerRecord> = serde_json::from_str(&raw).unwrap_or_default();
            list.into_iter().map(|p| (p.device_id, p)).collect()
        } else {
            HashMap::new()
        };
        Ok(Self {
            dir,
            peers: Arc::new(Mutex::new(peers_map)),
        })
    }

    pub fn default_data_dir() -> PathBuf {
        if let Some(appdata) = std::env::var_os("APPDATA") {
            return PathBuf::from(appdata).join("PocketDesk");
        }
        if let Some(home) = std::env::var_os("HOME") {
            return PathBuf::from(home).join(".pocketdesk");
        }
        PathBuf::from(".pocketdesk")
    }

    pub fn load_or_create_identity(&self, default_name: &str) -> Result<DeviceIdentity> {
        let path = self.dir.join("identity.json");
        if path.exists() {
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
            }
            let raw = fs::read_to_string(&path)?;
            let stored: StoredIdentity = serde_json::from_str(&raw)?;
            return Ok(DeviceIdentity::from_stored(&stored)?);
        }
        let identity = DeviceIdentity::generate(default_name);
        let json = serde_json::to_string_pretty(&identity.to_stored())?;
        write_private_atomic(&path, &json)?;
        Ok(identity)
    }

    pub fn upsert_peer(&self, peer: PeerRecord) -> Result<()> {
        let mut guard = self.peers.lock().expect("peer lock");
        guard.insert(peer.device_id, peer);
        self.persist_locked(&guard)
    }

    pub fn get_peer(&self, id: &Uuid) -> Option<PeerRecord> {
        self.peers.lock().expect("peer lock").get(id).cloned()
    }

    pub fn list_peers(&self) -> Vec<PeerRecord> {
        self.peers
            .lock()
            .expect("peer lock")
            .values()
            .cloned()
            .collect()
    }

    pub fn remove_peer(&self, id: &Uuid) -> Result<bool> {
        let mut guard = self.peers.lock().expect("peer lock");
        let removed = guard.remove(id).is_some();
        if removed {
            self.persist_locked(&guard)?;
        }
        Ok(removed)
    }

    fn persist_locked(&self, map: &HashMap<Uuid, PeerRecord>) -> Result<()> {
        let list: Vec<&PeerRecord> = map.values().collect();
        let json = serde_json::to_string_pretty(&list)?;
        write_private_atomic(&self.dir.join("peers.json"), &json)?;
        Ok(())
    }
}

/// Writes `contents` to `path` atomically via a same-directory temp file,
/// restricting permissions to owner-only (`0600`) on Unix before rename.
fn write_private_atomic(path: &Path, contents: &str) -> Result<()> {
    let file_name = path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("store");
    let tmp = path.with_file_name(format!(".{file_name}.{}.tmp", Uuid::new_v4()));
    let result = (|| -> Result<()> {
        let mut opts = fs::OpenOptions::new();
        opts.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        let mut file = opts.open(&tmp)?;
        file.write_all(contents.as_bytes())?;
        file.sync_all()?;
        drop(file);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600))?;
        }
        fs::rename(&tmp, path)?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(&tmp);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn peer_store_persists_identity_and_peers() {
        let dir = std::env::temp_dir().join(format!("pd_store_test_{}", Uuid::new_v4()));
        let store = PeerStore::open(&dir).unwrap();
        let id1 = store.load_or_create_identity("TestHost").unwrap();
        let id2 = store.load_or_create_identity("Ignored").unwrap();
        assert_eq!(id1.device_id, id2.device_id);
        assert_eq!(id1.public_key_b64(), id2.public_key_b64());

        let peer = PeerRecord {
            device_id: Uuid::new_v4(),
            name: "AndroidPhone".into(),
            ed25519_pub_b64: "abc".into(),
            mac_addrs: vec![],
            lan_addrs: vec![],
            tailscale_ip: None,
            magic_dns: None,
            paired_at_unix: 100,
        };
        store.upsert_peer(peer.clone()).unwrap();
        let reopened = PeerStore::open(&dir).unwrap();
        assert_eq!(reopened.get_peer(&peer.device_id), Some(peer));

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let dir_mode = fs::metadata(&dir).unwrap().permissions().mode() & 0o777;
            let id_mode = fs::metadata(dir.join("identity.json"))
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            let peers_mode = fs::metadata(dir.join("peers.json"))
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(dir_mode, 0o700, "store dir should be 0700");
            assert_eq!(id_mode, 0o600, "identity.json should be 0600");
            assert_eq!(peers_mode, 0o600, "peers.json should be 0600");
        }

        let _ = fs::remove_dir_all(&dir);
    }
}
