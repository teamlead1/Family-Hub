import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/board/presentation/board_providers.dart';
import '../../features/calls/presentation/call_providers.dart';
import '../../features/chats/presentation/chat_providers.dart';
import '../../features/circle/presentation/circle_providers.dart';
import '../../features/lists/presentation/lists_providers.dart';

/// Returns `true` when [error] indicates an expired JWT or Realtime auth error.
bool isJwtOrRealtimeAuthError(Object error) {
  if (error is RealtimeSubscribeException) return true;
  final msg = error.toString().toLowerCase();
  return msg.contains('invalidjwttoken') ||
      msg.contains('token has expired') ||
      msg.contains('jwt expired') ||
      msg.contains('realtimesubscribeexception') ||
      msg.contains('invalid jwt') ||
      msg.contains('unauthorized');
}

/// Returns `true` when [session] is expired or expires within [margin].
bool isSessionExpiringSoon(
  Session session, {
  Duration margin = const Duration(minutes: 5),
}) {
  if (session.isExpired) return true;
  final expiresAtSec = session.expiresAt;
  if (expiresAtSec == null) return false;
  final thresholdMs = DateTime.now().add(margin).millisecondsSinceEpoch;
  return thresholdMs >= expiresAtSec * 1000;
}

/// Coordinates Supabase session refreshes and Realtime WebSocket token syncs
/// so returning from background never leaves Realtime channels using stale JWTs.
class RealtimeSessionSync {
  RealtimeSessionSync._();

  static Future<Session?>? _inFlightRefresh;

  /// Refreshes the auth session when expired or expiring within 5 minutes
  /// (or always when [force] is `true`), then pushes the fresh access token to
  /// `Supabase.instance.client.realtime.setAuth(...)`.
  static Future<Session?> refreshSessionAndSyncRealtime({
    bool force = false,
  }) async {
    if (_inFlightRefresh != null) {
      return _inFlightRefresh!;
    }

    final future = _refreshImpl(force: force);
    _inFlightRefresh = future;
    try {
      return await future;
    } finally {
      if (_inFlightRefresh == future) {
        _inFlightRefresh = null;
      }
    }
  }

  static Future<Session?> _refreshImpl({required bool force}) async {
    final client = Supabase.instance.client;
    final current = client.auth.currentSession;
    if (current == null) return null;

    var resolved = current;
    if (force || isSessionExpiringSoon(current)) {
      try {
        final response = await client.auth.refreshSession();
        resolved = response.session ?? client.auth.currentSession ?? current;
      } catch (_) {
        resolved = client.auth.currentSession ?? current;
      }
    }

    if (resolved.accessToken.isNotEmpty) {
      try {
        await client.realtime.setAuth(resolved.accessToken);
      } catch (_) {}
    }

    return resolved;
  }

  /// Pushes [accessToken] directly to Supabase Realtime without forcing refresh.
  static Future<void> syncRealtimeToken(String accessToken) async {
    if (accessToken.isEmpty) return;
    try {
      await Supabase.instance.client.realtime.setAuth(accessToken);
    } catch (_) {}
  }

  /// Invalidates active Realtime stream providers that are currently in an
  /// [AsyncError] state so they resubscribe cleanly with the refreshed token.
  static void invalidateErroredStreams(WidgetRef ref) {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId != null && ref.read(incomingCallsProvider(userId)).hasError) {
      ref.invalidate(incomingCallsProvider(userId));
    }

    final circleIds = <String>{};
    final activeId = ref.read(activeCircleProvider)?.id;
    if (activeId != null && activeId.isNotEmpty) {
      circleIds.add(activeId);
    }
    final loadedCircles = ref.read(userCirclesProvider).valueOrNull;
    if (loadedCircles != null) {
      for (final c in loadedCircles) {
        circleIds.add(c.id);
      }
    }

    for (final circleId in circleIds) {
      if (ref.read(circleListItemsStreamProvider(circleId)).hasError) {
        ref.invalidate(circleListItemsStreamProvider(circleId));
      }
      if (ref.read(pinnedNotesProvider(circleId)).hasError) {
        ref.invalidate(pinnedNotesProvider(circleId));
      }
      if (ref.read(circleMessagesStreamProvider(circleId)).hasError) {
        ref.invalidate(circleMessagesStreamProvider(circleId));
      }
      if (ref.read(decryptedCircleMessagesProvider(circleId)).hasError) {
        ref.invalidate(decryptedCircleMessagesProvider(circleId));
      }
      if (ref.read(circleKeysStreamProvider(circleId)).hasError) {
        ref.invalidate(circleKeysStreamProvider(circleId));
      }
      if (ref.read(circleReactionsProvider(circleId)).hasError) {
        ref.invalidate(circleReactionsProvider(circleId));
      }
      if (ref.read(circleMembersProvider(circleId)).hasError) {
        ref.invalidate(circleMembersProvider(circleId));
      }
    }
  }
}
