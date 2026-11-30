import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/supabase/supabase_providers.dart';
import '../../auth/presentation/auth_providers.dart';

/// Builds a canonical Realtime Presence `typing_in` room identifier shared by
/// both participants in a 1-on-1 DM or all members in the Family Room.
String presenceRoomKey({
  required String circleId,
  String? peerUserId,
  String? currentUserId,
}) {
  if (peerUserId == null || currentUserId == null) {
    return 'circle:$circleId';
  }
  final ordered = currentUserId.compareTo(peerUserId) <= 0
      ? '${currentUserId}_$peerUserId'
      : '${peerUserId}_$currentUserId';
  return 'dm:$circleId:$ordered';
}

/// Represents a family member currently tracked in a circle's Realtime Presence.
class PresenceMember {
  const PresenceMember({
    required this.userId,
    required this.displayName,
    this.onlineAt,
    this.typingIn,
  });

  final String userId;
  final String displayName;
  final DateTime? onlineAt;
  final String? typingIn;
}

/// Snapshot of online members and typing states for the active circle.
class CirclePresenceState {
  const CirclePresenceState({
    this.circleId,
    this.members = const {},
    this.isSubscribed = false,
  });

  final String? circleId;
  final Map<String, PresenceMember> members;
  final bool isSubscribed;

  bool isUserOnline(String userId) => members.containsKey(userId);

  List<PresenceMember> typingInRoom(
    String roomKey, {
    String? excludeUserId,
  }) {
    final result = <PresenceMember>[];
    for (final member in members.values) {
      if (member.userId == excludeUserId) continue;
      if (member.typingIn == roomKey) {
        result.add(member);
      }
    }
    result.sort((a, b) => a.displayName.compareTo(b.displayName));
    return result;
  }
}

final presenceServiceProvider = Provider<PresenceService>((ref) {
  final service = PresenceService(ref.watch(supabaseClientProvider));
  ref.onDispose(service.dispose);
  return service;
});

final _presenceStateStreamProvider = StreamProvider<CirclePresenceState>((ref) {
  return ref.watch(presenceServiceProvider).stream;
});

/// Presence state scoped to [circleId].
final circlePresenceProvider =
    Provider.family<CirclePresenceState, String>((ref, circleId) {
  final current = ref.watch(_presenceStateStreamProvider).valueOrNull ??
      ref.watch(presenceServiceProvider).state;
  if (current.circleId != circleId) {
    return CirclePresenceState(circleId: circleId);
  }
  return current;
});

/// Members (excluding the current user) actively typing inside a room.
final roomTypingProvider = Provider.family<List<PresenceMember>,
    ({String circleId, String roomKey})>((ref, args) {
  final currentUserId = ref.watch(currentUserProvider)?.id;
  final presence = ref.watch(circlePresenceProvider(args.circleId));
  return presence.typingInRoom(
    args.roomKey,
    excludeUserId: currentUserId,
  );
});

/// Manages Supabase Realtime Presence (`presence:circle:<circleId>`) for online
/// status dots and debounced typing indicators.
class PresenceService {
  PresenceService(this._client);

  static const Duration _typingTimeout = Duration(seconds: 3);
  static const Duration _typingThrottle = Duration(milliseconds: 1200);

  final SupabaseClient _client;
  final StreamController<CirclePresenceState> _controller =
      StreamController<CirclePresenceState>.broadcast();

  CirclePresenceState _state = const CirclePresenceState();
  RealtimeChannel? _channel;
  String? _activeCircleId;
  String? _userId;
  String _displayName = 'Family Member';
  String? _typingRoomKey;
  bool _isSubscribed = false;
  bool _isPaused = false;

  Timer? _typingClearTimer;
  Timer? _typingThrottleTimer;
  DateTime? _lastTrackAt;

  CirclePresenceState get state => _state;
  Stream<CirclePresenceState> get stream => _controller.stream;

