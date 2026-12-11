import 'dart:async';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/env.dart';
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

/// Manages `RTCPeerConnection`, local/remote `RTCVideoRenderer`s, and
/// Supabase Realtime signaling for a 1-on-1 audio or video call.
class CallController extends ChangeNotifier {
  CallController({
    required this.repository,
    required this.currentUserId,
    required this.callType,
  }) : _isSpeakerOn = callType == 'video';

  final CallRepository repository;
  final String currentUserId;
  final String callType;

  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  final AudioPlayer _ringbackPlayer = AudioPlayer();
  Future<void>? _ringbackStartFuture;
  bool _ringbackUsingSpeaker = false;

  Map<String, dynamic> _buildRtcConfig() {
    final iceServers = <Map<String, dynamic>>[
      const {'urls': 'stun:stun.l.google.com:19302'},
      const {'urls': 'stun:stun1.l.google.com:19302'},
    ];

    final turnUrl = Env.turnUrl;
    if (turnUrl.isNotEmpty) {
      iceServers.add({
        'urls': turnUrl,
        if (Env.turnUsername.isNotEmpty) 'username': Env.turnUsername,
        if (Env.turnCredential.isNotEmpty) 'credential': Env.turnCredential,
      });
    }

    return {
      'iceServers': iceServers,
      'sdpSemantics': 'unified-plan',
      'iceCandidatePoolSize': 4,
    };
  }

  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  Future<MediaStream>? _remoteStreamFuture;
  String? _callId;

  StreamSubscription<CallSession?>? _callSub;
  StreamSubscription<List<CallIceCandidate>>? _iceSub;
  RealtimeChannel? _callUpdateChannel;
  Timer? _durationTimer;
  Timer? _ringTimeoutTimer;
  Timer? _disconnectFallbackTimer;

  final List<Map<String, dynamic>> _pendingLocalCandidates = [];
  final List<RTCIceCandidate> _pendingRemoteCandidates = [];
  final Set<String> _processedCandidateIds = {};

  bool _hasRemoteDescription = false;
  bool _settingRemoteDescription = false;
  bool _renderersInitialized = false;
  bool _disposed = false;
  bool _isEnding = false;

