import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/notifications/notification_providers.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_providers.dart';
import 'features/auth/presentation/auth_providers.dart';
import 'features/auth/presentation/auth_screen.dart';
import 'features/circle/presentation/circle_onboarding_screen.dart';
import 'features/circle/presentation/circle_providers.dart';
import 'features/home/presentation/home_shell.dart';

/// Root widget for Family Hub.
class FamilyHubApp extends ConsumerWidget {
  const FamilyHubApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final navigatorKey = ref.watch(rootNavigatorKeyProvider);
    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp(
      title: 'Family Hub',
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      home: const _RootGate(),
    );
  }
}

class _RootGate extends ConsumerWidget {
  const _RootGate();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    if (user == null) {
      return const AuthScreen();
    }

    // Sync FCM token & listeners once per signed-in user.
    ref.read(notificationServiceProvider).syncForSignedInUser(user.id);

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
