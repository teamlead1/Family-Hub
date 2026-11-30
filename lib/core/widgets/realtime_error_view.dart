import 'package:flutter/material.dart';

import '../network/connectivity_providers.dart';
import '../supabase/realtime_session_sync.dart';

/// Clean Material 3 error view with a Reconnect action for Realtime streams
/// (e.g., expired JWT after backgrounding or transient network drops).
class RealtimeErrorView extends StatefulWidget {
  const RealtimeErrorView({
    super.key,
    required this.error,
    required this.onReconnect,
    this.fallbackTitle = 'Unable to connect',
  });

  final Object error;
  final Future<void> Function() onReconnect;
  final String fallbackTitle;

  @override
  State<RealtimeErrorView> createState() => _RealtimeErrorViewState();
}

class _RealtimeErrorViewState extends State<RealtimeErrorView> {
  bool _isReconnecting = false;

  Future<void> _handleReconnect() async {
    if (_isReconnecting) return;
    setState(() => _isReconnecting = true);
    try {
      await RealtimeSessionSync.refreshSessionAndSyncRealtime(force: true);
      await widget.onReconnect();
    } finally {
      if (mounted) {
        setState(() => _isReconnecting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isAuthError = isJwtOrRealtimeAuthError(widget.error);
    final isNetworkError = isOfflineError(widget.error);

    final String title;
    final String subtitle;
    final IconData icon;

    if (isAuthError) {
      title = 'Connection expired — tap to reconnect';
      subtitle = 'Your session needs a quick refresh to restore live updates.';
      icon = Icons.sync_problem_rounded;
    } else if (isNetworkError) {
      title = "You're offline";
      subtitle = 'Check your connection and tap Reconnect.';
      icon = Icons.cloud_off_rounded;
    } else {
      title = widget.fallbackTitle;
      subtitle = 'Live updates were interrupted. Tap Reconnect to try again.';
      icon = Icons.refresh_rounded;
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                color: scheme.primaryContainer.withValues(alpha: 0.7),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 30, color: scheme.primary),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _isReconnecting ? null : _handleReconnect,
              icon: _isReconnecting
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: scheme.onPrimary,
                      ),
                    )
                  : const Icon(Icons.refresh_rounded),
              label: Text(_isReconnecting ? 'Reconnecting...' : 'Reconnect'),
            ),
          ],
        ),
      ),
    );
  }
}
