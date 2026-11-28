import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/calls/data/callkit_service.dart';
import '../supabase/supabase_providers.dart';
import 'notification_providers.dart';

const String _androidChannelId = 'family_hub_messages';
const String _androidChannelName = 'Family Hub Messages';
const String _androidChannelDescription =
    'Notifications for Family Room and direct messages.';

/// Top-level background handler required by `firebase_messaging`.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
  } catch (e) {
    debugPrint('FCM background Firebase init skipped: $e');
  }

  final type = message.data['type'] as String?;
  if (type == 'incoming_call') {
    await showCallKitIncomingFromData(message.data);
  } else if (type == 'call_ended') {
    final callId = (message.data['call_id'] as String?)?.trim() ?? '';
    if (callId.isNotEmpty) {
      await endCallKitById(callId);
    }
  }
}

/// Manages Firebase initialization, FCM token syncing, foreground alerts,
/// and tap-to-open chat room navigation.
class NotificationService {
  NotificationService(this._ref);

  final Ref _ref;
  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  static bool isFirebaseAvailable = false;

  bool _localInitialized = false;
  bool _listenersBound = false;
  StreamSubscription<String>? _tokenRefreshSub;
  StreamSubscription<RemoteMessage>? _foregroundSub;
  StreamSubscription<RemoteMessage>? _openedAppSub;
  String? _syncedUserId;

  /// Initializes Firebase safely; skips gracefully if `google-services.json`
  /// is not yet configured in local development.
  static Future<void> initializeFirebase() async {
    try {
      await Firebase.initializeApp();
      isFirebaseAvailable = true;
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    } catch (e) {
      isFirebaseAvailable = false;
      debugPrint(
        'Firebase not initialized (add android/app/google-services.json): $e',
      );
    }
  }

  Future<void> initializeLocalNotifications() async {
    if (_localInitialized) return;

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidInit);

    await _localNotifications.initialize(
      initSettings,
      onDidReceiveNotificationResponse: (response) {
        final payload = response.payload;
        if (payload == null || payload.isEmpty) return;
        try {
          final data = jsonDecode(payload) as Map<String, dynamic>;
          _handleNotificationTapData(data);
        } catch (e) {
          debugPrint('Invalid notification payload: $e');
        }
      },
    );

    const channel = AndroidNotificationChannel(
      _androidChannelId,
      _androidChannelName,
      description: _androidChannelDescription,
      importance: Importance.high,
    );

    final androidPlugin =
        _localNotifications.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    await androidPlugin?.createNotificationChannel(channel);

    _localInitialized = true;
  }

  /// Requests permissions, syncs the FCM token to `profiles.fcm_token`,
  /// and binds foreground/tap listeners for the signed-in user.
  Future<void> syncForSignedInUser(String userId) async {
    if (!isFirebaseAvailable) return;
    if (_syncedUserId == userId) return;
    _syncedUserId = userId;

    await initializeLocalNotifications();

    final messaging = FirebaseMessaging.instance;
    await messaging.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );

    final androidPlugin =
        _localNotifications.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    await androidPlugin?.requestNotificationsPermission();

    final token = await messaging.getToken();
    if (token != null && token.isNotEmpty) {
      await _saveToken(userId, token);
    }

    await _tokenRefreshSub?.cancel();
    _tokenRefreshSub = messaging.onTokenRefresh.listen((newToken) {
      if (newToken.isNotEmpty) {
        _saveToken(userId, newToken);
      }
    });

    if (!_listenersBound) {
      _listenersBound = true;
      _foregroundSub =
          FirebaseMessaging.onMessage.listen(_handleForegroundMessage);
      _openedAppSub = FirebaseMessaging.onMessageOpenedApp.listen((message) {
        _handleNotificationTapData(message.data);
      });

      final initialMessage = await messaging.getInitialMessage();
      if (initialMessage != null) {
        _handleNotificationTapData(initialMessage.data);
      }
    }
  }

  /// Clears `profiles.fcm_token` on sign-out so this device stops receiving alerts.
  Future<void> clearTokenForCurrentUser() async {
    final client = _ref.read(supabaseClientProvider);
    final userId = client.auth.currentUser?.id ?? _syncedUserId;
    _syncedUserId = null;

    await _tokenRefreshSub?.cancel();
    _tokenRefreshSub = null;

    if (userId != null) {
      try {
        await client
            .from('profiles')
            .update({'fcm_token': null}).eq('id', userId);
      } catch (e) {
        debugPrint('Failed to clear fcm_token: $e');
      }
    }
  }

  Future<void> _saveToken(String userId, String token) async {
    try {
      await _ref
          .read(supabaseClientProvider)
          .from('profiles')
          .update({'fcm_token': token}).eq('id', userId);
    } catch (e) {
      debugPrint('Failed to update fcm_token: $e');
    }
  }

  Future<void> _handleForegroundMessage(RemoteMessage message) async {
    final msgType = message.data['type'] as String?;
    if (msgType == 'incoming_call') {
      // Foreground ringing is handled by HomeShell's Realtime incomingCallsProvider.
      return;
    }
    if (msgType == 'call_ended') {
      final callId = (message.data['call_id'] as String?)?.trim() ?? '';
      if (callId.isNotEmpty) {
        await endCallKitById(callId);
      }
      return;
    }

    final target = NotificationChatTarget.fromData(message.data);
    final activeRoomKey = _ref.read(activeChatRoomKeyProvider);

    // Suppress notification if the user is already viewing this exact chat room.
    if (target != null && activeRoomKey == target.roomKey) {
      return;
    }

    final title =
        message.notification?.title ?? (message.data['title'] as String?) ?? 'Family Hub';
    final body =
        message.notification?.body ?? (message.data['body'] as String?) ?? 'New message';

    await _localNotifications.show(
      message.hashCode,
      title,
      body,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          _androidChannelId,
          _androidChannelName,
          channelDescription: _androidChannelDescription,
          importance: Importance.high,
          priority: Priority.high,
        ),
      ),
      payload: jsonEncode(message.data),
    );
  }

  void _handleNotificationTapData(Map<String, dynamic> data) {
    final target = NotificationChatTarget.fromData(data);
    if (target == null) return;
    _ref.read(pendingNotificationRouteProvider.notifier).state = target;
  }

  Future<void> dispose() async {
    await _tokenRefreshSub?.cancel();
    await _foregroundSub?.cancel();
    await _openedAppSub?.cancel();
  }
}