  CallPhase _phase = CallPhase.initializing;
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
      await Helper.setSpeakerphoneOn(true);
      _ringbackUsingSpeaker = true;
    } catch (_) {
      // Continue with ringback even if the platform cannot change routing.
    }

    if (!_shouldPlayRingback) return;
    try {
      await _ringbackPlayer.setReleaseMode(ReleaseMode.loop);
      if (!_shouldPlayRingback) return;
      await _ringbackPlayer.play(
        BytesSource(_buildRingbackTone(), mimeType: 'audio/wav'),
        volume: 0.45,
      );
    } catch (_) {
      // Ringback is best-effort and must not interrupt call signaling.
    }
  }

  Future<void> _stopRingback() async {
    final starting = _ringbackStartFuture;
    if (starting != null) await starting;
    try {
      await _ringbackPlayer.stop();
    } catch (_) {
      // The player can already be released while the call is closing.
    }
    if (_ringbackUsingSpeaker) {
      _ringbackUsingSpeaker = false;
      try {
        await Helper.setSpeakerphoneOn(_isSpeakerOn);
      } catch (_) {
        // Preserve call cleanup if the platform cannot change audio routing.
      }
    }
  }

  CallPhase get phase => _phase;
  bool get isVideo => callType == 'video';
  bool get isMuted => _isMuted;
  bool get isCameraOff => _isCameraOff;
  bool get isSpeakerOn => _isSpeakerOn;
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
              'width': {'ideal': 1280},
              'height': {'ideal': 720},
              'frameRate': {'ideal': 30},
            }
          : false,
    };

    _localStream = await navigator.mediaDevices.getUserMedia(mediaConstraints);
    if (_disposed || _isEnding) return;

    localRenderer.srcObject = _localStream;
    _hasLocalVideo = isVideo && _localStream!.getVideoTracks().isNotEmpty;
    _notify();

    await Helper.setSpeakerphoneOn(_isSpeakerOn);

    _peerConnection = await createPeerConnection(_buildRtcConfig());

    for (final track in _localStream!.getTracks()) {
      final sender = await _peerConnection!.addTrack(track, _localStream!);
      try {
        final params = sender.parameters;
        params.degradationPreference =
            RTCDegradationPreference.MAINTAIN_FRAMERATE;
        if (params.encodings != null && params.encodings!.isNotEmpty) {
          for (final enc in params.encodings!) {
            enc.maxBitrate = track.kind == 'video' ? 1500000 : 48000;
            if (track.kind == 'video') {
              enc.maxFramerate = 30;
            }
          }
          await sender.setParameters(params);
        }
      } catch (_) {
        // Ignore if platform sender does not support runtime parameter tuning.
      }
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
        repository.addIceCandidate(callId: id, candidate: map);
      }
    };

    _peerConnection!.onIceConnectionState = _handleIceConnectionState;
    _peerConnection!.onConnectionState = _handlePeerConnectionState;
  }

  void _handleIceConnectionState(RTCIceConnectionState state) {
    if (_disposed || _isEnding) return;
    switch (state) {
      case RTCIceConnectionState.RTCIceConnectionStateConnected:
      case RTCIceConnectionState.RTCIceConnectionStateCompleted:
        _cancelDisconnectFallback();
        if (_phase != CallPhase.connected) {
          _onCallConnected();
        }
      case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
        _scheduleDisconnectFallback();
      case RTCIceConnectionState.RTCIceConnectionStateFailed:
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
        _cancelDisconnectFallback();
        if (_phase != CallPhase.connected) {
          _onCallConnected();
        }
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        _scheduleDisconnectFallback();
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
      case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
        _cancelDisconnectFallback();
        endCall(status: 'ended');
      default:
        break;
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

  void _scheduleDisconnectFallback() {
    _disconnectFallbackTimer ??= Timer(const Duration(seconds: 8), () {
      if (!_disposed && !_isEnding) {
        endCall(status: 'ended');
      }
    });
  }

  void _cancelDisconnectFallback() {
    _disconnectFallbackTimer?.cancel();
    _disconnectFallbackTimer = null;
  }

  /// Caller flow: captures media, creates SDP offer, inserts `call_sessions`,
  /// and listens for remote answer and ICE candidates.
  Future<void> startOutgoingCall({
    required String circleId,
    required String calleeId,
  }) async {
    try {
      if (!await _ensurePermissions()) return;
      await _initMediaAndPeerConnection();
      if (_disposed) return;

      final offer = await _peerConnection!.createOffer();
      await _peerConnection!.setLocalDescription(offer);

      final session = await repository.createCall(
        circleId: circleId,
        calleeId: calleeId,
        callType: callType,
        offer: offer.toMap(),
      );
      if (_disposed) {
        await repository.updateCallStatus(callId: session.id, status: 'ended');
        return;
      }

      _callId = session.id;
      _phase = CallPhase.ringing;
      _notify();
      _startRingback();

      for (final queued in _pendingLocalCandidates) {
        await repository.addIceCandidate(callId: session.id, candidate: queued);
      }
      _pendingLocalCandidates.clear();

      _listenSignaling(session.id);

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
  /// and exchanges ICE candidates.
  Future<void> acceptIncomingCall(CallSession session) async {
    try {
      _callId = session.id;
      _phase = CallPhase.connecting;
      _notify();

      // Start signaling immediately so a caller hangup during media setup
      // is observed right away rather than missed.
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

      final answer = await _peerConnection!.createAnswer();
      await _peerConnection!.setLocalDescription(answer);
      if (_disposed || _isEnding) return;

      final answered = await repository.answerCall(
        callId: session.id,
        answer: answer.toMap(),
      );
      if (!answered) {
        final latest = await repository.getCallById(session.id);
        await _handleRemoteTerminalStatus(latest?.status ?? 'ended');
        return;
      }

      _onCallConnected();
    } catch (e) {
      if (!_isEnding) {
        _setError('Could not connect call: $e');
      }
    }
  }

  void _listenSignaling(String callId) {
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

    _callSub = repository.watchCall(callId).listen((session) async {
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
          _onCallConnected();
        } finally {
          _settingRemoteDescription = false;
        }
      }

      if (session.isTerminal) {
        await _handleRemoteTerminalStatus(session.status);
      }
    });

    _iceSub = repository.watchIceCandidates(callId).listen((candidates) async {
      if (_disposed || _isEnding) return;
      for (final row in candidates) {
        if (row.senderId == currentUserId) continue;
        if (!_processedCandidateIds.add(row.id)) continue;

        final c = row.candidate;
        final rtcCandidate = RTCIceCandidate(
          c['candidate'] as String?,
          c['sdpMid'] as String?,
          (c['sdpMLineIndex'] as num?)?.toInt(),
        );

        if (_hasRemoteDescription && _peerConnection != null) {
          await _peerConnection!.addCandidate(rtcCandidate);
        } else {
          _pendingRemoteCandidates.add(rtcCandidate);
        }
      }
    });
  }

  Future<void> _handleRemoteTerminalStatus(String status) async {
    if (_disposed || _isEnding) return;
    _isEnding = true;
    unawaited(_stopRingback());
    _cancelDisconnectFallback();
    _ringTimeoutTimer?.cancel();
    _durationTimer?.cancel();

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
      await _peerConnection!.addCandidate(candidate);
    }
  }

  void _onCallConnected() {
    if (_phase == CallPhase.connected) return;
    _ringTimeoutTimer?.cancel();
    _phase = CallPhase.connected;
    unawaited(_stopRingback());
    _durationTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_disposed && _phase == CallPhase.connected) {
        _durationSeconds++;
        _notify();
      }
    });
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
    await Helper.setSpeakerphoneOn(_isSpeakerOn);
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
    _cancelDisconnectFallback();
    _ringTimeoutTimer?.cancel();
    _durationTimer?.cancel();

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

  Future<void> _cleanupWebRtc() async {
    _cancelDisconnectFallback();
    await _callSub?.cancel();
    _callSub = null;
    await _iceSub?.cancel();
    _iceSub = null;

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

    if (_peerConnection != null) {
      await _peerConnection!.close();
      await _peerConnection!.dispose();
      _peerConnection = null;
    }
  }

  void _setError(String message) {
    unawaited(_stopRingback());
    _errorMessage = message;
    _phase = CallPhase.error;
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _ringTimeoutTimer?.cancel();
    _durationTimer?.cancel();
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
