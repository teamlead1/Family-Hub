import 'dart:async';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' hide AndroidAudioMode;
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/env.dart';
import '../data/call_foreground_service.dart';
import '../data/call_repository.dart';
import '../data/callkit_service.dart';
import '../domain/call_session.dart';

enum CallPhase {
  initializing,
  ringing,
  connecting,
  connected,
  ended,
  declined,
  missed,
  error,
}

enum CallNetworkQuality {
  unknown,
  good,
  fair,
  poor,
  reconnecting,
}

enum _VideoQualityTier {
  high,
  medium,
  low,
}

/// Manages `RTCPeerConnection`, local/remote `RTCVideoRenderer`s,
/// Android audio/foreground lifecycle, adaptive bitrates, ICE restarts,
/// and hybrid Broadcast + Supabase Realtime signaling for 1-on-1 calls.
class CallController extends ChangeNotifier {
  CallController({
    required this.repository,
    required this.currentUserId,
    required this.callType,
    this.peerName = 'Family Member',
  }) : _isSpeakerOn = callType == 'video';

  final CallRepository repository;
  final String currentUserId;
  final String callType;
  final String peerName;

  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  final AudioPlayer _ringbackPlayer = AudioPlayer();
  Future<void>? _ringbackStartFuture;
  bool _ringbackPlaying = false;

  static const int _audioMaxBitrateBps = 48000;
  static const int _videoMinBitrateBps = 150000;
  static const int _videoHighMaxBitrateBps = 900000;
  static const int _videoMediumMaxBitrateBps = 480000;
  static const int _videoLowMaxBitrateBps = 280000;
  static const int _maxIceRestartAttempts = 3;
  static const Duration _iceRestartCooldown = Duration(milliseconds: 3500);

  /// Builds STUN + multi-transport TURN entries for `createPeerConnection`.
  static List<Map<String, dynamic>> buildIceServers({
    List<String>? turnUrls,
    String? turnUsername,
    String? turnCredential,
  }) {
    final iceServers = <Map<String, dynamic>>[
      const {'urls': 'stun:stun.l.google.com:19302'},
      const {'urls': 'stun:stun1.l.google.com:19302'},
      const {'urls': 'stun:stun.cloudflare.com:3478'},
    ];

    final resolvedTurns = (turnUrls ?? Env.turnUrls)
        .map((u) => u.trim())
        .where((u) => u.isNotEmpty)
        .toList(growable: false);

    if (resolvedTurns.isNotEmpty) {
      final user = (turnUsername ?? Env.turnUsername).trim();
      final cred = (turnCredential ?? Env.turnCredential).trim();
      iceServers.add({
        'urls': resolvedTurns.length == 1 ? resolvedTurns.first : resolvedTurns,
        if (user.isNotEmpty) 'username': user,
        if (cred.isNotEmpty) 'credential': cred,
      });
    }

    return iceServers;
  }

  /// Tunes Opus `a=fmtp` parameters in [sdp] for voice resilience (FEC + target
  /// speech bitrate) without duplicating existing parameters.
  static String tuneOpusSdp(String sdp) {
    final eol = sdp.contains('\r\n') ? '\r\n' : '\n';
    final lines = sdp.split(RegExp(r'\r?\n'));

    String? opusPt;
    int? opusRtpmapIdx;
    final opusRegex = RegExp(r'^a=rtpmap:(\d+)\s+opus/48000', caseSensitive: false);
    for (var i = 0; i < lines.length; i++) {
      final match = opusRegex.firstMatch(lines[i]);
      if (match != null) {
        opusPt = match.group(1);
        opusRtpmapIdx = i;
        break;
      }
    }

    if (opusPt == null || opusRtpmapIdx == null) return sdp;

    const desired = <String, String>{
      'useinbandfec': '1',
      'usedtx': '0',
      'stereo': '0',
      'maxaveragebitrate': '48000',
    };

    final fmtpPrefix = 'a=fmtp:$opusPt ';
    final fmtpIdx = lines.indexWhere((line) => line.startsWith(fmtpPrefix));
    if (fmtpIdx != -1) {
      final existing = lines[fmtpIdx].substring(fmtpPrefix.length).trim();
      final parts = existing.isEmpty
          ? <String>[]
          : existing
              .split(';')
              .map((p) => p.trim())
              .where((p) => p.isNotEmpty)
              .toList();

      final kvMap = <String, String>{};
      final orderedKeys = <String>[];
      for (final part in parts) {
        final eq = part.indexOf('=');
        if (eq > 0) {
          final k = part.substring(0, eq).trim().toLowerCase();
          final v = part.substring(eq + 1).trim();
          if (!kvMap.containsKey(k)) orderedKeys.add(k);
          kvMap[k] = v;
        } else {
          if (!kvMap.containsKey(part)) orderedKeys.add(part);
          kvMap[part] = '';
        }
      }

      for (final entry in desired.entries) {
        if (!kvMap.containsKey(entry.key)) {
          orderedKeys.add(entry.key);
        }
        kvMap[entry.key] = entry.value;
      }

      final rebuilt = orderedKeys
          .map((k) => kvMap[k]!.isEmpty ? k : '$k=${kvMap[k]}')
          .join(';');
      lines[fmtpIdx] = '$fmtpPrefix$rebuilt';
    } else {
      final injected =
          desired.entries.map((e) => '${e.key}=${e.value}').join(';');
      lines.insert(opusRtpmapIdx + 1, '$fmtpPrefix$injected');
    }

    return lines.join(eol);
  }

