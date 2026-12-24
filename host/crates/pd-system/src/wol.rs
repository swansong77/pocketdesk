use std::net::{SocketAddr, UdpSocket};

use anyhow::Result;
use pd_protocol::pairing::parse_mac_bytes;

/// Constructs the 102-byte Wake-on-LAN magic packet: 6×0xFF followed by 16×MAC.
pub fn build_magic_packet(mac: &str) -> Result<[u8; 102]> {
    let mac_bytes = parse_mac_bytes(mac)?;
    let mut packet = [0xFFu8; 102];
    for i in 0..16 {
        let offset = 6 + i * 6;
        packet[offset..offset + 6].copy_from_slice(&mac_bytes);
    }
    Ok(packet)
}

pub fn send_magic_packet(mac: &str, broadcast_ip: &str, port: u16) -> Result<()> {
    let packet = build_magic_packet(mac)?;
    let socket = UdpSocket::bind("0.0.0.0:0")?;
    socket.set_broadcast(true)?;
    let primary: SocketAddr = format!("{broadcast_ip}:{port}").parse()?;
    socket.send_to(&packet, primary)?;
    // Also send to global broadcast if caller specified a directed subnet broadcast
    // (helps when NIC/router quirks drop one form of UDP broadcast).
    let global: SocketAddr = format!("255.255.255.255:{port}").parse()?;
    if primary != global {
        let _ = socket.send_to(&packet, global);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn magic_packet_layout_is_valid() {
        let pkt = build_magic_packet("AA:BB:CC:DD:EE:FF").unwrap();
        assert_eq!(&pkt[0..6], &[0xFF; 6]);
        for i in 0..16 {
            assert_eq!(
                &pkt[6 + i * 6..12 + i * 6],
                &[0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
            );
        }
    }
}
