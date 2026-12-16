import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../protocol/identity_store.dart';
import '../protocol/models.dart';
import '../protocol/signaling_client.dart';
import 'file_transfer.dart';

class PocketDeskSession {
  final PairedHost host;
  final ConnectionPath connectionPath;
  final RTCVideoRenderer renderer = RTCVideoRenderer();

  RTCPeerConnection? _pc;
  RTCDataChannel? _inputUnreliable;
  RTCDataChannel? _inputReliable;
  RTCDataChannel? _control;
  RTCDataChannel? _fileChannel;
  SignalingClient? _signaling;
  StreamSubscription<Map<String, dynamic>>? _sigSub;

  final StreamController<List<MonitorInfo>> _monitorsCtrl =
      StreamController<List<MonitorInfo>>.broadcast();
  final StreamController<String> _activeMonitorCtrl =
      StreamController<String>.broadcast();
  final StreamController<String> _statusCtrl =
      StreamController<String>.broadcast();
  final StreamController<String> _clipboardCtrl =
      StreamController<String>.broadcast();
  final StreamController<Map<String, dynamic>> _fileAckCtrl =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<Map<String, dynamic>> _powerAckCtrl =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<List<Map<String, dynamic>>> _appsCtrl =
      StreamController<List<Map<String, dynamic>>>.broadcast();
  final StreamController<Map<String, dynamic>> _focusedAppCtrl =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<List<Map<String, dynamic>>> _appCommandsCtrl =
      StreamController<List<Map<String, dynamic>>>.broadcast();
  final StreamController<Map<String, dynamic>> _statsCtrl =
      StreamController<Map<String, dynamic>>.broadcast();

  Stream<List<MonitorInfo>> get monitorsStream => _monitorsCtrl.stream;
  Stream<String> get activeMonitorStream => _activeMonitorCtrl.stream;
  Stream<String> get statusStream => _statusCtrl.stream;
  Stream<String> get clipboardStream => _clipboardCtrl.stream;
  Stream<Map<String, dynamic>> get fileAckStream => _fileAckCtrl.stream;
  Stream<Map<String, dynamic>> get powerAckStream => _powerAckCtrl.stream;
  Stream<List<Map<String, dynamic>>> get appsListStream => _appsCtrl.stream;
  Stream<Map<String, dynamic>> get focusedAppStream => _focusedAppCtrl.stream;
  Stream<List<Map<String, dynamic>>> get appCommandsStream =>
      _appCommandsCtrl.stream;
  Stream<Map<String, dynamic>> get statsStream => _statsCtrl.stream;

  PocketDeskSession({
    required this.host,
    required this.connectionPath,
  });

  Future<void> connect({
    required String endpointHost,
    required int port,
    required ClientIdentity identity,
  }) async {
    await renderer.initialize();
    _statusCtrl.add('Authenticating...');

    final signaling = await SignalingClient.connect(endpointHost, port);
    _signaling = signaling;

    final (clientNonce, hostNonce) =
        await signaling.authenticate(host, identity);

    _statusCtrl.add('Starting WebRTC...');
    // Zero external STUN/TURN servers: pure device-to-device LAN + Tailscale.
    final pc = await createPeerConnection({
      'iceServers': <Map<String, dynamic>>[],
      'sdpSemantics': 'unified-plan',
    });
    _pc = pc;

    pc.onTrack = (RTCTrackEvent event) {
      if (event.track.kind == 'video' && event.streams.isNotEmpty) {
        renderer.srcObject = event.streams.first;
      }
    };

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      if (candidate.candidate != null) {
        signaling.send({
          'type': 'ice_candidate',
          'candidate': candidate.candidate,
          'sdp_mid': candidate.sdpMid,
          'sdp_mline_index': candidate.sdpMLineIndex,
        });
      }
    };

