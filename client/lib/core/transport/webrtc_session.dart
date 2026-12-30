import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../config/app_logger.dart';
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
  MediaStream? _remoteStream;
  Timer? _disconnectGraceTimer;

  String? _lastEndpointHost;
  int? _lastEndpointPort;
  ClientIdentity? _lastIdentity;
  bool _rendererInitialized = false;
  bool _disposed = false;
  bool _closingTransport = false;
  bool _reconnecting = false;
  Future<void>? _refreshInFlight;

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
  final StreamController<Map<String, dynamic>> _hostSpecialAckCtrl =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<List<Map<String, dynamic>>> _appsCtrl =
      StreamController<List<Map<String, dynamic>>>.broadcast();
  final StreamController<Map<String, dynamic>> _focusedAppCtrl =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<List<Map<String, dynamic>>> _appCommandsCtrl =
      StreamController<List<Map<String, dynamic>>>.broadcast();
  final StreamController<Map<String, dynamic>> _statsCtrl =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<String?> _hostVersionCtrl =
      StreamController<String?>.broadcast();
  String? _hostVersion;

  String? get hostVersion => _hostVersion;
  Stream<String?> get hostVersionStream => _hostVersionCtrl.stream;

  Stream<List<MonitorInfo>> get monitorsStream => _monitorsCtrl.stream;
  Stream<String> get activeMonitorStream => _activeMonitorCtrl.stream;
  Stream<String> get statusStream => _statusCtrl.stream;
  Stream<String> get clipboardStream => _clipboardCtrl.stream;
  Stream<Map<String, dynamic>> get fileAckStream => _fileAckCtrl.stream;
  Stream<Map<String, dynamic>> get powerAckStream => _powerAckCtrl.stream;
  Stream<Map<String, dynamic>> get hostSpecialAckStream =>
      _hostSpecialAckCtrl.stream;
  Stream<List<Map<String, dynamic>>> get appsListStream => _appsCtrl.stream;
  Stream<Map<String, dynamic>> get focusedAppStream => _focusedAppCtrl.stream;
  Stream<List<Map<String, dynamic>>> get appCommandsStream =>
      _appCommandsCtrl.stream;
  Stream<Map<String, dynamic>> get statsStream => _statsCtrl.stream;

  PocketDeskSession({
    required this.host,
    required this.connectionPath,
  });

  void _emitStatus(String status) {
    if (!_disposed && !_statusCtrl.isClosed) {
      _statusCtrl.add(status);
    }
  }

  Future<void> _closeTransport() async {
    _closingTransport = true;
    _disconnectGraceTimer?.cancel();
    _disconnectGraceTimer = null;
    try {
      await _sigSub?.cancel();
      _sigSub = null;
      await _inputUnreliable?.close();
      _inputUnreliable = null;
      await _inputReliable?.close();
      _inputReliable = null;
      await _control?.close();
      _control = null;
      await _fileChannel?.close();
      _fileChannel = null;
      await _pc?.close();
      _pc = null;
      await _signaling?.close();
      _signaling = null;
      _remoteStream = null;
    } finally {
      _closingTransport = false;
    }
  }

  Future<void> connect({
    required String endpointHost,
    required int port,
    required ClientIdentity identity,
  }) async {
    _lastEndpointHost = endpointHost;
    _lastEndpointPort = port;
    _lastIdentity = identity;
    if (!_rendererInitialized) {
      await renderer.initialize();
      _rendererInitialized = true;
    }
    await _closeTransport();
    if (_disposed) return;

    _emitStatus('Authenticating...');
    AppLogger.info(
      'session',
      'Connecting to ${host.name} at $endpointHost:$port (${connectionPath.name})',
    );

    final signaling = await SignalingClient.connect(endpointHost, port);
    _signaling = signaling;

    final (clientNonce, hostNonce) =
        await signaling.authenticate(host, identity);
    final authVersion = signaling.lastHostVersion;
    if (authVersion != null && authVersion.isNotEmpty) {
      _hostVersion = authVersion;
      if (!_disposed && !_hostVersionCtrl.isClosed) {
        _hostVersionCtrl.add(authVersion);
      }
    }
    AppLogger.info(
      'session',
      'Authenticated with ${host.name} (host_version=${authVersion ?? "unknown"})',
    );
    if (_disposed) {
      await _closeTransport();
      return;
    }

    _emitStatus('Starting WebRTC...');
    // Zero external STUN/TURN servers: pure device-to-device LAN + Tailscale.
    final pc = await createPeerConnection({
      'iceServers': <Map<String, dynamic>>[],
      'sdpSemantics': 'unified-plan',
    });
    _pc = pc;

    pc.onConnectionState = (state) {
      if (_disposed || _closingTransport) return;
      AppLogger.info('webrtc', 'PeerConnection state -> ${state.name}');
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _disconnectGraceTimer?.cancel();
          _emitStatus('Connected');
          requestKeyframe();
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          _emitStatus('Reconnecting...');
          _disconnectGraceTimer?.cancel();
          _disconnectGraceTimer = Timer(const Duration(milliseconds: 2200), () {
            if (!_disposed &&
                !_closingTransport &&
                _pc?.connectionState !=
                    RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
              unawaited(reconnect());
            }
          });
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
          _disconnectGraceTimer?.cancel();
          unawaited(reconnect());
          break;
        default:
          break;
      }
    };

    pc.onTrack = (RTCTrackEvent event) {
      if (event.track.kind == 'video' && event.streams.isNotEmpty) {
        _remoteStream = event.streams.first;
        renderer.srcObject = _remoteStream;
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
        requestKeyframe();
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
      case 'host_special_ack':
        final ok = data['ok'] == true;
        final msgText = data['message'] as String? ?? '';
        final cmd = data['command'] as String? ?? 'unknown';
        AppLogger.log(
          ok ? AppLogLevel.info : AppLogLevel.warn,
          'control',
          'host_special_ack ($cmd, ok=$ok): $msgText',
        );
        _hostSpecialAckCtrl.add(data);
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
        final ver = data['host_version'] as String?;
        if (ver != null && ver.isNotEmpty && ver != _hostVersion) {
          _hostVersion = ver;
          if (!_disposed && !_hostVersionCtrl.isClosed) {
            _hostVersionCtrl.add(ver);
          }
        }
        _statsCtrl.add(data);
        break;
    }
  }

  void requestKeyframe() {
    sendControl({'type': 'request_keyframe'});
  }

  void wakeDisplay() {
    sendControl({'type': 'wake_display'});
  }

  void sleepDisplay() {
    sendControl({'type': 'sleep_display'});
  }

  void setKeepAwake(bool enabled) {
    sendControl({'type': 'set_keep_awake', 'enabled': enabled});
  }

  DateTime? _lastStatsErrorLog;

  Future<int?> _readInboundVideoProgress() async {
    final pc = _pc;
    if (pc == null) return null;
    try {
      final reports = await pc.getStats();
      for (final report in reports) {
        if (report.type == 'inbound-rtp') {
          final values = report.values;
          final kind = (values['kind'] ?? values['mediaType']) as String?;
          if (kind == 'video') {
            final frames = (values['framesDecoded'] as num?)?.toInt() ?? 0;
            final bytes = (values['bytesReceived'] as num?)?.toInt() ?? 0;
            return frames + bytes;
          }
        }
      }
    } catch (e) {
      final now = DateTime.now();
      if (_lastStatsErrorLog == null ||
          now.difference(_lastStatsErrorLog!) > const Duration(seconds: 30)) {
        _lastStatsErrorLog = now;
        AppLogger.warn('webrtc', 'getStats() failed: $e');
      }
    }
    return null;
  }

  Future<void> reconnect() async {
    if (_disposed || _reconnecting) return;
    final hostEp = _lastEndpointHost;
    final port = _lastEndpointPort;
    final identity = _lastIdentity;
    if (hostEp == null || port == null || identity == null) return;

    _reconnecting = true;
    try {
      const delays = [
        Duration.zero,
        Duration(milliseconds: 800),
        Duration(milliseconds: 2000),
      ];
      for (var i = 0; i < delays.length; i++) {
        if (_disposed) return;
        if (delays[i] > Duration.zero) {
          await Future<void>.delayed(delays[i]);
          if (_disposed) return;
        }
        try {
          _emitStatus('Reconnecting...');
          await connect(endpointHost: hostEp, port: port, identity: identity);
          return;
        } catch (_) {
          if (i == delays.length - 1) {
            _emitStatus('Disconnected');
          }
        }
      }
    } finally {
      _reconnecting = false;
    }
  }

  Future<void> refreshOnResume({bool forceReconnect = false}) {
    final inFlight = _refreshInFlight;
    if (inFlight != null) return inFlight;
    final next = _doRefreshOnResume(forceReconnect: forceReconnect);
    _refreshInFlight = next;
    next.whenComplete(() {
      if (identical(_refreshInFlight, next)) {
        _refreshInFlight = null;
      }
    });
    return next;
  }

  Future<void> _doRefreshOnResume({required bool forceReconnect}) async {
    if (_disposed || _reconnecting) return;
    final pc = _pc;
    if (forceReconnect ||
        pc == null ||
        pc.connectionState !=
            RTCPeerConnectionState.RTCPeerConnectionStateConnected ||
        _control?.state != RTCDataChannelState.RTCDataChannelOpen) {
      await reconnect();
      return;
    }

    final before = await _readInboundVideoProgress();
    if (_remoteStream != null) {
      renderer.srcObject = _remoteStream;
    }
    requestKeyframe();

    try {
      final monitorProbe =
          monitorsStream.first.timeout(const Duration(milliseconds: 1500));
      sendControl({'type': 'list_monitors'});
      await monitorProbe;
    } catch (_) {
      await reconnect();
      return;
    }

    await Future<void>.delayed(const Duration(milliseconds: 450));
    if (_disposed) return;
    final after = await _readInboundVideoProgress();
    if (before != null && after != null && after <= before) {
      if (_remoteStream != null) {
        renderer.srcObject = _remoteStream;
      }
      requestKeyframe();
      await Future<void>.delayed(const Duration(milliseconds: 650));
      if (_disposed) return;
      final afterSecond = await _readInboundVideoProgress();
      if (afterSecond != null && afterSecond <= before) {
        await reconnect();
      }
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
    _disposed = true;
    await _closeTransport();
    await renderer.dispose();
    await _monitorsCtrl.close();
    await _activeMonitorCtrl.close();
    await _statusCtrl.close();
    await _clipboardCtrl.close();
    await _fileAckCtrl.close();
    await _powerAckCtrl.close();
    await _hostSpecialAckCtrl.close();
    await _appsCtrl.close();
    await _focusedAppCtrl.close();
    await _appCommandsCtrl.close();
    await _statsCtrl.close();
    await _hostVersionCtrl.close();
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
