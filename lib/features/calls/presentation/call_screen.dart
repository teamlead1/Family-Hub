import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../../core/widgets/user_avatar.dart';
import '../../auth/presentation/auth_providers.dart';
import '../domain/call_session.dart';
import 'call_controller.dart';
import 'call_providers.dart';

/// Active 1-on-1 Audio or Video call screen (handles both caller & callee).
class CallScreen extends ConsumerStatefulWidget {
  const CallScreen({
    super.key,
    required this.circleId,
    required this.peerUserId,
    required this.peerName,
    this.peerAvatarUrl,
    required this.callType,
    this.incomingSession,
  });

  final String circleId;
  final String peerUserId;
  final String peerName;
  final String? peerAvatarUrl;
  final String callType; // 'audio' | 'video'
  final CallSession? incomingSession;

  @override
  ConsumerState<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends ConsumerState<CallScreen>
    with SingleTickerProviderStateMixin {
  CallController? _controller;
  late final AnimationController _pulseController;
  late final StateController<bool> _callOpenNotifier;
  bool _isClosing = false;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);

    _callOpenNotifier = ref.read(isCallScreenOpenProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _callOpenNotifier.state = true;
    });

    final currentUserId = ref.read(currentUserProvider)?.id ?? '';
    final controller = CallController(
      repository: ref.read(callRepositoryProvider),
      currentUserId: currentUserId,
      callType: widget.callType,
      peerName: widget.peerName,
    );
    _controller = controller;
    controller.addListener(_onControllerChanged);

    if (widget.incomingSession != null) {
      controller.acceptIncomingCall(widget.incomingSession!);
    } else {
      controller.startOutgoingCall(
        circleId: widget.circleId,
        calleeId: widget.peerUserId,
      );
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    setState(() {});

    final phase = _controller?.phase;
    if (!_isClosing &&
        (phase == CallPhase.ended ||
            phase == CallPhase.declined ||
            phase == CallPhase.missed ||
            phase == CallPhase.error)) {
      _isClosing = true;
      final message = switch (phase) {
        CallPhase.declined => '${widget.peerName} declined the call',
        CallPhase.missed => 'No answer from ${widget.peerName}',
        CallPhase.error =>
          _controller?.errorMessage ?? 'Call disconnected',
        _ => 'Call ended',
      };

      Future<void>.delayed(const Duration(milliseconds: 500), () {
        if (!mounted) return;
        final messenger = ScaffoldMessenger.maybeOf(context);
        final navigator = Navigator.of(context);
        if (navigator.canPop()) {
          navigator.pop();
        }
        messenger?.showSnackBar(SnackBar(content: Text(message)));
      });
    }
  }

  @override
  void dispose() {
    _callOpenNotifier.state = false;
    _pulseController.dispose();
    _controller?.removeListener(_onControllerChanged);
    _controller?.dispose();
    super.dispose();
  }

  String _statusLabel(CallController c) {
    if (c.isReconnecting && c.phase == CallPhase.connected) {
      return '${c.formattedDuration} · Reconnecting...';
    }
    return switch (c.phase) {
      CallPhase.initializing => 'Starting...',
      CallPhase.ringing => 'Ringing...',
      CallPhase.connecting => 'Connecting...',
      CallPhase.connected => c.formattedDuration,
      CallPhase.declined => 'Declined',
      CallPhase.missed => 'No answer',
      CallPhase.ended => 'Call ended',
      CallPhase.error => 'Call failed',
    };
  }

  Widget? _buildNetworkBadge(CallController c) {
    if (c.isReconnecting) {
      return _NetworkStatusPill(
        icon: Icons.sync_rounded,
        label: 'Reconnecting',
        color: const Color(0xFFF59E0B),
      );
    }
    if (c.phase == CallPhase.connected &&
        c.networkQuality == CallNetworkQuality.poor) {
      return _NetworkStatusPill(
        icon: Icons.signal_cellular_alt_1_bar_rounded,
        label: 'Weak network',
        color: const Color(0xFFF59E0B),
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    if (c == null) return const SizedBox.shrink();

    final isVideo = c.isVideo;

    return PopScope(
      canPop: _isClosing,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _isClosing) return;
        setState(() => _isClosing = true);
        await c.endCall();
        if (context.mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0B1316),
        body: isVideo ? _buildVideoCallUi(context, c) : _buildAudioCallUi(context, c),
      ),
    );
  }

  Widget _buildVideoCallUi(BuildContext context, CallController c) {
    final theme = Theme.of(context);
    final showRemoteVideo = c.renderersReady && c.hasRemoteVideo;
    final showLocalPreview =
        !c.isCameraOff && c.renderersReady && c.hasLocalVideo;

    return Stack(
      fit: StackFit.expand,
      children: [
        if (showRemoteVideo)
          RTCVideoView(
            c.remoteRenderer,
            key: ValueKey('remote_${c.remoteRenderer.textureId}'),
            objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
          )
        else
          _buildDarkAudioBackdrop(context, c),

        if (showLocalPreview)
          Positioned(
            top: MediaQuery.paddingOf(context).top + 68,
            right: 16,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: Container(
                width: 112,
                height: 160,
                decoration: BoxDecoration(
                  color: const Color(0xFF162024),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.25),
                    width: 1.5,
                  ),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: RTCVideoView(
                  c.localRenderer,
                  key: ValueKey('local_${c.localRenderer.textureId}'),
                  mirror: true,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                ),
              ),
            ),
          ),

        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.42),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                children: [
                  UserAvatar(
                    displayName: widget.peerName,
                    avatarUrl: widget.peerAvatarUrl,
                    seed: widget.peerUserId,
                    radius: 18,
                    enableViewer: false,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.peerName,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          _statusLabel(c),
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: Colors.white.withValues(alpha: 0.8),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_buildNetworkBadge(c) case final badge?) ...[
                    const SizedBox(width: 8),
                    badge,
                  ],
                ],
              ),
            ),
          ),
        ),

        Positioned(
          left: 16,
          right: 16,
          bottom: 24,
          child: SafeArea(
            top: false,
            child: _buildControlBar(context, c, isVideo: true),
          ),
        ),
      ],
    );
  }

  Widget _buildAudioCallUi(BuildContext context, CallController c) {
    return Stack(
      fit: StackFit.expand,
      children: [
        _buildDarkAudioBackdrop(context, c),
        Positioned(
          left: 16,
          right: 16,
          bottom: 28,
          child: SafeArea(
            top: false,
            child: _buildControlBar(context, c, isVideo: false),
          ),
        ),
      ],
    );
  }

  Widget _buildDarkAudioBackdrop(BuildContext context, CallController c) {
    final theme = Theme.of(context);
    final isRinging =
        c.phase == CallPhase.ringing || c.phase == CallPhase.connecting;

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF0F171A), Color(0xFF132A2D), Color(0xFF0B1316)],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 70),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedBuilder(
                animation: _pulseController,
                builder: (context, child) {
                  final scale =
                      isRinging ? 1.0 + (_pulseController.value * 0.1) : 1.0;
                  return Transform.scale(
                    scale: scale,
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFF5EEAD4).withValues(
                            alpha: isRinging
                                ? (0.25 + _pulseController.value * 0.35)
                                : 0.2,
                          ),
                          width: 3,
                        ),
                      ),
                      child: child,
                    ),
                  );
                },
                child: UserAvatar(
                  displayName: widget.peerName,
                  avatarUrl: widget.peerAvatarUrl,
                  seed: widget.peerUserId,
                  radius: 56,
                  enableViewer: false,
                ),
              ),
              const SizedBox(height: 24),
              Text(
                widget.peerName,
                style: theme.textTheme.headlineSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _statusLabel(c),
                style: theme.textTheme.titleMedium?.copyWith(
                  color: Colors.white.withValues(alpha: 0.78),
                ),
              ),
              if (_buildNetworkBadge(c) case final badge?) ...[
                const SizedBox(height: 12),
                badge,
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildControlBar(
    BuildContext context,
    CallController c, {
    required bool isVideo,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(32),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _CallControlButton(
            icon: c.isMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
            label: c.isMuted ? 'Unmute' : 'Mute',
            isActive: c.isMuted,
            onTap: () {
              HapticFeedback.selectionClick();
              c.toggleMute();
            },
          ),
          if (isVideo) ...[
            _CallControlButton(
              icon: c.isCameraOff
                  ? Icons.videocam_off_rounded
                  : Icons.videocam_rounded,
              label: c.isCameraOff ? 'Cam Off' : 'Camera',
              isActive: c.isCameraOff,
              onTap: () {
                HapticFeedback.selectionClick();
                c.toggleCamera();
              },
            ),
            _CallControlButton(
              icon: Icons.cameraswitch_rounded,
              label: 'Flip',
              onTap: () {
                HapticFeedback.selectionClick();
                c.switchCamera();
              },
            ),
          ],
          _CallControlButton(
            icon: c.isSpeakerOn
                ? Icons.volume_up_rounded
                : Icons.hearing_rounded,
            label: 'Speaker',
            isActive: c.isSpeakerOn,
            onTap: () {
              HapticFeedback.selectionClick();
              c.toggleSpeaker();
            },
          ),
          _CallControlButton(
            icon: Icons.call_end_rounded,
            label: 'End',
            backgroundColor: const Color(0xFFDC2626),
            onTap: () async {
              HapticFeedback.heavyImpact();
              if (_isClosing) return;
              setState(() => _isClosing = true);
              await c.endCall();
              if (context.mounted && Navigator.of(context).canPop()) {
                Navigator.of(context).pop();
              }
            },
          ),
        ],
      ),
    );
  }
}

class _CallControlButton extends StatelessWidget {
  const _CallControlButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isActive = false,
    this.backgroundColor,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isActive;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final bg = backgroundColor ??
        (isActive
            ? Colors.white.withValues(alpha: 0.92)
            : Colors.white.withValues(alpha: 0.16));
    final fg = (backgroundColor == null && isActive)
        ? const Color(0xFF0F171A)
        : Colors.white;

    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              color: bg,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: fg, size: 24),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: Colors.white.withValues(alpha: 0.85),
                ),
          ),
        ],
      ),
    );
  }
}

class _NetworkStatusPill extends StatelessWidget {
  const _NetworkStatusPill({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ],
      ),
    );
  }
}
