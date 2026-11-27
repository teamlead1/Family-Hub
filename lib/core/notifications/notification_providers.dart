import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'notification_service.dart';

/// Target chat room extracted from a tapped push notification payload.
class NotificationChatTarget {
  const NotificationChatTarget({
    required this.circleId,
    required this.senderId,
    this.receiverId,
  });

  final String circleId;
  final String senderId;
  final String? receiverId;

  /// For DMs (`receiverId != null`), the peer is `senderId`.
  /// For Family Room (`receiverId == null`), `peerUserId` is `null`.
  String? get peerUserId =>
      (receiverId != null && receiverId!.isNotEmpty) ? senderId : null;

  String get roomKey => '$circleId:${peerUserId ?? 'room'}';

  static NotificationChatTarget? fromData(Map<String, dynamic> data) {
    final circleId = (data['circle_id'] as String?)?.trim() ?? '';
    final senderId = (data['sender_id'] as String?)?.trim() ?? '';
    if (circleId.isEmpty || senderId.isEmpty) return null;

    final rawReceiver = (data['receiver_id'] as String?)?.trim();
    return NotificationChatTarget(
      circleId: circleId,
      senderId: senderId,
      receiverId: (rawReceiver == null || rawReceiver.isEmpty) ? null : rawReceiver,
    );
  }
}

/// Global navigator key for notification tap routing.
final rootNavigatorKeyProvider = Provider<GlobalKey<NavigatorState>>((ref) {
  return GlobalKey<NavigatorState>();
});

/// Tracks the currently open chat room key (`"<circleId>:<peerId|room>"`)
/// to suppress duplicate foreground notifications for that room.
final activeChatRoomKeyProvider = StateProvider<String?>((ref) => null);

/// Holds a pending chat target from a notification tap until `HomeShell` opens it.
final pendingNotificationRouteProvider =
    StateProvider<NotificationChatTarget?>((ref) => null);

final notificationServiceProvider = Provider<NotificationService>((ref) {
  return NotificationService(ref);
});
