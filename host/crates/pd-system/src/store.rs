use std::collections::HashMap;
use std::fs;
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
            let raw = fs::read_to_string(&path)?;
            let stored: StoredIdentity = serde_json::from_str(&raw)?;
            return Ok(DeviceIdentity::from_stored(&stored)?);
        }
        let identity = DeviceIdentity::generate(default_name);
        let json = serde_json::to_string_pretty(&identity.to_stored())?;
        fs::write(&path, json)?;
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
        fs::write(self.dir.join("peers.json"), json)?;
        Ok(())
    }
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
        let _ = fs::remove_dir_all(&dir);
    }
}