  /// Prioritizes hardware-friendly video codecs (`H264` -> `VP9` -> `VP8`)
  /// while retaining auxiliary codecs (`rtx`, `red`, `ulpfec`, `flexfec`).
  static List<RTCRtpCodecCapability> prioritizeVideoCodecs(
    List<RTCRtpCodecCapability> codecs,
  ) {
    int rankFor(RTCRtpCodecCapability c) {
      final mime = c.mimeType.toLowerCase();
      if (mime == 'video/h264') return 0;
      if (mime == 'video/vp9') return 1;
      if (mime == 'video/vp8') return 2;
      if (mime == 'video/av1') return 3;
      if (mime.contains('rtx') ||
          mime.contains('red') ||
          mime.contains('fec')) {
        return 5;
      }
      return 4;
    }

    final indexed = codecs.asMap().entries.toList()
      ..sort((a, b) {
        final cmp = rankFor(a.value).compareTo(rankFor(b.value));
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });
    return indexed.map((e) => e.value).toList(growable: false);
  }

  Map<String, dynamic> _buildRtcConfig() {
    return {
      'iceServers': buildIceServers(),
      'sdpSemantics': 'unified-plan',
      'iceCandidatePoolSize': 6,
      'bundlePolicy': 'max-bundle',
      'rtcpMuxPolicy': 'require',
    };
  }

  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  Future<MediaStream>? _remoteStreamFuture;
  RTCRtpSender? _videoSender;
  String? _callId;
  bool _isCaller = true;

  StreamSubscription<CallSession?>? _callSub;
  StreamSubscription<List<CallIceCandidate>>? _iceSub;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  RealtimeChannel? _callUpdateChannel;
  CallSignalChannel? _signalChannel;

  Timer? _durationTimer;
  Timer? _ringTimeoutTimer;
  Timer? _connectTimeoutTimer;
  Timer? _disconnectFallbackTimer;
  Timer? _iceRestartDelayTimer;
  Timer? _connectivityDebounceTimer;
  Timer? _statsTimer;

  final List<Map<String, dynamic>> _pendingLocalCandidates = [];
  final List<RTCIceCandidate> _pendingRemoteCandidates = [];
  final Set<String> _processedCandidateIds = {};
  final Set<String> _processedRawCandidates = {};

  bool _hasRemoteDescription = false;
  bool _settingRemoteDescription = false;
  bool _renderersInitialized = false;
  bool _disposed = false;
  bool _isEnding = false;
  bool _isReconnecting = false;
  bool _isRelayed = false;
  bool _isRestartingIce = false;
  bool _triedConnectRestart = false;
  int _iceRestartAttempts = 0;
  DateTime? _lastIceRestartAt;
  String? _lastConnectivitySignature;
  _VideoQualityTier _activeVideoTier = _VideoQualityTier.high;

  int _lastPacketsLost = 0;
  int _lastPacketsTotal = 0;

  CallPhase _phase = CallPhase.initializing;
  CallNetworkQuality _networkQuality = CallNetworkQuality.unknown;
  bool _isMuted = false;
  bool _isCameraOff = false;
  bool _isSpeakerOn;
  bool _hasLocalVideo = false;
  bool _hasRemoteVideo = false;
  int _durationSeconds = 0;
  String? _errorMessage;

  bool get _shouldPlayRingback =>
      !_disposed && !_isEnding && _phase == CallPhase.ringing;

  Uint8List _buildRingbackTone() {
    const sampleRate = 16000;
    const cycleSeconds = 6;
    const ringSeconds = 2;
    const sampleBytes = 2;
    final sampleCount = sampleRate * cycleSeconds;
    final wav = Uint8List(44 + sampleCount * sampleBytes);
    final header = ByteData.sublistView(wav);

    void writeAscii(int offset, String value) {
      for (var i = 0; i < value.length; i++) {
        header.setUint8(offset + i, value.codeUnitAt(i));
      }
    }

    writeAscii(0, 'RIFF');
    header.setUint32(4, wav.length - 8, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, 1, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, sampleRate * sampleBytes, Endian.little);
    header.setUint16(32, sampleBytes, Endian.little);
    header.setUint16(34, 16, Endian.little);
    writeAscii(36, 'data');
    header.setUint32(40, sampleCount * sampleBytes, Endian.little);

    for (var i = 0; i < sampleCount; i++) {
      final seconds = i / sampleRate;
      var sample = 0.0;
      if (seconds < ringSeconds) {
        final fade = math
            .min(
              1.0,
              math.min(seconds / 0.025, (ringSeconds - seconds) / 0.025),
            )
            .toDouble();
        sample =
            (math.sin(2 * math.pi * 440 * seconds) +
                math.sin(2 * math.pi * 480 * seconds)) *
            0.18 *
            fade;
      }
      final pcm = (sample.clamp(-1.0, 1.0) * 32767).round();
      header.setInt16(44 + i * sampleBytes, pcm, Endian.little);
    }

    return wav;
  }

  void _startRingback() {
    if (!_shouldPlayRingback || _ringbackStartFuture != null) return;
    _ringbackStartFuture = _playRingback();
  }

  Future<void> _playRingback() async {
    try {
      await _ringbackPlayer.setAudioContext(
        AudioContext(
          android: AudioContextAndroid(
            isSpeakerphoneOn: isVideo,
            audioMode: AndroidAudioMode.inCommunication,
            contentType: AndroidContentType.sonification,
            usageType: AndroidUsageType.voiceCommunicationSignalling,
            audioFocus: AndroidAudioFocus.gainTransientMayDuck,
          ),
          iOS: AudioContextIOS(
            category: AVAudioSessionCategory.playAndRecord,
            options: {
              AVAudioSessionOptions.allowBluetooth,
              if (isVideo) AVAudioSessionOptions.defaultToSpeaker,
            },
          ),
        ),
      );
      if (!_shouldPlayRingback) return;
      await _ringbackPlayer.setReleaseMode(ReleaseMode.loop);
      if (!_shouldPlayRingback) return;
      _ringbackPlaying = true;
      await _ringbackPlayer.play(
        BytesSource(_buildRingbackTone(), mimeType: 'audio/wav'),
        volume: 0.45,
      );
    } catch (_) {
      _ringbackPlaying = false;
      // Ringback is best-effort and must not interrupt call signaling.
    }
  }

