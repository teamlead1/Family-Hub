import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/notifications/notification_providers.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../board/presentation/board_tab.dart';
import '../../chats/presentation/chat_room_screen.dart';
import '../../chats/presentation/chats_tab.dart';
import '../../circle/domain/circle.dart';
import '../../circle/presentation/circle_providers.dart';
import '../../lists/presentation/lists_tab.dart';

/// Main 3-tab Material 3 shell for an active Family Circle.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key, required this.circle});

  final Circle circle;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _currentIndex = 0;

  Future<void> _copyInviteCode() async {
    await Clipboard.setData(ClipboardData(text: widget.circle.inviteCode));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Invite code ${widget.circle.inviteCode} copied'),
      ),
    );
  }

  Future<void> _signOut() async {
    final notificationService = ref.read(notificationServiceProvider);
    final cache = ref.read(localCacheServiceProvider);
    await ref.read(authRepositoryProvider).signOut(
      beforeSignOut: () async {
        await notificationService.clearTokenForCurrentUser();
        await cache.clearAll();
      },
    );
  }

  Future<void> _openNotificationTarget(NotificationChatTarget target) async {
    String title = 'Family Room';
    if (target.peerUserId != null) {
      final members = await ref.read(circleMembersProvider(widget.circle.id).future);
      for (final member in members) {
        if (member.userId == target.peerUserId) {
          title = member.profile.displayName.isNotEmpty
              ? member.profile.displayName
              : 'Direct Message';
          break;
        }
      }
    }

    if (!mounted) return;
    setState(() => _currentIndex = 0);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatRoomScreen(
          circle: widget.circle,
          title: title,
          peerUserId: target.peerUserId,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const titles = ['Chats', 'Lists', 'Board'];
    final isOnline = ref.watch(isOnlineProvider).valueOrNull ?? true;

    final pendingTarget = ref.watch(pendingNotificationRouteProvider);
    if (pendingTarget != null && pendingTarget.circleId == widget.circle.id) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(pendingNotificationRouteProvider.notifier).state = null;
        _openNotificationTarget(pendingTarget);
      });
    }

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.circle.name),
            Text(
              '${titles[_currentIndex]} • Code: ${widget.circle.inviteCode}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Copy Invite Code',
            icon: const Icon(Icons.copy_rounded),
            onPressed: _copyInviteCode,
          ),
          IconButton(
            tooltip: 'Sign Out',
            icon: const Icon(Icons.logout_rounded),
            onPressed: _signOut,
          ),
        ],
      ),
      body: Column(
        children: [
          if (!isOnline)
            Material(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.cloud_off_rounded,
                      size: 16,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Offline — showing saved data',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: IndexedStack(
              index: _currentIndex,
              children: [
                ChatsTab(circle: widget.circle),
                ListsTab(circle: widget.circle),
                BoardTab(circle: widget.circle),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (index) => setState(() => _currentIndex = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.chat_bubble_outline_rounded),
            selectedIcon: Icon(Icons.chat_bubble_rounded),
            label: 'Chats',
          ),
          NavigationDestination(
            icon: Icon(Icons.checklist_rounded),
            selectedIcon: Icon(Icons.checklist_rtl_rounded),
            label: 'Lists',
          ),
          NavigationDestination(
            icon: Icon(Icons.push_pin_outlined),
            selectedIcon: Icon(Icons.push_pin_rounded),
            label: 'Board',
          ),
        ],
      ),
    );
  }
}
