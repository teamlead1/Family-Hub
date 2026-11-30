import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/notifications/notification_providers.dart';
import 'core/security/app_lock_overlay.dart';
import 'core/security/app_lock_service.dart';
import 'core/security/e2ee_service.dart';
import 'core/supabase/realtime_session_sync.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_providers.dart';
import 'features/auth/presentation/auth_providers.dart';
import 'features/auth/presentation/auth_screen.dart';
import 'features/calls/presentation/call_providers.dart';
import 'features/chats/data/offline_outbox_service.dart';
import 'features/chats/data/presence_service.dart';
import 'features/chats/data/share_intent_service.dart';
import 'features/circle/presentation/circle_onboarding_screen.dart';
import 'features/circle/presentation/circle_providers.dart';
import 'features/home/presentation/home_shell.dart';

/// Root widget for Family Hub.
class FamilyHubApp extends ConsumerStatefulWidget {
  const FamilyHubApp({super.key});

  @override
  ConsumerState<FamilyHubApp> createState() => _FamilyHubAppState();
}

class _FamilyHubAppState extends ConsumerState<FamilyHubApp>
    with WidgetsBindingObserver {
  StreamSubscription<AuthState>? _authSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _authSub =
        Supabase.instance.client.auth.onAuthStateChange.listen((data) {
      final event = data.event;
      final token = data.session?.accessToken;
      if ((event == AuthChangeEvent.tokenRefreshed ||
              event == AuthChangeEvent.signedIn) &&
          token != null &&
          token.isNotEmpty) {
        unawaited(_onAuthTokenUpdated(token));
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(RealtimeSessionSync.refreshSessionAndSyncRealtime());
      unawaited(ref.read(pendingShareProvider.notifier).initialize());
      final lockState = ref.read(appLockProvider);
      final user = ref.read(currentUserProvider);
      final isCallOpen = ref.read(isCallScreenOpenProvider);
      if (user != null && lockState.isLocked && !isCallOpen) {
        unawaited(ref.read(appLockProvider.notifier).authenticate());
      }
    });
  }

  Future<void> _onAuthTokenUpdated(String accessToken) async {
    await RealtimeSessionSync.syncRealtimeToken(accessToken);
    if (!mounted) return;
    RealtimeSessionSync.invalidateErroredStreams(ref);
  }

  Future<void> _handleAppResumed() async {
    await RealtimeSessionSync.refreshSessionAndSyncRealtime();
    if (!mounted) return;
    ref.read(presenceServiceProvider).handleLifecycleChange(AppLifecycleState.resumed);
    ref.read(offlineOutboxServiceProvider).handleLifecycleChange(AppLifecycleState.resumed);
    RealtimeSessionSync.invalidateErroredStreams(ref);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final user = ref.read(currentUserProvider);
    final isCallOpen = ref.read(isCallScreenOpenProvider);
    ref.read(appLockProvider.notifier).handleLifecycleChange(
          state,
          shouldEnforceLock: user != null && !isCallOpen,
        );
    if (state == AppLifecycleState.resumed) {
      unawaited(_handleAppResumed());
    } else {
      ref.read(presenceServiceProvider).handleLifecycleChange(state);
      ref.read(offlineOutboxServiceProvider).handleLifecycleChange(state);
    }
  }

  @override
  void dispose() {
    _authSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final navigatorKey = ref.watch(rootNavigatorKeyProvider);
    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp(
      title: 'Family Hub',
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      builder: (context, child) {
        final user = ref.watch(currentUserProvider);
        final isLocked = ref.watch(appLockProvider.select((s) => s.isLocked));
        final isCallOpen = ref.watch(isCallScreenOpenProvider);
        final showLock = user != null && isLocked && !isCallOpen;

        return Stack(
          children: [
            child ?? const SizedBox.shrink(),
            if (showLock) const Positioned.fill(child: AppLockOverlay()),
          ],
        );
      },
      home: const _RootGate(),
    );
  }
}

class _RootGate extends ConsumerWidget {
  const _RootGate();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(currentUserProvider, (prev, next) {
      if (next == null) {
        ref.read(e2eeServiceProvider).resetInMemorySession();
        unawaited(ref.read(presenceServiceProvider).leaveCircle());
        unawaited(ref.read(offlineOutboxServiceProvider).clearAll());
      }
    });

    final user = ref.watch(currentUserProvider);
    if (user == null) {
      return const AuthScreen();
    }

    // Ensure background connectivity flush listener is active while signed in.
    final outbox = ref.read(offlineOutboxServiceProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(outbox.flushPending());
    });

    // Sync FCM token & E2EE identity keys once per signed-in user.
    ref.read(notificationServiceProvider).syncForSignedInUser(user.id);
    final profile = ref.watch(currentProfileProvider).valueOrNull;
    if (profile != null) {
      final e2ee = ref.read(e2eeServiceProvider);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(e2ee.initializeForProfile(profile));
      });
    }

    // If a tapped notification targets a specific circle, switch to it.
    final pendingTarget = ref.watch(pendingNotificationRouteProvider);
    if (pendingTarget != null) {
      final selectedId = ref.read(activeCircleIdProvider);
      if (selectedId != pendingTarget.circleId) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          ref
              .read(activeCircleIdProvider.notifier)
              .setCircleId(pendingTarget.circleId);
        });
      }
    }

    final circlesAsync = ref.watch(userCirclesProvider);
    return circlesAsync.when(
      loading: () => const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      ),
      error: (error, _) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Could not load your circles:\n$error',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => ref.invalidate(userCirclesProvider),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
      ),
      data: (_) {
        final activeCircle = ref.watch(activeCircleProvider);
        if (activeCircle == null) {
          return const CircleOnboardingScreen();
        }
        return HomeShell(circle: activeCircle);
      },
    );
  }
}
