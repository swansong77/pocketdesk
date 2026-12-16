import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketdesk_client/core/discovery/tailscale_cli_reader.dart';
import 'package:pocketdesk_client/core/protocol/models.dart';
import 'package:pocketdesk_client/core/transport/file_transfer.dart';

void main() {
  group('TailscaleCliReader', () {
    test('parses tailscale status json', () {
      const sample = '''
      {
        "Self": {
          "HostName": "macbook",
          "DNSName": "macbook.tailnet.ts.net.",
          "TailscaleIPs": ["100.80.1.2"]
        },
        "Peer": {
          "node1": {
            "HostName": "win-desktop",
            "DNSName": "win-desktop.tailnet.ts.net.",
            "TailscaleIPs": ["100.80.1.10"],
            "Online": true
          }
        }
      }
      ''';
      final snap = TailscaleCliReader.parseStatusJson(sample);
      expect(snap.available, isTrue);
      expect(snap.selfIp, '100.80.1.2');
      expect(snap.peers.length, 1);
      expect(snap.peers.first.ipv4, '100.80.1.10');
      expect(snap.peers.first.online, isTrue);
    });
  });

  group('FileTransfer', () {
    test('splits payload into chunks with sha256 and eof', () async {
      final data = Uint8List.fromList(utf8.encode('A' * 100));
      final (id, packets) = await buildFileTransferPackets(
        filename: 'sample.txt',
        bytes: data,
        chunkBytes: 40,
      );
      expect(id, isNotEmpty);
      // 1 header + 3 chunks (40 + 40 + 20)
      expect(packets.length, 4);
      expect(packets.first.message['type'], 'file_transfer_header');
      expect(packets.first.message['total_bytes'], 100);
      expect(packets.last.message['type'], 'file_transfer_chunk');
      expect(packets.last.message['eof'], isTrue);
      expect(packets.last.progress, 1.0);
    });
  });

  group('PairedHost WoL proxy config', () {
    test('round-trips wol_proxy_host_id and broadcast_ip', () {
      const host = PairedHost(
        hostId: 'h1',
        name: 'Desktop',
        ed25519PubB64: 'pub',
        endpoints: HostEndpoints(
          lan: ['192.168.1.20:47989'],
          tailscaleIp: '100.64.0.20',
        ),
        macAddrs: ['AA:BB:CC:DD:EE:FF'],
      );
      final updated = host.copyWith(
        wolProxyHostId: 'pi-proxy',
        broadcastIp: '192.168.1.255',
      );
      final roundTrip = PairedHost.fromJson(updated.toJson());
      expect(roundTrip.wolProxyHostId, 'pi-proxy');
      expect(roundTrip.broadcastIp, '192.168.1.255');
    });
  });
}
