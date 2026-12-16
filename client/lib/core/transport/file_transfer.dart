import 'dart:convert';
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../protocol/identity_store.dart';

class FileChunkPacket {
  final Map<String, dynamic> message;
  final double progress;

  const FileChunkPacket({required this.message, required this.progress});
}

/// Builds protocol `file_transfer_header` + sequential `file_transfer_chunk` envelopes.
Future<(String transferId, List<FileChunkPacket> packets)>
    buildFileTransferPackets({
  required String filename,
  required Uint8List bytes,
  int chunkBytes = 32 * 1024,
}) async {
  final transferId = const Uuid().v4();
  final shaHex = await ClientIdentity.sha256Hex(bytes);

  final packets = <FileChunkPacket>[
    FileChunkPacket(
      progress: 0.0,
      message: {
        'type': 'file_transfer_header',
        'transfer_id': transferId,
        'filename': filename,
        'total_bytes': bytes.length,
        'sha256_hex': shaHex,
      },
    ),
  ];

  if (bytes.isEmpty) {
    packets.add(
      FileChunkPacket(
        progress: 1.0,
        message: {
          'type': 'file_transfer_chunk',
          'transfer_id': transferId,
          'offset': 0,
          'data_b64': '',
          'eof': true,
        },
      ),
    );
    return (transferId, packets);
  }

  var offset = 0;
  while (offset < bytes.length) {
    final end =
        (offset + chunkBytes) > bytes.length ? bytes.length : offset + chunkBytes;
    final slice = Uint8List.sublistView(bytes, offset, end);
    final eof = end >= bytes.length;
    packets.add(
      FileChunkPacket(
        progress: end / bytes.length,
        message: {
          'type': 'file_transfer_chunk',
          'transfer_id': transferId,
          'offset': offset,
          'data_b64': base64Encode(slice),
          'eof': eof,
        },
      ),
    );
    offset = end;
  }

  return (transferId, packets);
}
