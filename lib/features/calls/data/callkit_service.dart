import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/navigation/app_page_route.dart';
import '../../../core/notifications/notification_providers.dart';
import '../../circle/presentation/circle_providers.dart';
import '../presentation/call_providers.dart';
import '../presentation/call_screen.dart';

final callKitServiceProvider = Provider<CallKitService>((ref) {
  return CallKitService(ref);
});

/// Displays the native Android full-screen incoming call UI from FCM data.
/// Safe to invoke from the top-level FCM background isolate.
Future<void> showCallKitIncomingFromData(Map<String, dynamic> data) async {
  final callId = (data['call_id'] as String?)?.trim() ?? '';
  if (callId.isEmpty) return;

  final callerName =
      (data['caller_name'] as String?)?.trim().isNotEmpty == true
          ? (data['caller_name'] as String).trim()
          : 'Family Member';
  final callerAvatar = (data['caller_avatar'] as String?)?.trim() ?? '';
  final callType = (data['call_type'] as String?)?.trim() ?? 'audio';
  final isNetworkAvatar = callerAvatar.startsWith('http://') ||
      callerAvatar.startsWith('https://');

  final params = CallKitParams(
    id: callId,
    nameCaller: callerName,
    appName: 'Family Hub',
    avatar: isNetworkAvatar ? callerAvatar : null,
    handle: callType == 'video' ? 'Video Call' : 'Audio Call',
    type: callType == 'video' ? 1 : 0,
    duration: 45000,
    extra: Map<String, dynamic>.from(data),
    android: const AndroidParams(
      isCustomNotification: true,
      isShowLogo: false,
      ringtonePath: 'system_ringtone_default',
      backgroundColor: '#0F766E',
      actionColor: '#10B981',
      isShowFullLockedScreen: true,
    ),
  );

  await FlutterCallkitIncoming.showCallkitIncoming(params);
}

/// Dismisses an active CallKit incoming/ongoing notification cleanly.
Future<void> endCallKitById(String callId) async {
  if (callId.trim().isEmpty) return;
  try {
    await FlutterCallkitIncoming.endCall(callId);
  } catch (_) {
    // Ignore on unsupported platforms or if already dismissed.
  }
}

/// Coordinates native CallKit events (Accept / Decline / Timeout) and
/// cold-start call launches when the app was terminated.
class CallKitService {
  CallKitService(this._ref);

  final Ref _ref;
  StreamSubscription<CallEvent?>? _eventSub;
  bool _initialized = false;
  bool _checkedColdStart = false;
  final Set<String> _handledCallIds = {};

  void initialize() {
    if (_initialized) return;
    _initialized = true;

    _eventSub = FlutterCallkitIncoming.onEvent.listen(
      _onCallKitEvent,
      onError: (Object e) => debugPrint('CallKit event error: $e'),
    );
  }

  Future<void> checkColdStartActiveCall() async {
    if (_checkedColdStart) return;
    _checkedColdStart = true;

    try {
      final calls = await FlutterCallkitIncoming.activeCalls();
      for (final call in calls) {
        final callId = _extractCallId(call);
        if (callId.isEmpty) continue;
        if (call.isAccepted) {
          await _openAcceptedCall(callId);
          return;
        }
      }
    } catch (e) {
      debugPrint('Failed checking CallKit activeCalls: $e');
    }
  }

  Future<void> _onCallKitEvent(CallEvent? event) async {
    if (event == null) return;

    switch (event) {
      case CallEventActionCallAccept(:final callKitParams):
        final callId = _extractCallId(callKitParams);
        if (callId.isNotEmpty) {
          await _openAcceptedCall(callId);
        }
      case CallEventActionCallDecline(:final callKitParams):
        final callId = _extractCallId(callKitParams);
        if (callId.isNotEmpty) {
          await _dismissCallWithStatus(callId, status: 'declined');
        }
      case CallEventActionCallTimeout(:final id):
        if (id.isNotEmpty) {
          await _dismissCallWithStatus(id, status: 'missed');
        }
      default:
        break;
    }
  }

  String _extractCallId(CallKitParams params) {
    final extraId = (params.extra?['call_id'] as String?)?.trim() ?? '';
    if (extraId.isNotEmpty) return extraId;
    return params.id.trim();
  }

  Future<void> _dismissCallWithStatus(
    String callId, {
    required String status,
  }) async {
    try {
      await _ref.read(callRepositoryProvider).updateCallStatus(
            callId: callId,
            status: status,
          );
    } catch (e) {
      debugPrint('Failed updating CallKit status ($status): $e');
    } finally {
      await endCallKitById(callId);
    }
  }

  Future<void> _openAcceptedCall(String callId) async {
    if (_handledCallIds.contains(callId) ||
        _ref.read(isCallScreenOpenProvider)) {
      return;
    }

    _handledCallIds.add(callId);
    _ref.read(isCallScreenOpenProvider.notifier).state = true;

    try {
      final session =
          await _ref.read(callRepositoryProvider).getCallById(callId);
      if (session == null || session.isTerminal) {
        _ref.read(isCallScreenOpenProvider.notifier).state = false;
        await endCallKitById(callId);
        return;
      }

      String callerName = 'Family Member';
      String? callerAvatarUrl;
      try {
        final members = await _ref
            .read(circleMembersProvider(session.circleId).future);
        for (final m in members) {
          if (m.userId == session.callerId) {
            if (m.profile.displayName.trim().isNotEmpty) {
              callerName = m.profile.displayName.trim();
            }
            callerAvatarUrl = m.profile.avatarUrl;
            break;
          }
        }
      } catch (_) {
        // Fallback if offline/cache missed.
      }

      final navigator = _ref.read(rootNavigatorKeyProvider).currentState;
      if (navigator == null) {
        _ref.read(isCallScreenOpenProvider.notifier).state = false;
        return;
      }

      await navigator.push(
        AppPageRoute<void>(
          builder: (_) => CallScreen(
            circleId: session.circleId,
            peerUserId: session.callerId,
            peerName: callerName,
            peerAvatarUrl: callerAvatarUrl,
            callType: session.callType,
            incomingSession: session,
          ),
        ),
      );
    } catch (e) {
      _ref.read(isCallScreenOpenProvider.notifier).state = false;
      debugPrint('Could not open accepted call: $e');
    }
  }

  Future<void> dispose() async {
    await _eventSub?.cancel();
  }
}
