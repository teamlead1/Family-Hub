import 'dart:io';

import 'package:flutter/services.dart';

/// Bridges to Android's `CallForegroundService` and wake/screen-on controls
/// so ongoing calls are not throttled when the screen turns off or app backgrounds.
class CallForegroundServiceBridge {
  const CallForegroundServiceBridge._();

  static const MethodChannel _channel =
      MethodChannel('com.familyhub.family_hub/call_service');

  static Future<void> start({
    required String peerName,
    required bool isVideo,
    required String statusText,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('startCallService', {
        'peerName': peerName,
        'isVideo': isVideo,
        'statusText': statusText,
      });
    } catch (_) {}
  }

  static Future<void> update({
    required String peerName,
    required bool isVideo,
    required String statusText,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('updateCallService', {
        'peerName': peerName,
        'isVideo': isVideo,
        'statusText': statusText,
      });
    } catch (_) {}
  }

  static Future<void> stop() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('stopCallService');
    } catch (_) {}
  }

  static Future<void> setKeepScreenOn(bool enabled) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('setKeepScreenOn', {
        'enabled': enabled,
      });
    } catch (_) {}
  }
}