    // Unreliable/unordered channel prevents cursor jitter from stalling key-ups.
    _inputUnreliable = await pc.createDataChannel(
      'input_unreliable',
      RTCDataChannelInit()
        ..ordered = false
        ..maxRetransmits = 0,
    );
    _inputReliable = await pc.createDataChannel(
      'input_reliable',
      RTCDataChannelInit()..ordered = true,
    );
    _control = await pc.createDataChannel(
      'control',
      RTCDataChannelInit()..ordered = true,
    );
    _fileChannel = await pc.createDataChannel(
      'file',
      RTCDataChannelInit()..ordered = true,
    );

    _control?.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelOpen) {
        sendControl({'type': 'list_monitors'});
      }
    };
    _control?.onMessage = _handleControlDcMessage;
    _fileChannel?.onMessage = _handleControlDcMessage;

    await pc.addTransceiver(
      kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
      init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
    );
    await pc.addTransceiver(
      kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
      init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
    );

    final offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    final offerSdp = offer.sdp ?? '';
    final offerFp = _extractDtlsFingerprint(offerSdp) ?? '';
    final offerSig = await identity.signSdpEnvelope(
      clientNonce,
      hostNonce,
      offerFp,
      offerSdp,
    );

    _sigSub = signaling.messages.listen((msg) async {
      final type = msg['type'] as String?;
      if (type == 'sdp_answer') {
        final ansSdp = msg['sdp'] as String;
        final ansFp = msg['dtls_fingerprint'] as String;
        final ansSig = msg['signature'] as String;
        final expectedFp = _extractDtlsFingerprint(ansSdp) ?? '';
        if (expectedFp != ansFp) {
          _statusCtrl.add('DTLS fingerprint mismatch!');
          return;
        }
        // Verify host signature before accepting remote SDP.
        final sdpSigOk = await _verifySdpAnswer(
          host.ed25519PubB64,
          clientNonce,
          hostNonce,
          ansFp,
          ansSdp,
          ansSig,
        );
        if (!sdpSigOk) {
          _statusCtrl.add('Host SDP signature invalid!');
          return;
        }
        await pc.setRemoteDescription(RTCSessionDescription(ansSdp, 'answer'));
        _statusCtrl.add('Connected');
      } else if (type == 'ice_candidate') {
        await pc.addCandidate(
          RTCIceCandidate(
            msg['candidate'] as String,
            msg['sdp_mid'] as String?,
            msg['sdp_mline_index'] as int?,
          ),
        );
      }
    });

    await signaling.send({
      'type': 'sdp_offer',
      'sdp': offerSdp,
      'dtls_fingerprint': offerFp,
      'signature': offerSig,
    });
  }

  void sendInput(Map<String, dynamic> event) {
    final type = event['type'] as String?;
    final useUnreliable = type == 'pointer_move' || type == 'scroll';
    final channel = useUnreliable ? _inputUnreliable : _inputReliable;
    if (channel != null &&
        channel.state == RTCDataChannelState.RTCDataChannelOpen) {
      channel.send(RTCDataChannelMessage(jsonEncode(event)));
    }
  }

  void _handleControlDcMessage(RTCDataChannelMessage msg) {
    if (msg.isBinary) return;
    final data = jsonDecode(msg.text) as Map<String, dynamic>;
    switch (data['type']) {
      case 'monitors_list':
        final list = (data['monitors'] as List)
            .map((m) => MonitorInfo.fromJson(m as Map<String, dynamic>))
            .toList();
        _monitorsCtrl.add(list);
        _activeMonitorCtrl.add(data['active_id'] as String);
        break;
      case 'clipboard_sync':
        final text = data['text'] as String?;
        if (text != null) {
          _clipboardCtrl.add(text);
        }
        break;
      case 'file_transfer_ack':
        _fileAckCtrl.add(data);
        break;
      case 'power_ack':
        _powerAckCtrl.add(data);
        break;
      case 'apps_list':
        final list = (data['apps'] as List? ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        _appsCtrl.add(list);
        break;
      case 'focused_app_changed':
        _focusedAppCtrl.add(data);
        break;
      case 'app_commands_list':
        final cmds = (data['commands'] as List? ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        _appCommandsCtrl.add(cmds);
        break;
      case 'stats_report':
        _statsCtrl.add(data);
        break;
    }
  }

  void requestAppCommands(String executable) {
    sendControl({'type': 'get_app_commands', 'executable': executable});
  }

  void setAudioMute(bool muted) {
    sendControl({'type': 'set_audio_mute', 'muted': muted});
  }

  void sendBiometricUnlock(String password) {
    sendControl({'type': 'biometric_unlock', 'password': password});
  }

  void requestAppsList() {
    sendControl({'type': 'list_apps'});
  }

  void launchApp(String appIdOrCommand) {
    sendControl({'type': 'launch_app', 'app_id_or_command': appIdOrCommand});
  }

  void pushClipboard(String text) {
    sendControl({'type': 'clipboard_sync', 'text': text});
  }

  void pullClipboard() {
    sendControl({'type': 'clipboard_pull'});
  }

  void sendPowerCommand(PowerAction action, {required bool confirmed}) {
    sendControl({
      'type': 'power_command',
      'action': action.wireName,
      'confirmed': confirmed,
    });
  }

  Future<Map<String, dynamic>> sendFile(
    String filePath, {
    void Function(double progress)? onProgress,
  }) async {
    final chan = _fileChannel;
    if (chan == null || chan.state != RTCDataChannelState.RTCDataChannelOpen) {
      throw StateError('File DataChannel is not open');
    }
    final file = File(filePath);
    final bytes = await file.readAsBytes();
    final filename = file.uri.pathSegments.isNotEmpty
        ? file.uri.pathSegments.last
        : 'upload.bin';
    final (transferId, packets) = await buildFileTransferPackets(
      filename: filename,
      bytes: bytes,
    );

    final ackFuture = fileAckStream
        .firstWhere((ack) => ack['transfer_id'] == transferId)
        .timeout(const Duration(seconds: 30));

    for (final pkt in packets) {
      chan.send(RTCDataChannelMessage(jsonEncode(pkt.message)));
      onProgress?.call(pkt.progress);
      // Cooperative micro-yield so UI & SCTP flow stay smooth for larger drops.
      await Future<void>.delayed(Duration.zero);
    }

    return ackFuture;
  }

  void sendControl(Map<String, dynamic> msg) {
    if (_control != null &&
        _control!.state == RTCDataChannelState.RTCDataChannelOpen) {
      _control!.send(RTCDataChannelMessage(jsonEncode(msg)));
    }
  }

  Future<void> dispose() async {
    await _sigSub?.cancel();
    await _inputUnreliable?.close();
    await _inputReliable?.close();
    await _control?.close();
    await _fileChannel?.close();
    await _pc?.close();
    await _signaling?.close();
    await renderer.dispose();
    await _monitorsCtrl.close();
    await _activeMonitorCtrl.close();
    await _statusCtrl.close();
    await _clipboardCtrl.close();
    await _fileAckCtrl.close();
    await _powerAckCtrl.close();
    await _appsCtrl.close();
    await _focusedAppCtrl.close();
    await _appCommandsCtrl.close();
    await _statsCtrl.close();
  }

  static String? _extractDtlsFingerprint(String sdp) {
    for (final line in const LineSplitter().convert(sdp)) {
      if (line.startsWith('a=fingerprint:')) {
        return line.substring('a=fingerprint:'.length).trim();
      }
    }
    return null;
  }

  Future<bool> _verifySdpAnswer(
    String hostPubB64,
    String clientNonce,
    String hostNonce,
    String dtlsFp,
    String sdp,
    String sigB64,
  ) async {
    final sdpHashHex = await ClientIdentity.sha256Hex(utf8.encode(sdp));
    final transcript = utf8.encode(
      'PD-SDP-V1|$clientNonce|$hostNonce|$dtlsFp|$sdpHashHex',
    );
    return ClientIdentity.verifyEd25519(hostPubB64, transcript, sigB64);
  }
}