  Future<void> _stopRingback() async {
    final starting = _ringbackStartFuture;
    if (starting != null) {
      try {
        await starting;
      } catch (_) {}
    }
    if (_ringbackPlaying) {
      _ringbackPlaying = false;
      try {
        await _ringbackPlayer.stop();
      } catch (_) {
        // The player can already be released while the call is closing.
      }
    }
    if (!_disposed && !_isEnding) {
      await _applyAudioRouting();
    }
  }

  Future<void> _configureCommunicationAudio() async {
    if (!kIsWeb && WebRTC.platformIsAndroid) {
      try {
        await Helper.setAndroidAudioConfiguration(
          AndroidAudioConfiguration.communication,
        );
      } catch (_) {}
    }
  }

  Future<void> _applyAudioRouting() async {
    if (kIsWeb) return;
    try {
      if (_isSpeakerOn) {
        await Helper.setSpeakerphoneOnButPreferBluetooth();
      } else {
        await Helper.setSpeakerphoneOn(false);
      }
    } catch (_) {
      try {
        await Helper.setSpeakerphoneOn(_isSpeakerOn);
      } catch (_) {}
    }
  }

  CallPhase get phase => _phase;
  bool get isVideo => callType == 'video';
  bool get isMuted => _isMuted;
  bool get isCameraOff => _isCameraOff;
  bool get isSpeakerOn => _isSpeakerOn;
  bool get isReconnecting => _isReconnecting;
  bool get isRelayed => _isRelayed;
  CallNetworkQuality get networkQuality => _networkQuality;
  bool get renderersReady => _renderersInitialized;
  bool get hasLocalVideo => _hasLocalVideo;
  bool get hasRemoteVideo => _hasRemoteVideo;
  int get durationSeconds => _durationSeconds;
  String? get errorMessage => _errorMessage;

