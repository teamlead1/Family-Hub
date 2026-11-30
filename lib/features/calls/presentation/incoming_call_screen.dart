import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/navigation/app_page_route.dart';
import '../../../core/widgets/user_avatar.dart';
import '../data/callkit_service.dart';
import '../domain/call_session.dart';
import 'call_providers.dart';
import 'call_screen.dart';

/// Full-screen incoming call prompt with Accept / Decline actions.
class IncomingCallScreen extends ConsumerStatefulWidget {
  const IncomingCallScreen({
    super.key,
    required this.session,
    required this.callerName,
    this.callerAvatarUrl,
  });

  final CallSession session;
  final String callerName;
  final String? callerAvatarUrl;

  @override
  ConsumerState<IncomingCallScreen> createState() => _IncomingCallScreenState();
}

class _IncomingCallScreenState extends ConsumerState<IncomingCallScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController;
  late final StateController<bool> _callOpenNotifier;
  StreamSubscription<CallSession?>? _callSub;
  RealtimeChannel? _callUpdateChannel;
  bool _handled = false;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);

    _callOpenNotifier = ref.read(isCallScreenOpenProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _callOpenNotifier.state = true;
    });

    final repo = ref.read(callRepositoryProvider);
    _callUpdateChannel = repo.subscribeToCallUpdates(
      widget.session.id,
      (newRecord) {
        final status = (newRecord['status'] as String?)?.trim() ?? '';
        if (status == 'ended' || status == 'declined' || status == 'missed') {
          _dismissRemoteCancel();
        }
      },
    );

    _callSub = repo.watchCall(widget.session.id).listen((latest) {
      if (latest == null) return;
      if (latest.isTerminal) {
        _dismissRemoteCancel();
      }
    });
  }

  void _dismissRemoteCancel() {
    if (!mounted || _handled) return;
    setState(() => _handled = true);
    endCallKitById(widget.session.id);
    _callOpenNotifier.state = false;
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    }
  }

  @override
  void dispose() {
    if (!_handled) {
      _callOpenNotifier.state = false;
    }
    _callSub?.cancel();
    final channel = _callUpdateChannel;
    if (channel != null) {
      ref.read(callRepositoryProvider).removeChannel(channel);
    }
    _pulseController.dispose();
    super.dispose();
  }

  Future<void> _decline() async {
    if (_handled) return;
    _handled = true;
    HapticFeedback.heavyImpact();
    try {
      await ref.read(callRepositoryProvider).updateCallStatus(
            callId: widget.session.id,
            status: 'declined',
          );
    } catch (_) {
      // Best-effort decline update.
    } finally {
      _callOpenNotifier.state = false;
      if (mounted) Navigator.of(context).maybePop();
    }
  }

  void _accept() {
    if (_handled) return;
    _handled = true;
    HapticFeedback.heavyImpact();
    Navigator.of(context).pushReplacement(
      AppPageRoute<void>(
        builder: (_) => CallScreen(
          circleId: widget.session.circleId,
          peerUserId: widget.session.callerId,
          peerName: widget.callerName,
          peerAvatarUrl: widget.callerAvatarUrl,
          callType: widget.session.callType,
          incomingSession: widget.session,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isVideo = widget.session.isVideo;

    return PopScope(
      canPop: _handled,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop && !_handled) await _decline();
      },
      child: Scaffold(
        body: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFF0F171A), Color(0xFF132A2D), Color(0xFF0B1316)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
          child: SafeArea(
            child: Column(
              children: [
                const Spacer(),
                AnimatedBuilder(
                  animation: _pulseController,
                  builder: (context, child) {
                    return Transform.scale(
                      scale: 1.0 + (_pulseController.value * 0.1),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: const Color(0xFF5EEAD4).withValues(
                              alpha: 0.25 + _pulseController.value * 0.4,
                            ),
                            width: 3,
                          ),
                        ),
                        child: child,
                      ),
                    );
                  },
                  child: UserAvatar(
                    displayName: widget.callerName,
                    avatarUrl: widget.callerAvatarUrl,
                    seed: widget.session.callerId,
                    radius: 58,
                    enableViewer: false,
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  widget.callerName,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  isVideo ? 'Incoming Video Call' : 'Incoming Audio Call',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: Colors.white.withValues(alpha: 0.78),
                  ),
                ),
                const Spacer(flex: 2),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 44),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        children: [
                          FloatingActionButton.large(
                            heroTag: 'decline_call',
                            backgroundColor: const Color(0xFFDC2626),
                            foregroundColor: Colors.white,
                            onPressed: _decline,
                            child: const Icon(Icons.call_end_rounded, size: 32),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Decline',
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: Colors.white.withValues(alpha: 0.85),
                            ),
                          ),
                        ],
                      ),
                      Column(
                        children: [
                          FloatingActionButton.large(
                            heroTag: 'accept_call',
                            backgroundColor: const Color(0xFF16A34A),
                            foregroundColor: Colors.white,
                            onPressed: _accept,
                            child: Icon(
                              isVideo
                                  ? Icons.videocam_rounded
                                  : Icons.call_rounded,
                              size: 32,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Accept',
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: Colors.white.withValues(alpha: 0.85),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 48),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
