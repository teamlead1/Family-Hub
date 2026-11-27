import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Emits `true` when the device has any active network interface.
final isOnlineProvider = StreamProvider<bool>((ref) async* {
  final connectivity = Connectivity();
  final initial = await connectivity.checkConnectivity();
  yield _hasConnection(initial);

  await for (final results in connectivity.onConnectivityChanged) {
    yield _hasConnection(results);
  }
});

bool _hasConnection(List<ConnectivityResult> results) {
  return results.any((r) => r != ConnectivityResult.none);
}

/// Returns true if [error] looks like a network/offline failure.
bool isOfflineError(Object error) {
  if (error is SocketException || error is HandshakeException) return true;
  final msg = error.toString().toLowerCase();
  return msg.contains('socketexception') ||
      msg.contains('failed host lookup') ||
      msg.contains('clientexception') ||
      msg.contains('network is unreachable') ||
      msg.contains('connection refused') ||
      msg.contains('timed out');
}

/// Shows a user-friendly offline snackbar when offline, or [fallbackPrefix] otherwise.
void showActionErrorSnackBar(
  BuildContext context,
  Object error, {
  required bool isOnline,
  String fallbackPrefix = 'Action failed',
}) {
  final message = (!isOnline || isOfflineError(error))
      ? "You're offline. Try again when connected."
      : '$fallbackPrefix: $error';
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message)),
  );
}