  String get formattedDuration {
    final mins = (_durationSeconds ~/ 60).toString().padLeft(2, '0');
    final secs = (_durationSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  Future<bool> _ensurePermissions() async {
    final micStatus = await Permission.microphone.request();
    if (!micStatus.isGranted) {
      _setError('Microphone permission is required for calls.');
      return false;
    }

    if (isVideo) {
      final camStatus = await Permission.camera.request();
      if (!camStatus.isGranted) {
        _setError('Camera permission is required for video calls.');
        return false;
      }
    }
    return true;
  }

  Future<void> _initMediaAndPeerConnection() async {
    await _configureCommunicationAudio();

    if (!_renderersInitialized) {
      await localRenderer.initialize();
      await remoteRenderer.initialize();
      _renderersInitialized = true;
      _notify();
    }

    final mediaConstraints = <String, dynamic>{
      'audio': <String, dynamic>{
        'echoCancellation': true,
        'noiseSuppression': true,
        'autoGainControl': true,
        'googEchoCancellation': true,
        'googNoiseSuppression': true,
        'googAutoGainControl': true,
        'googHighpassFilter': true,
      },
      'video': isVideo
          ? <String, dynamic>{
              'facingMode': 'user',
              'width': {'ideal': 960},
              'height': {'ideal': 540},
              'frameRate': {'ideal': 24, 'max': 30},
            }
          : false,
    };

    _localStream = await navigator.mediaDevices.getUserMedia(mediaConstraints);
    if (_disposed || _isEnding) return;

    localRenderer.srcObject = _localStream;
    _hasLocalVideo = isVideo && _localStream!.getVideoTracks().isNotEmpty;
    _notify();

    await _applyAudioRouting();
    await CallForegroundServiceBridge.start(
      peerName: peerName,
      isVideo: isVideo,
      statusText: isVideo ? 'Video call active' : 'Audio call active',
    );
    if (isVideo) {
      await CallForegroundServiceBridge.setKeepScreenOn(true);
    }

    _peerConnection = await createPeerConnection(_buildRtcConfig());

    for (final track in _localStream!.getTracks()) {
      final sender = await _peerConnection!.addTrack(track, _localStream!);
      if (track.kind == 'video') {
        _videoSender = sender;
      }
      await _configureSenderParameters(sender, kind: track.kind ?? 'audio');
    }

    if (isVideo) {
      await _configureVideoCodecPreferences();
    }

    _peerConnection!.onTrack = (RTCTrackEvent event) async {
      if (_disposed) return;
      if (event.streams.isNotEmpty) {
        remoteRenderer.srcObject = event.streams.first;
      } else {
        final remoteStream = await _getOrCreateRemoteStream();
        if (_disposed) return;
        await remoteStream.addTrack(event.track);
        remoteRenderer.srcObject = remoteStream;
      }
      if (event.track.kind == 'video') {
        _hasRemoteVideo = true;
      }
      _notify();
    };

    _peerConnection!.onIceCandidate = (RTCIceCandidate candidate) {
      if (_disposed || candidate.candidate == null) return;
      final map = candidate.toMap();
      final id = _callId;
      if (id == null) {
        _pendingLocalCandidates.add(map);
      } else {
        unawaited(_sendLocalIceCandidate(id, map));
      }
    };

    _peerConnection!.onIceConnectionState = _handleIceConnectionState;
    _peerConnection!.onConnectionState = _handlePeerConnectionState;
  }

  Future<void> _configureSenderParameters(
    RTCRtpSender sender, {
    required String kind,
    _VideoQualityTier tier = _VideoQualityTier.high,
  }) async {
    try {
      final params = sender.parameters;
      if (kind == 'video') {
        params.degradationPreference = RTCDegradationPreference.BALANCED;
      }
      if (params.encodings != null && params.encodings!.isNotEmpty) {
        for (final enc in params.encodings!) {
          if (kind == 'audio') {
            enc.maxBitrate = _audioMaxBitrateBps;
            enc.priority = RTCPriorityType.high;
            enc.networkPriority = RTCPriorityType.high;
          } else {
            enc.priority = RTCPriorityType.medium;
            enc.minBitrate = _videoMinBitrateBps;
            enc.maxBitrate = switch (tier) {
              _VideoQualityTier.high => _videoHighMaxBitrateBps,
              _VideoQualityTier.medium => _videoMediumMaxBitrateBps,
              _VideoQualityTier.low => _videoLowMaxBitrateBps,
            };
            enc.maxFramerate = switch (tier) {
              _VideoQualityTier.high => 24,
              _VideoQualityTier.medium => 20,
              _VideoQualityTier.low => 15,
            };
          }
        }
        await sender.setParameters(params);
      }
    } catch (_) {
      // Ignore if platform sender does not support runtime parameter tuning.
    }
  }

  Future<void> _configureVideoCodecPreferences() async {
    final pc = _peerConnection;
    if (pc == null) return;
    try {
      final caps = await getRtpSenderCapabilities('video');
      final codecs = caps.codecs;
      if (codecs == null || codecs.isEmpty) return;

      final sorted = prioritizeVideoCodecs(codecs);
      final transceivers = await pc.getTransceivers();
      for (final transceiver in transceivers) {
        final trackKind = transceiver.sender.track?.kind;
        if (trackKind == 'video') {
          await transceiver.setCodecPreferences(sorted);
        }
      }
    } catch (_) {
      // Codec preference tuning is best-effort per device/WebRTC build.
    }
  }

  Future<void> _sendLocalIceCandidate(
    String callId,
    Map<String, dynamic> candidateMap,
  ) async {
    unawaited(_signalChannel?.send('ice', {'candidate': candidateMap}));
    try {
      await repository.addIceCandidate(callId: callId, candidate: candidateMap);
    } catch (_) {
      // Broadcast delivers immediately even if fallback DB write fails.
    }
  }

  void _handleIceConnectionState(RTCIceConnectionState state) {
    if (_disposed || _isEnding) return;
    switch (state) {
      case RTCIceConnectionState.RTCIceConnectionStateConnected:
      case RTCIceConnectionState.RTCIceConnectionStateCompleted:
        _onIceConnectivityRestored();
      case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
        _onIceConnectivityInterrupted(isFailure: false);
      case RTCIceConnectionState.RTCIceConnectionStateFailed:
        _onIceConnectivityInterrupted(isFailure: true);
      case RTCIceConnectionState.RTCIceConnectionStateClosed:
        _cancelDisconnectFallback();
        endCall(status: 'ended');
      default:
        break;
    }
  }

  void _handlePeerConnectionState(RTCPeerConnectionState state) {
    if (_disposed || _isEnding) return;
    switch (state) {
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        _onIceConnectivityRestored();
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        _onIceConnectivityInterrupted(isFailure: false);
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        _onIceConnectivityInterrupted(isFailure: true);
      case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
        _cancelDisconnectFallback();
        endCall(status: 'ended');
      default:
        break;
    }
  }

  void _onIceConnectivityRestored() {
    _connectTimeoutTimer?.cancel();
    _connectTimeoutTimer = null;
    _cancelDisconnectFallback();
    _iceRestartDelayTimer?.cancel();
    _iceRestartDelayTimer = null;
    _iceRestartAttempts = 0;
    _triedConnectRestart = false;

    final wasReconnecting = _isReconnecting;
    _isReconnecting = false;
    if (_networkQuality == CallNetworkQuality.reconnecting) {
      _networkQuality = CallNetworkQuality.good;
    }

    if (_phase != CallPhase.connected) {
      _onCallConnected();
    } else if (wasReconnecting) {
      unawaited(
        CallForegroundServiceBridge.update(
          peerName: peerName,
          isVideo: isVideo,
          statusText: isVideo ? 'Video call active' : 'Audio call active',
        ),
      );
      _notify();
    }
  }

  void _onIceConnectivityInterrupted({required bool isFailure}) {
    if (_disposed || _isEnding) return;
    if (_phase != CallPhase.connected && _phase != CallPhase.connecting) {
      return;
    }

    if (!_isReconnecting && _phase == CallPhase.connected) {
      _isReconnecting = true;
      _networkQuality = CallNetworkQuality.reconnecting;
      unawaited(
        CallForegroundServiceBridge.update(
          peerName: peerName,
          isVideo: isVideo,
          statusText: 'Reconnecting call...',
        ),
      );
      _notify();
    }

    _scheduleDisconnectFallback();

    if (_iceRestartAttempts >= _maxIceRestartAttempts) {
      if (isFailure) {
        _cancelDisconnectFallback();
        _setError('Connection lost. Please try calling again.');
      }
      return;
    }

    _iceRestartDelayTimer?.cancel();
    // Caller restarts quickly; callee waits briefly to avoid SDP glare.
    final delay = _isCaller
        ? (isFailure ? Duration.zero : const Duration(milliseconds: 500))
        : const Duration(milliseconds: 1800);

    _iceRestartDelayTimer = Timer(delay, () {
      if (!_disposed && !_isEnding) {
        unawaited(_attemptIceRestart(force: isFailure));
      }
    });
  }

  Future<void> _attemptIceRestart({bool force = false}) async {
    final pc = _peerConnection;
    final signal = _signalChannel;
    if (_disposed ||
        _isEnding ||
        pc == null ||
        signal == null ||
        !_hasRemoteDescription ||
        _isRestartingIce) {
      return;
    }

    if (_iceRestartAttempts >= _maxIceRestartAttempts) return;

    final now = DateTime.now();
    if (!force &&
        _lastIceRestartAt != null &&
        now.difference(_lastIceRestartAt!) < _iceRestartCooldown) {
      return;
    }

    if (pc.signalingState != RTCSignalingState.RTCSignalingStateStable) {
      return;
    }

    _isRestartingIce = true;
    _iceRestartAttempts++;
    _lastIceRestartAt = now;

    try {
      await pc.restartIce();
      final offer = await pc.createOffer({'iceRestart': true});
      final tuned = RTCSessionDescription(
        tuneOpusSdp(offer.sdp ?? ''),
        offer.type,
      );
      await pc.setLocalDescription(tuned);
      await signal.send('renegotiate_offer', {
        'sdp': tuned.sdp,
        'type': tuned.type,
      });
    } catch (_) {
      // Recovery fallback timer will retry or close cleanly.
    } finally {
      _isRestartingIce = false;
    }
  }

  Future<MediaStream> _getOrCreateRemoteStream() async {
    final existing = _remoteStream;
    if (existing != null) return existing;
    final stream =
        await (_remoteStreamFuture ??= createLocalMediaStream('remote'));
    _remoteStream = stream;
    return stream;
  }

  void _startConnectTimeout() {
    _connectTimeoutTimer?.cancel();
    _connectTimeoutTimer = Timer(const Duration(seconds: 20), () async {
      if (_disposed || _isEnding || _phase != CallPhase.connecting) return;
      if (!_triedConnectRestart && _hasRemoteDescription) {
        _triedConnectRestart = true;
        _isReconnecting = true;
        _networkQuality = CallNetworkQuality.reconnecting;
        _notify();
        await _attemptIceRestart(force: true);
        _connectTimeoutTimer = Timer(const Duration(seconds: 12), () {
          if (!_disposed && _phase == CallPhase.connecting) {
            _setError(
              'Could not establish media connection. Check your network or TURN relay.',
            );
          }
        });
      } else {
        _setError(
          'Could not establish media connection. Check your network or TURN relay.',
        );
      }
    });
  }

  void _scheduleDisconnectFallback() {
    _disconnectFallbackTimer ??= Timer(const Duration(seconds: 22), () {
      if (!_disposed && !_isEnding) {
        _setError('Call disconnected due to unstable network.');
      }
    });
  }

  void _cancelDisconnectFallback() {
    _disconnectFallbackTimer?.cancel();
    _disconnectFallbackTimer = null;
  }

  void _startConnectivityMonitor() {
    _connectivitySub?.cancel();
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      if (_disposed || _isEnding) return;
      final active = results
          .where((r) => r != ConnectivityResult.none)
          .map((r) => r.name)
          .toList()
        ..sort();
      final signature = active.join(',');

      if (_lastConnectivitySignature == null) {
        _lastConnectivitySignature = signature;
        return;
      }
      if (signature.isEmpty || signature == _lastConnectivitySignature) {
        if (signature.isEmpty) {
          _lastConnectivitySignature = '';
        }
        return;
      }

      _lastConnectivitySignature = signature;
      if (_phase == CallPhase.connected || _phase == CallPhase.connecting) {
        _connectivityDebounceTimer?.cancel();
        _connectivityDebounceTimer = Timer(const Duration(milliseconds: 600), () {
          if (_disposed || _isEnding || !_hasRemoteDescription) return;
          _isReconnecting = true;
          _networkQuality = CallNetworkQuality.reconnecting;
          _notify();
          unawaited(_attemptIceRestart(force: true));
        });
      }
    });
  }

