use anyhow::Result;
use mdns_sd::{ServiceDaemon, ServiceInfo};
use uuid::Uuid;

pub const MDNS_SERVICE_TYPE: &str = "_pocketdesk._tcp.local.";

pub struct MdnsAdvertiser {
    daemon: ServiceDaemon,
    fullname: String,
}

impl MdnsAdvertiser {
    pub fn start(
        port: u16,
        host_id: Uuid,
        name: &str,
        pub_key_b64: &str,
        os: &str,
    ) -> Result<Self> {
        let daemon = ServiceDaemon::new()?;
        let hostname = format!("pocketdesk-{}.local.", &host_id.to_string()[..8]);
        let properties = [
            ("host_id", host_id.to_string()),
            ("name", name.to_string()),
            ("pub", pub_key_b64.to_string()),
            ("os", os.to_string()),
        ];

        let service = ServiceInfo::new(
            MDNS_SERVICE_TYPE,
            name,
            &hostname,
            "",
            port,
            &properties[..],
        )?
        .enable_addr_auto();

        let fullname = service.get_fullname().to_string();
        daemon.register(service)?;
        Ok(Self { daemon, fullname })
    }

    pub fn stop(self) {
        let _ = self.daemon.unregister(&self.fullname);
        let _ = self.daemon.shutdown();
    }
}
