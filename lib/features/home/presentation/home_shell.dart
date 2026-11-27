import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/notifications/notification_providers.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../auth/presentation/edit_profile_screen.dart';
import '../../board/presentation/board_tab.dart';
import '../../chats/presentation/chat_room_screen.dart';
import '../../chats/presentation/chats_tab.dart';
import '../../circle/domain/circle.dart';
import '../../circle/presentation/circle_members_screen.dart';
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
    await ref.read(activeCircleIdProvider.notifier).setCircleId(null);
  }

  Future<void> _showSwitchCircleSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => Consumer(
        builder: (context, ref, _) {
          final circles =
              ref.watch(userCirclesProvider).valueOrNull ?? [widget.circle];

          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                  child: Text(
                    'Switch Circle',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                ),
                ...circles.map((c) {
                  final isActive = c.id == widget.circle.id;
                  return ListTile(
                    leading: const Icon(Icons.groups_rounded),
                    title: Text(c.name),
                    subtitle: Text('Code: ${c.inviteCode}'),
                    trailing: isActive
                        ? Icon(
                            Icons.check_circle_rounded,
                            color: Theme.of(context).colorScheme.primary,
                          )
                        : null,
                    onTap: () async {
                      Navigator.pop(sheetContext);
                      if (!isActive) {
                        await ref
                            .read(activeCircleIdProvider.notifier)
                            .setCircleId(c.id);
                      }
                    },
                  );
                }),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.group_add_outlined),
                  title: const Text('Create New Circle'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _promptCreateOrJoinCircle(isCreate: true);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.vpn_key_outlined),
                  title: const Text('Join Circle with Code'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _promptCreateOrJoinCircle(isCreate: false);
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _promptCreateOrJoinCircle({required bool isCreate}) async {
    final controller = TextEditingController();
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(isCreate ? 'Create New Circle' : 'Join Circle with Code'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: isCreate ? null : 6,
          textCapitalization: isCreate
              ? TextCapitalization.words
              : TextCapitalization.characters,
          decoration: InputDecoration(
            labelText:
                isCreate ? 'Circle Name' : '6-Character Invite Code',
            counterText: '',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: Text(isCreate ? 'Create' : 'Join'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (value == null || value.isEmpty || !mounted) return;

    try {
      final repo = ref.read(circleRepositoryProvider);
      final circle = isCreate
          ? await repo.createCircle(value)
          : await repo.joinCircleByCode(value);
      await ref.read(activeCircleIdProvider.notifier).setCircleId(circle.id);
      ref.invalidate(userCirclesProvider);
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix:
            isCreate ? 'Could not create circle' : 'Could not join circle',
      );
    }
  }

  Future<void> _openNotificationTarget(NotificationChatTarget target) async {
    String title = 'Family Room';
    if (target.peerUserId != null) {
      final members =
          await ref.read(circleMembersProvider(widget.circle.id).future);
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
    final profile = ref.watch(currentProfileProvider).valueOrNull;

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
        title: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: _showSwitchCircleSheet,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        widget.circle.name,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 2),
                    const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
                  ],
                ),
                Text(
                  '${titles[_currentIndex]} • Code: ${widget.circle.inviteCode}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Circle Members',
            icon: const Icon(Icons.group_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => CircleMembersScreen(circle: widget.circle),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Copy Invite Code',
            icon: const Icon(Icons.copy_rounded),
            onPressed: _copyInviteCode,
          ),
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: IconButton(
              tooltip: 'Edit Profile',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => EditProfileScreen(initialProfile: profile),
                ),
              ),
              icon: UserAvatar(
                displayName: profile?.displayName ?? 'Me',
                avatarUrl: profile?.avatarUrl,
                radius: 15,
              ),
            ),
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