  void _startStatsMonitor() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      unawaited(_pollConnectionStats());
    });
  }

  Future<void> _pollConnectionStats() async {
    final pc = _peerConnection;
    if (_disposed || _isEnding || pc == null || _phase != CallPhase.connected) {
      return;
    }

    try {
      final reports = await pc.getStats();
      final candidateTypes = <String, String>{};
      Map<dynamic, dynamic>? activePair;
      int packetsLost = 0;
      int packetsTotal = 0;

      for (final r in reports) {
        final values = r.values;
        final type = (values['type'] ?? r.type).toString();
        if (type == 'local-candidate' || type == 'remote-candidate') {
          final candType = values['candidateType']?.toString();
          if (candType != null) {
            candidateTypes[r.id] = candType;
          }
        } else if (type == 'candidate-pair') {
          final nominated = values['nominated'] == true;
          final state = values['state']?.toString();
          if (nominated || state == 'succeeded') {
            activePair = values;
          }
        } else if (type == 'outbound-rtp' || type == 'remote-inbound-rtp') {
          final lost = (values['packetsLost'] as num?)?.toInt();
          final sent = (values['packetsSent'] as num?)?.toInt();
          if (lost != null && lost >= 0) packetsLost += lost;
          if (sent != null && sent >= 0) packetsTotal += sent;
        } else if (type == 'inbound-rtp') {
          final lost = (values['packetsLost'] as num?)?.toInt();
          final recv = (values['packetsReceived'] as num?)?.toInt();
          if (lost != null && lost >= 0) packetsLost += lost;
          if (recv != null && recv >= 0) packetsTotal += recv;
        }
      }

      var relayed = _isRelayed;
      double? rttMs;
      if (activePair != null) {
        final localId = activePair['localCandidateId']?.toString();
        final remoteId = activePair['remoteCandidateId']?.toString();
        final localType = localId != null ? candidateTypes[localId] : null;
        final remoteType = remoteId != null ? candidateTypes[remoteId] : null;
        relayed = localType == 'relay' || remoteType == 'relay';

        final rttSec = (activePair['currentRoundTripTime'] as num?)?.toDouble();
        if (rttSec != null && rttSec >= 0) {
          rttMs = rttSec * 1000.0;
        }
      }

      final deltaLost = math.max(0, packetsLost - _lastPacketsLost);
      final deltaTotal = math.max(0, packetsTotal - _lastPacketsTotal);
      _lastPacketsLost = packetsLost;
      _lastPacketsTotal = packetsTotal;

      final denom = deltaLost + deltaTotal;
      final lossRatio = denom >= 10 ? deltaLost / denom : 0.0;

      final CallNetworkQuality nextQuality;
      if (_isReconnecting) {
        nextQuality = CallNetworkQuality.reconnecting;
      } else if (lossRatio > 0.05 || (rttMs != null && rttMs > 400)) {
        nextQuality = CallNetworkQuality.poor;
      } else if (relayed || lossRatio > 0.015 || (rttMs != null && rttMs > 180)) {
        nextQuality = CallNetworkQuality.fair;
      } else {
        nextQuality = CallNetworkQuality.good;
      }

      final _VideoQualityTier targetTier;
      if (nextQuality == CallNetworkQuality.poor) {
        targetTier = _VideoQualityTier.low;
      } else if (relayed || nextQuality == CallNetworkQuality.fair) {
        targetTier = _VideoQualityTier.medium;
      } else {
        targetTier = _VideoQualityTier.high;
      }

      if (isVideo && _videoSender != null && targetTier != _activeVideoTier) {
        _activeVideoTier = targetTier;
        await _configureSenderParameters(
          _videoSender!,
          kind: 'video',
          tier: targetTier,
        );
      }

      if (relayed != _isRelayed || nextQuality != _networkQuality) {
        _isRelayed = relayed;
        _networkQuality = nextQuality;
        _notify();
      }
    } catch (_) {
      // Stats polling is best-effort.
    }
  }

  /// Caller flow: captures media, creates SDP offer, inserts `call_sessions`,
  /// and listens for remote answer, ICE candidates, and renegotiation.
  Future<void> startOutgoingCall({
    required String circleId,
    required String calleeId,
  }) async {
    _isCaller = true;
    try {
      if (!await _ensurePermissions()) return;
      await _initMediaAndPeerConnection();
      if (_disposed) return;

      final rawOffer = await _peerConnection!.createOffer();
      final tunedOffer = RTCSessionDescription(
        tuneOpusSdp(rawOffer.sdp ?? ''),
        rawOffer.type,
      );
      await _peerConnection!.setLocalDescription(tunedOffer);

      final session = await repository.createCall(
        circleId: circleId,
        calleeId: calleeId,
        callType: callType,
        offer: tunedOffer.toMap(),
      );
      if (_disposed) {
        await repository.updateCallStatus(callId: session.id, status: 'ended');
        return;
      }

      _callId = session.id;
      _phase = CallPhase.ringing;
      _notify();
      _startRingback();

      _listenSignaling(session.id);

      for (final queued in _pendingLocalCandidates) {
        await _sendLocalIceCandidate(session.id, queued);
      }
      _pendingLocalCandidates.clear();

      _ringTimeoutTimer = Timer(const Duration(seconds: 45), () {
        if (!_disposed && _phase == CallPhase.ringing) {
          endCall(status: 'missed');
        }
      });
    } catch (e) {
      _setError('Could not start call: $e');
    }
  }

  /// Callee flow: captures media, sets remote offer, sends SDP answer,
  /// and exchanges ICE candidates and renegotiation.
  Future<void> acceptIncomingCall(CallSession session) async {
    _isCaller = false;
    try {
      _callId = session.id;
      _phase = CallPhase.connecting;
      _notify();

      _listenSignaling(session.id);

      if (!await _ensurePermissions()) {
        await repository.updateCallStatus(
          callId: session.id,
          status: 'declined',
        );
        return;
      }
      if (_disposed || _isEnding) return;

      await _initMediaAndPeerConnection();
      if (_disposed || _isEnding) return;

      final offerMap = session.offer;
      if (offerMap == null) {
        _setError('Invalid call offer.');
        return;
      }

      await _peerConnection!.setRemoteDescription(
        RTCSessionDescription(
          offerMap['sdp'] as String?,
          offerMap['type'] as String?,
        ),
      );
      _hasRemoteDescription = true;
      await _flushRemoteCandidates();
      if (_disposed || _isEnding) return;

      final rawAnswer = await _peerConnection!.createAnswer();
      final tunedAnswer = RTCSessionDescription(
        tuneOpusSdp(rawAnswer.sdp ?? ''),
        rawAnswer.type,
      );
      await _peerConnection!.setLocalDescription(tunedAnswer);
      if (_disposed || _isEnding) return;

      final answered = await repository.answerCall(
        callId: session.id,
        answer: tunedAnswer.toMap(),
      );
      if (!answered) {
        final latest = await repository.getCallById(session.id);
        await _handleRemoteTerminalStatus(latest?.status ?? 'ended');
        return;
      }

      for (final queued in _pendingLocalCandidates) {
        await _sendLocalIceCandidate(session.id, queued);
      }
      _pendingLocalCandidates.clear();

      _startConnectTimeout();
      _startConnectivityMonitor();
    } catch (e) {
      if (!_isEnding) {
        _setError('Could not connect call: $e');
      }
    }
  }

  void _listenSignaling(String callId) {
    _signalChannel = repository.subscribeToCallBroadcast(
      callId: callId,
      currentUserId: currentUserId,
      onIceCandidate: (c) {
        unawaited(_addRemoteCandidateMap(c));
      },
      onRenegotiateOffer: (payload) {
        unawaited(_handleRenegotiateOffer(payload));
      },
      onRenegotiateAnswer: (payload) {
        unawaited(_handleRenegotiateAnswer(payload));
      },
      onHangup: (status) {
        unawaited(_handleRemoteTerminalStatus(status));
      },
    );

    _callUpdateChannel = repository.subscribeToCallUpdates(
      callId,
      (newRecord) {
        if (_disposed) return;
        final status = (newRecord['status'] as String?)?.trim() ?? '';
        if (status == 'ended' || status == 'declined' || status == 'missed') {
          _handleRemoteTerminalStatus(status);
        }
      },
    );

    _callSub = repository.watchCall(callId).listen(
      (session) async {
        if (_disposed || session == null) return;

        if (session.answer != null &&
            !_hasRemoteDescription &&
            !_settingRemoteDescription) {
          _settingRemoteDescription = true;
          try {
            final ans = session.answer!;
            await _peerConnection?.setRemoteDescription(
              RTCSessionDescription(
                ans['sdp'] as String?,
                ans['type'] as String?,
              ),
            );
            _hasRemoteDescription = true;
            await _flushRemoteCandidates();
            if (!_disposed && !_isEnding && _phase != CallPhase.connected) {
              _phase = CallPhase.connecting;
              unawaited(_stopRingback());
              _startConnectTimeout();
              _startConnectivityMonitor();
              _notify();
            }
          } finally {
            _settingRemoteDescription = false;
          }
        }

        if (session.isTerminal) {
          await _handleRemoteTerminalStatus(session.status);
        }
      },
      onError: (_) {
        // Broadcast channel and update subscription continue keeping call alive.
      },
    );

    _iceSub = repository.watchIceCandidates(callId).listen(
      (candidates) async {
        if (_disposed || _isEnding) return;
        for (final row in candidates) {
          if (row.senderId == currentUserId) continue;
          if (!_processedCandidateIds.add(row.id)) continue;
          await _addRemoteCandidateMap(row.candidate);
        }
      },
      onError: (_) {
        // Broadcast channel continues delivering ICE candidates.
      },
    );
  }

  Future<void> _addRemoteCandidateMap(Map<String, dynamic> c) async {
    if (_disposed || _isEnding) return;
    final raw = c['candidate'] as String?;
    final sdpMid = c['sdpMid'] as String?;
    final sdpMLineIndex = (c['sdpMLineIndex'] as num?)?.toInt();
    if (raw == null || raw.isEmpty) return;

    final dedupeKey = '$sdpMid|$sdpMLineIndex|$raw';
    if (!_processedRawCandidates.add(dedupeKey)) return;

    final rtcCandidate = RTCIceCandidate(raw, sdpMid, sdpMLineIndex);
    if (_hasRemoteDescription && _peerConnection != null) {
      try {
        await _peerConnection!.addCandidate(rtcCandidate);
      } catch (_) {}
    } else {
      _pendingRemoteCandidates.add(rtcCandidate);
    }
  }

  Future<void> _handleRenegotiateOffer(Map<String, dynamic> payload) async {
    final pc = _peerConnection;
    final signal = _signalChannel;
    if (_disposed || _isEnding || pc == null || signal == null) return;

    final sdp = payload['sdp'] as String?;
    final type = payload['type'] as String?;
    if (sdp == null || type == null) return;

    // Polite peer (callee) yields on glare; impolite peer (caller) ignores colliding offer.
    if (pc.signalingState != RTCSignalingState.RTCSignalingStateStable) {
      if (_isCaller) return;
      try {
        await pc.setLocalDescription(RTCSessionDescription('', 'rollback'));
      } catch (_) {
        return;
      }
    }

    try {
      await pc.setRemoteDescription(RTCSessionDescription(sdp, type));
      _hasRemoteDescription = true;
      await _flushRemoteCandidates();
      final rawAnswer = await pc.createAnswer();
      final tunedAnswer = RTCSessionDescription(
        tuneOpusSdp(rawAnswer.sdp ?? ''),
        rawAnswer.type,
      );
      await pc.setLocalDescription(tunedAnswer);
      await signal.send('renegotiate_answer', {
        'sdp': tunedAnswer.sdp,
        'type': tunedAnswer.type,
      });
    } catch (_) {}
  }

  Future<void> _handleRenegotiateAnswer(Map<String, dynamic> payload) async {
    final pc = _peerConnection;
    if (_disposed || _isEnding || pc == null) return;

    final sdp = payload['sdp'] as String?;
    final type = payload['type'] as String?;
    if (sdp == null || type == null) return;

    try {
      await pc.setRemoteDescription(RTCSessionDescription(sdp, type));
      _hasRemoteDescription = true;
      await _flushRemoteCandidates();
    } catch (_) {}
  }

  Future<void> _handleRemoteTerminalStatus(String status) async {
    if (_disposed || _isEnding) return;
    _isEnding = true;
    unawaited(_stopRingback());
    _cancelAllTimers();

    final id = _callId;
    if (id != null) {
      await endCallKitById(id);
    }

    _phase = switch (status) {
      'declined' => CallPhase.declined,
      'missed' => CallPhase.missed,
      _ => CallPhase.ended,
    };
    _notify();
    await _cleanupWebRtc();
  }

  Future<void> _flushRemoteCandidates() async {
    if (_peerConnection == null || _pendingRemoteCandidates.isEmpty) return;
    final queued = List<RTCIceCandidate>.from(_pendingRemoteCandidates);
    _pendingRemoteCandidates.clear();
    for (final candidate in queued) {
      try {
        await _peerConnection!.addCandidate(candidate);
      } catch (_) {}
    }
  }

  void _onCallConnected() {
    if (_phase == CallPhase.connected) return;
    _ringTimeoutTimer?.cancel();
    _connectTimeoutTimer?.cancel();
    _phase = CallPhase.connected;
    _isReconnecting = false;
    if (_networkQuality == CallNetworkQuality.unknown ||
        _networkQuality == CallNetworkQuality.reconnecting) {
      _networkQuality = CallNetworkQuality.good;
    }
    unawaited(_stopRingback());
    _durationTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_disposed && _phase == CallPhase.connected) {
        _durationSeconds++;
        _notify();
      }
    });
    _startStatsMonitor();
    unawaited(
      CallForegroundServiceBridge.update(
        peerName: peerName,
        isVideo: isVideo,
        statusText: isVideo ? 'Video call active' : 'Audio call active',
      ),
    );
    _notify();
  }

  void toggleMute() {
    if (_localStream == null) return;
    _isMuted = !_isMuted;
    for (final track in _localStream!.getAudioTracks()) {
      track.enabled = !_isMuted;
    }
    _notify();
  }

  void toggleCamera() {
    if (_localStream == null || !isVideo) return;
    _isCameraOff = !_isCameraOff;
    for (final track in _localStream!.getVideoTracks()) {
      track.enabled = !_isCameraOff;
    }
    _notify();
  }

  Future<void> toggleSpeaker() async {
    _isSpeakerOn = !_isSpeakerOn;
    await _applyAudioRouting();
    _notify();
  }

  Future<void> switchCamera() async {
    if (_localStream == null || !isVideo) return;
    final videoTracks = _localStream!.getVideoTracks();
    if (videoTracks.isEmpty) return;
    await Helper.switchCamera(videoTracks.first);
  }

  Future<void> endCall({String status = 'ended'}) async {
    if (_isEnding) return;
    _isEnding = true;
    await _stopRingback();
    _cancelAllTimers();

    unawaited(_signalChannel?.send('hangup', {'status': status}));

    final id = _callId;
    if (id != null) {
      await endCallKitById(id);
      if (_phase != CallPhase.declined && _phase != CallPhase.missed) {
        try {
          await repository.updateCallStatus(callId: id, status: status);
        } catch (_) {
          // Best-effort status update on hangup.
        }
      }
    }

    _phase = switch (status) {
      'declined' => CallPhase.declined,
      'missed' => CallPhase.missed,
      _ => CallPhase.ended,
    };
    _notify();
    await _cleanupWebRtc();
  }

  void _cancelAllTimers() {
    _cancelDisconnectFallback();
    _ringTimeoutTimer?.cancel();
    _ringTimeoutTimer = null;
    _connectTimeoutTimer?.cancel();
    _connectTimeoutTimer = null;
    _iceRestartDelayTimer?.cancel();
    _iceRestartDelayTimer = null;
    _connectivityDebounceTimer?.cancel();
    _connectivityDebounceTimer = null;
    _statsTimer?.cancel();
    _statsTimer = null;
    _durationTimer?.cancel();
    _durationTimer = null;
  }

  Future<void> _cleanupWebRtc() async {
    _cancelAllTimers();
    await _connectivitySub?.cancel();
    _connectivitySub = null;
    await _callSub?.cancel();
    _callSub = null;
    await _iceSub?.cancel();
    _iceSub = null;

    final signalChannel = _signalChannel?.channel;
    _signalChannel = null;
    if (signalChannel != null) {
      try {
        await repository.removeChannel(signalChannel);
      } catch (_) {}
    }

    final channel = _callUpdateChannel;
    _callUpdateChannel = null;
    if (channel != null) {
      try {
        await repository.removeChannel(channel);
      } catch (_) {}
    }

    if (_localStream != null) {
      for (final track in _localStream!.getTracks()) {
        await track.stop();
      }
      await _localStream!.dispose();
      _localStream = null;
    }

    _remoteStreamFuture = null;
    if (_remoteStream != null) {
      await _remoteStream!.dispose();
      _remoteStream = null;
    }

    _videoSender = null;
    if (_peerConnection != null) {
      await _peerConnection!.close();
      await _peerConnection!.dispose();
      _peerConnection = null;
    }

    if (!kIsWeb && WebRTC.platformIsAndroid) {
      try {
        await Helper.clearAndroidCommunicationDevice();
      } catch (_) {}
    }
    await CallForegroundServiceBridge.setKeepScreenOn(false);
    await CallForegroundServiceBridge.stop();
  }

  void _setError(String message) {
    unawaited(_stopRingback());
    _cancelAllTimers();
    _errorMessage = message;
    _phase = CallPhase.error;
    _notify();
    unawaited(_cleanupWebRtc());
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelAllTimers();
    unawaited(_stopRingback().whenComplete(_ringbackPlayer.dispose));
    _cleanupWebRtc().whenComplete(() {
      if (_renderersInitialized) {
        localRenderer.srcObject = null;
        remoteRenderer.srcObject = null;
        localRenderer.dispose();
        remoteRenderer.dispose();
      }
    });
    super.dispose();
  }
}