  void _emit(CirclePresenceState next) {
    _state = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  /// Joins (or updates identity on) the Realtime Presence channel for [circleId].
  Future<void> syncCirclePresence({
    required String circleId,
    required String userId,
    required String displayName,
  }) async {
    final trimmedName =
        displayName.trim().isNotEmpty ? displayName.trim() : 'Family Member';
    final sameChannel = _activeCircleId == circleId &&
        _userId == userId &&
        _channel != null;

    _activeCircleId = circleId;
    _userId = userId;
    final nameChanged = _displayName != trimmedName;
    _displayName = trimmedName;

    if (_isPaused) return;

    if (sameChannel) {
      if (nameChanged && _isSubscribed) {
        await _trackCurrentState();
      }
      return;
    }

    await _teardownChannel(emitEmpty: false);
    _emit(CirclePresenceState(circleId: circleId));
    _openChannel(circleId, userId);
  }

  void _openChannel(String circleId, String userId) {
    final channel = _client.channel(
      'presence:circle:$circleId',
      opts: RealtimeChannelConfig(key: userId, enabled: true),
    );
    _channel = channel;

    channel
        .onPresenceSync((_) => _syncFromChannel())
        .onPresenceJoin((_) => _syncFromChannel())
        .onPresenceLeave((_) => _syncFromChannel())
        .subscribe((status, _) {
      if (_channel != channel) return;
      if (status == RealtimeSubscribeStatus.subscribed) {
        _isSubscribed = true;
        unawaited(_trackCurrentState());
      } else if (status == RealtimeSubscribeStatus.closed ||
          status == RealtimeSubscribeStatus.channelError ||
          status == RealtimeSubscribeStatus.timedOut) {
        _isSubscribed = false;
      }
    });
  }

  void _syncFromChannel() {
    final channel = _channel;
    final circleId = _activeCircleId;
    if (channel == null || circleId == null) return;

    final rawStates = channel.presenceState();
    final members = <String, PresenceMember>{};

    for (final entry in rawStates) {
      PresenceMember? chosen;
      for (final presence in entry.presences) {
        final payload = presence.payload;
        final uid = (payload['user_id'] as String?)?.trim();
        final resolvedUid = (uid != null && uid.isNotEmpty) ? uid : entry.key;
        if (resolvedUid.isEmpty) continue;

        final rawName = (payload['display_name'] as String?)?.trim() ?? '';
        final name = rawName.isNotEmpty ? rawName : 'Family Member';
        final rawOnline = payload['online_at'] as String?;
        final onlineAt = rawOnline != null ? DateTime.tryParse(rawOnline) : null;
        final rawTyping = (payload['typing_in'] as String?)?.trim();
        final typingIn =
            (rawTyping != null && rawTyping.isNotEmpty) ? rawTyping : null;

        final candidate = PresenceMember(
          userId: resolvedUid,
          displayName: name,
          onlineAt: onlineAt,
          typingIn: typingIn,
        );

        if (chosen == null ||
            (candidate.typingIn != null && chosen.typingIn == null) ||
            (candidate.onlineAt != null &&
                (chosen.onlineAt == null ||
                    candidate.onlineAt!.isAfter(chosen.onlineAt!)))) {
          chosen = candidate;
        }
      }

      if (chosen != null) {
        members[chosen.userId] = chosen;
      }
    }

    _emit(
      CirclePresenceState(
        circleId: circleId,
        members: members,
        isSubscribed: _isSubscribed,
      ),
    );
  }

  Future<void> _trackCurrentState() async {
    final channel = _channel;
    final userId = _userId;
    if (channel == null || userId == null || !_isSubscribed || _isPaused) {
      return;
    }

    _lastTrackAt = DateTime.now();
    try {
      await channel.track({
        'user_id': userId,
        'display_name': _displayName,
        'online_at': DateTime.now().toUtc().toIso8601String(),
        'typing_in': _typingRoomKey,
      });
    } catch (_) {
      // Safe no-op when socket drops transiently.
    }
  }

  /// Marks the current user as typing in [roomKey], throttled to avoid
  /// excessive `track()` calls and auto-cleared after 3 seconds of inactivity.
  void setTyping(String roomKey) {
    if (_userId == null || _activeCircleId == null || _isPaused) return;

    _typingClearTimer?.cancel();
    _typingClearTimer = Timer(_typingTimeout, () => clearTyping(roomKey));

    final roomChanged = _typingRoomKey != roomKey;
    _typingRoomKey = roomKey;

    if (roomChanged) {
      _typingThrottleTimer?.cancel();
      _typingThrottleTimer = null;
      unawaited(_trackCurrentState());
      return;
    }

    final now = DateTime.now();
    final last = _lastTrackAt;
    if (last == null || now.difference(last) >= _typingThrottle) {
      _typingThrottleTimer?.cancel();
      _typingThrottleTimer = null;
      unawaited(_trackCurrentState());
    } else if (_typingThrottleTimer == null) {
      final remaining = _typingThrottle - now.difference(last);
      _typingThrottleTimer = Timer(remaining, () {
        _typingThrottleTimer = null;
        if (_typingRoomKey == roomKey) {
          unawaited(_trackCurrentState());
        }
      });
    }
  }

  /// Clears active typing state (optionally scoped to [roomKey]).
  void clearTyping([String? roomKey]) {
    if (roomKey != null && _typingRoomKey != roomKey) return;

    _typingClearTimer?.cancel();
    _typingClearTimer = null;
    _typingThrottleTimer?.cancel();
    _typingThrottleTimer = null;

    if (_typingRoomKey == null) return;
    _typingRoomKey = null;
    unawaited(_trackCurrentState());
  }

  /// Pauses presence tracking when backgrounded and re-subscribes on resume.
  void handleLifecycleChange(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      if (_isPaused) return;
      _isPaused = true;
      _typingClearTimer?.cancel();
      _typingClearTimer = null;
      _typingThrottleTimer?.cancel();
      _typingThrottleTimer = null;
      _typingRoomKey = null;
      unawaited(_teardownChannel(emitEmpty: false));
      return;
    }

    if (state == AppLifecycleState.resumed) {
      if (!_isPaused) return;
      _isPaused = false;
      final circleId = _activeCircleId;
      final userId = _userId;
      if (circleId != null && userId != null && _channel == null) {
        _openChannel(circleId, userId);
      }
    }
  }

  /// Leaves the current presence channel and resets state (e.g., on sign out).
  Future<void> leaveCircle() async {
    _typingClearTimer?.cancel();
    _typingClearTimer = null;
    _typingThrottleTimer?.cancel();
    _typingThrottleTimer = null;
    _typingRoomKey = null;
    _activeCircleId = null;
    _userId = null;
    await _teardownChannel(emitEmpty: true);
  }

  Future<void> _teardownChannel({required bool emitEmpty}) async {
    final channel = _channel;
    _channel = null;
    _isSubscribed = false;

    if (channel != null) {
      try {
        await channel.untrack();
      } catch (_) {}
      try {
        await _client.removeChannel(channel);
      } catch (_) {}
    }

    if (emitEmpty) {
      _emit(const CirclePresenceState());
    }
  }

  void dispose() {
    _typingClearTimer?.cancel();
    _typingThrottleTimer?.cancel();
    unawaited(_teardownChannel(emitEmpty: false));
    _controller.close();
  }
}
