import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/notifications/notification_providers.dart';
import '../../auth/presentation/auth_providers.dart';
import 'circle_providers.dart';

/// Allows a signed-in user to create a new Family Circle or join via 6-char code.
class CircleOnboardingScreen extends ConsumerStatefulWidget {
  const CircleOnboardingScreen({super.key});

  @override
  ConsumerState<CircleOnboardingScreen> createState() =>
      _CircleOnboardingScreenState();
}

class _CircleOnboardingScreenState
    extends ConsumerState<CircleOnboardingScreen> {
  final _circleNameController = TextEditingController();
  final _inviteCodeController = TextEditingController();
  bool _isSubmitting = false;

  @override
  void dispose() {
    _circleNameController.dispose();
    _inviteCodeController.dispose();
    super.dispose();
  }

  Future<void> _createCircle() async {
    final name = _circleNameController.text.trim();
    if (name.isEmpty) {
      _showMessage('Please enter a name for your Circle.');
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      final circle =
          await ref.read(circleRepositoryProvider).createCircle(name);
      await ref.read(activeCircleIdProvider.notifier).setCircleId(circle.id);
      ref.invalidate(userCirclesProvider);
    } catch (e) {
      _showMessage(e.toString());
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _joinCircle() async {
    final code = _inviteCodeController.text.trim().toUpperCase();
    if (code.length != 6) {
      _showMessage('Enter a 6-character invite code.');
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      final circle =
          await ref.read(circleRepositoryProvider).joinCircleByCode(code);
      await ref.read(activeCircleIdProvider.notifier).setCircleId(circle.id);
      ref.invalidate(userCirclesProvider);
    } catch (e) {
      _showMessage(e.toString());
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  void _showMessage(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final profile = ref.watch(currentProfileProvider).valueOrNull;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Your Family Circle'),
        actions: [
          IconButton(
            tooltip: 'Sign Out',
            icon: const Icon(Icons.logout_rounded),
            onPressed: _isSubmitting
                ? null
                : () {
                    final notif = ref.read(notificationServiceProvider);
                    final cache = ref.read(localCacheServiceProvider);
                    ref.read(authRepositoryProvider).signOut(
                      beforeSignOut: () async {
                        await notif.clearTokenForCurrentUser();
                        await cache.clearAll();
                      },
                    );
                  },
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: scheme.outlineVariant.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(
                            Icons.diversity_1_rounded,
                            color: scheme.onPrimary,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                profile != null &&
                                        profile.displayName.isNotEmpty
                                    ? 'Welcome, ${profile.displayName}'
                                    : 'Welcome to Family Hub',
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Create a private circle or join with a 6-character code.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Create a Family Circle',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Start a private space for 2–15 family members and share the invite code.',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _circleNameController,
                            textCapitalization: TextCapitalization.words,
                            decoration: const InputDecoration(
                              labelText: 'Circle Name (e.g., The Smiths)',
                              prefixIcon: Icon(Icons.group_add_outlined),
                            ),
                          ),
                          const SizedBox(height: 14),
                          FilledButton(
                            onPressed: _isSubmitting ? null : _createCircle,
                            child: const Text('Create Circle'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Join with Invite Code',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Enter the 6-character code shared by your family member.',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _inviteCodeController,
                            maxLength: 6,
                            textCapitalization: TextCapitalization.characters,
                            decoration: const InputDecoration(
                              labelText: '6-Character Invite Code',
                              prefixIcon: Icon(Icons.vpn_key_outlined),
                              counterText: '',
                            ),
                          ),
                          const SizedBox(height: 14),
                          FilledButton.tonal(
                            onPressed: _isSubmitting ? null : _joinCircle,
                            child: const Text('Join Circle'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
