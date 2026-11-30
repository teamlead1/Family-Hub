import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import '../cache/local_cache_service.dart';

/// State for biometric App Lock and Android `FLAG_SECURE` screen privacy.
class AppLockState {
  const AppLockState({
    required this.appLockEnabled,
    required this.screenPrivacyEnabled,
    required this.isLocked,
    this.isAuthenticating = false,
    this.errorMessage,
  });

  final bool appLockEnabled;
  final bool screenPrivacyEnabled;
  final bool isLocked;
  final bool isAuthenticating;
  final String? errorMessage;

  AppLockState copyWith({
    bool? appLockEnabled,
    bool? screenPrivacyEnabled,
    bool? isLocked,
    bool? isAuthenticating,
    String? errorMessage,
    bool clearError = false,
  }) {
    return AppLockState(
      appLockEnabled: appLockEnabled ?? this.appLockEnabled,
      screenPrivacyEnabled: screenPrivacyEnabled ?? this.screenPrivacyEnabled,
      isLocked: isLocked ?? this.isLocked,
      isAuthenticating: isAuthenticating ?? this.isAuthenticating,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

final appLockProvider =
    StateNotifierProvider<AppLockService, AppLockState>((ref) {
  return AppLockService(ref.watch(localCacheServiceProvider));
});

/// Coordinates biometric/PIN app lock (30-second background grace period)
/// and Android `WindowManager.LayoutParams.FLAG_SECURE` screenshot blocking.
class AppLockService extends StateNotifier<AppLockState> {
  AppLockService(this._cache)
      : super(
          AppLockState(
            appLockEnabled: _cache.getAppLockEnabled(),
            screenPrivacyEnabled: _cache.getScreenPrivacyEnabled(),
            isLocked: _cache.getAppLockEnabled(),
          ),
        ) {
    unawaited(_applyFlagSecure(state.screenPrivacyEnabled));
  }

  static const MethodChannel _securityChannel =
      MethodChannel('com.familyhub.family_hub/security');
  static const Duration backgroundGracePeriod = Duration(seconds: 30);

  final LocalCacheService _cache;
  final LocalAuthentication _auth = LocalAuthentication();

  DateTime? _backgroundedAt;

  Future<void> _applyFlagSecure(bool enabled) async {
    try {
      await _securityChannel.invokeMethod<bool>(
        'setFlagSecure',
        {'enabled': enabled},
      );
    } catch (_) {
      // Safe no-op on non-Android platforms or tests.
    }
  }

  /// Tracks background/foreground transitions and locks after 30 seconds away.
  void handleLifecycleChange(
    AppLifecycleState lifecycleState, {
    required bool shouldEnforceLock,
  }) {
    if (!state.appLockEnabled) return;

    switch (lifecycleState) {
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        if (!state.isAuthenticating) {
          _backgroundedAt ??= DateTime.now();
        }
      case AppLifecycleState.resumed:
        final leftAt = _backgroundedAt;
        _backgroundedAt = null;
        if (!shouldEnforceLock || state.isAuthenticating || state.isLocked) {
          return;
        }
        if (leftAt != null &&
            DateTime.now().difference(leftAt) >= backgroundGracePeriod) {
          state = state.copyWith(isLocked: true, clearError: true);
          unawaited(authenticate());
        }
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
        break;
    }
  }

  /// Prompts device biometrics / PIN / pattern and unlocks when verified.
  Future<void> authenticate() async {
    if (state.isAuthenticating) return;
    state = state.copyWith(isAuthenticating: true, clearError: true);

    try {
      final supported = await _auth.isDeviceSupported();
      if (!supported) {
        state = state.copyWith(
          isAuthenticating: false,
          errorMessage:
              'No fingerprint, face lock, or device PIN is configured on this device.',
        );
        return;
      }

      final ok = await _auth.authenticate(
        localizedReason: 'Unlock Family Hub to view your circle',
        biometricOnly: false,
        persistAcrossBackgrounding: true,
      );

      if (ok) {
        _backgroundedAt = null;
        state = state.copyWith(
          isLocked: false,
          isAuthenticating: false,
          clearError: true,
        );
      } else {
        state = state.copyWith(
          isAuthenticating: false,
          errorMessage: 'Authentication cancelled. Tap Unlock to try again.',
        );
      }
    } on LocalAuthException catch (e) {
      state = state.copyWith(
        isAuthenticating: false,
        errorMessage: e.description?.isNotEmpty == true
            ? e.description
            : 'Authentication unavailable (${e.code.name}).',
      );
    } catch (_) {
      state = state.copyWith(
        isAuthenticating: false,
        errorMessage: 'Could not verify identity. Tap Unlock to retry.',
      );
    }
  }

  /// Enables or disables App Lock after verifying the user's identity.
  /// Returns `null` on success, or a user-facing reason if rejected.
  Future<String?> setAppLockEnabled(bool enabled) async {
    if (state.isAuthenticating) {
      return 'Verification already in progress.';
    }
    state = state.copyWith(isAuthenticating: true, clearError: true);

    try {
      final supported = await _auth.isDeviceSupported();
      if (!supported && enabled) {
        state = state.copyWith(isAuthenticating: false);
        return 'Set up a device PIN, pattern, or fingerprint in Android Settings first.';
      }

      if (supported) {
        final verified = await _auth.authenticate(
          localizedReason: enabled
              ? 'Verify your identity to enable App Lock'
              : 'Verify your identity to turn off App Lock',
          biometricOnly: false,
          persistAcrossBackgrounding: true,
        );
        if (!verified) {
          state = state.copyWith(isAuthenticating: false);
          return 'Verification cancelled.';
        }
      }

      await _cache.setAppLockEnabled(enabled);
      _backgroundedAt = null;
      state = state.copyWith(
        appLockEnabled: enabled,
        isLocked: false,
        isAuthenticating: false,
        clearError: true,
      );
      return null;
    } on LocalAuthException catch (e) {
      state = state.copyWith(isAuthenticating: false);
      return e.description?.isNotEmpty == true
          ? e.description
          : 'Biometric verification failed (${e.code.name}).';
    } catch (e) {
      state = state.copyWith(isAuthenticating: false);
      return 'Could not verify identity: $e';
    }
  }

  /// Toggles Android `FLAG_SECURE` screenshot & Recent Apps preview blocking.
  Future<void> setScreenPrivacyEnabled(bool enabled) async {
    await _applyFlagSecure(enabled);
    await _cache.setScreenPrivacyEnabled(enabled);
    state = state.copyWith(screenPrivacyEnabled: enabled);
  }
}
