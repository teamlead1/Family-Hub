import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/navigation/app_page_route.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/notifications/notification_providers.dart';
import '../../../core/security/app_lock_service.dart';
import '../../../core/security/e2ee_service.dart';
import '../../../core/security/recovery_pin_dialog.dart';
import '../../../core/update/app_update_service.dart';
import '../../../core/update/update_dialog.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/domain/profile.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../auth/presentation/edit_profile_screen.dart';
import '../../board/presentation/board_tab.dart';
import '../../calls/domain/call_session.dart';
import '../../calls/data/callkit_service.dart';
import '../../calls/presentation/call_providers.dart';
import '../../calls/presentation/incoming_call_screen.dart';
import '../../chats/data/offline_outbox_service.dart';
import '../../chats/data/presence_service.dart';
import '../../chats/data/share_intent_service.dart';
import '../../chats/presentation/chat_room_screen.dart';
import '../../chats/presentation/chats_tab.dart';
import '../../chats/presentation/share_target_sheet.dart';
import '../../circle/domain/circle.dart';
import '../../circle/presentation/circle_members_screen.dart';
import '../../circle/presentation/circle_providers.dart';
import '../../circle/presentation/widgets/group_avatar.dart';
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
  final Set<String> _handledIncomingCallIds = {};
  bool _isPinDialogOpen = false;
  bool _isShareSheetOpen = false;
  String? _promptedPinForKey;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final callKit = ref.read(callKitServiceProvider);
      callKit.initialize();
      await callKit.checkColdStartActiveCall();
      if (mounted) {
        unawaited(_checkForAppUpdate());
        unawaited(_syncCirclePresence());
        await _initE2eeAndSync();
        unawaited(_maybeHandlePendingShare());
      }
    });
  }

  @override
  void didUpdateWidget(covariant HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.circle.id != widget.circle.id) {
      unawaited(_syncCircleKeys());
      unawaited(_syncCirclePresence());
    }
  }

  Future<void> _syncCirclePresence() async {
    final userId = ref.read(currentUserProvider)?.id;
    if (userId == null) return;
    final profile = ref.read(currentProfileProvider).valueOrNull;
    await ref.read(presenceServiceProvider).syncCirclePresence(
          circleId: widget.circle.id,
          userId: userId,
          displayName: profile?.displayName ?? 'Family Member',
        );
  }

  Future<void> _initE2eeAndSync() async {
    final profile = ref.read(currentProfileProvider).valueOrNull;
    if (profile == null || !mounted) return;
    final e2ee = ref.read(e2eeServiceProvider);
    final e2eeState = await e2ee.initializeForProfile(profile);
    if (!mounted) return;
    if (e2eeState.hasLocalPrivateKey) {
      unawaited(_syncCircleKeys());
    }
    await _maybeHandleE2eeState(profile, e2eeState);
  }

  Future<void> _syncCircleKeys() async {
    await ref
        .read(e2eeServiceProvider)
        .syncMissingMemberCircleKeys(widget.circle.id);
  }

  Future<void> _maybeHandleE2eeState(
    Profile? profile,
    E2eeState e2eeState,
  ) async {
    if (profile == null || !mounted || _isPinDialogOpen) return;
    if (e2eeState.hasLocalPrivateKey) {
      unawaited(_syncCircleKeys());
    }
    if (ref.read(appLockProvider).isLocked ||
        ref.read(isCallScreenOpenProvider)) {
      return;
    }

    final needsAction = e2eeState.status == E2eeStatus.needsPinRestore ||
        e2eeState.status == E2eeStatus.needsPinSetup ||
        e2eeState.status == E2eeStatus.needsKeyReset;
    if (!needsAction) return;

    final promptKey = '${profile.id}:${e2eeState.status.name}';
    if (_promptedPinForKey == promptKey) return;
    _promptedPinForKey = promptKey;
    _isPinDialogOpen = true;

    try {
      switch (e2eeState.status) {
        case E2eeStatus.needsPinRestore:
          final restored =
              await showRestoreRecoveryPinDialog(context, ref, profile);
          if (restored && mounted) {
            unawaited(_syncCircleKeys());
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Encrypted chats unlocked.')),
            );
          }
          break;
        case E2eeStatus.needsPinSetup:
          final saved = await showSetupRecoveryPinDialog(context, ref, profile);
          if (saved && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('6-digit Recovery PIN backup saved.'),
              ),
            );
          }
          break;
        case E2eeStatus.needsKeyReset:
          final reset = await showKeyResetRequiredDialog(context, ref, profile);
          if (reset && mounted) {
            unawaited(_syncCircleKeys());
          }
          break;
        case E2eeStatus.uninitialized:
        case E2eeStatus.ready:
          break;
      }
    } finally {
      _isPinDialogOpen = false;
      unawaited(_maybeHandlePendingShare());
    }
  }

  Future<void> _maybeHandlePendingShare() async {
    if (!mounted || _isShareSheetOpen || _isPinDialogOpen) return;
    if (ref.read(appLockProvider).isLocked ||
        ref.read(isCallScreenOpenProvider)) {
      return;
    }
    final payload = ref.read(pendingShareProvider);
    if (payload == null || payload.isEmpty) return;

    _isShareSheetOpen = true;
    try {
      final sheetContext =
          ref.read(rootNavigatorKeyProvider).currentContext ?? context;
      if (!sheetContext.mounted) return;
      await showShareTargetSheet(
        sheetContext,
        ref,
        circle: widget.circle,
        payload: payload,
      );
    } finally {
      _isShareSheetOpen = false;
    }
  }

  Future<void> _checkForAppUpdate() async {
    if (AppUpdateService.hasCheckedThisSession) return;
    AppUpdateService.hasCheckedThisSession = true;

    final update = await ref.read(appUpdateServiceProvider).checkForUpdate();
    if (!mounted || update == null) return;
    if (ref.read(isCallScreenOpenProvider)) return;

    await showUpdateAvailableDialog(context, info: update);
  }

  Future<void> _signOut() async {
    final notificationService = ref.read(notificationServiceProvider);
    final cache = ref.read(localCacheServiceProvider);
    await ref.read(authRepositoryProvider).signOut(
      beforeSignOut: () async {
        await notificationService.clearTokenForCurrentUser();
        await cache.clearAll();
        await ref.read(presenceServiceProvider).leaveCircle();
        await ref.read(offlineOutboxServiceProvider).clearAll();
        ref.read(pendingShareProvider.notifier).clear();
        ref.read(e2eeServiceProvider).resetInMemorySession();
      },
    );
    await ref.read(activeCircleIdProvider.notifier).setCircleId(null);
  }

  Future<void> _showSwitchCircleSheet() async {
    HapticFeedback.lightImpact();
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
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                ...circles.map((c) {
                  final isActive = c.id == widget.circle.id;
                  return ListTile(
                    leading: GroupAvatar(
                      avatarUrl: c.avatarUrl,
                      radius: 20,
                    ),
                    title: Text(
                      c.name,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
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
                        HapticFeedback.lightImpact();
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
      AppPageRoute<void>(
        builder: (_) => ChatRoomScreen(
          circle: widget.circle,
          title: title,
          peerUserId: target.peerUserId,
        ),
      ),
    );
  }

  Future<void> _handleIncomingCall(CallSession session) async {
    if (!mounted) return;
    if (_handledIncomingCallIds.contains(session.id)) return;
    if (ref.read(isCallScreenOpenProvider)) return;

    _handledIncomingCallIds.add(session.id);
    ref.read(isCallScreenOpenProvider.notifier).state = true;

    String callerName = 'Family Member';
    String? callerAvatarUrl;
    try {
      final members =
          await ref.read(circleMembersProvider(session.circleId).future);
      for (final m in members) {
        if (m.userId == session.callerId) {
          if (m.profile.displayName.trim().isNotEmpty) {
            callerName = m.profile.displayName.trim();
          }
          callerAvatarUrl = m.profile.avatarUrl;
          break;
        }
      }
    } catch (_) {
      // Fallback to generic caller name if offline/cache missed.
    }

    if (!mounted) {
      ref.read(isCallScreenOpenProvider.notifier).state = false;
      return;
    }

    await Navigator.of(context).push(
      AppPageRoute<void>(
        builder: (_) => IncomingCallScreen(
          session: session,
          callerName: callerName,
          callerAvatarUrl: callerAvatarUrl,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isOnline =
        ref.watch(isOnlineProvider.select((v) => v.valueOrNull ?? true));
    final profile = ref.watch(currentProfileProvider).valueOrNull;
    final currentUserId = ref.watch(currentUserProvider)?.id;

    ref.listen<AsyncValue<Profile?>>(currentProfileProvider, (_, next) {
      final loaded = next.valueOrNull;
      if (loaded != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(_initE2eeAndSync());
          unawaited(_syncCirclePresence());
        });
      }
    });

    ref.listen<E2eeState>(e2eeStateProvider, (_, next) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(
          _maybeHandleE2eeState(
            ref.read(currentProfileProvider).valueOrNull,
            next,
          ),
        );
      });
    });

    ref.listen<bool>(appLockProvider.select((s) => s.isLocked), (prev, next) {
      if (prev == true && next == false) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(
            _maybeHandleE2eeState(
              ref.read(currentProfileProvider).valueOrNull,
              ref.read(e2eeStateProvider),
            ),
          );
          unawaited(_maybeHandlePendingShare());
        });
      }
    });

    ref.listen<SharedPayload?>(pendingShareProvider, (_, next) {
      if (next != null && !next.isEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(_maybeHandlePendingShare());
        });
      }
    });

    if (currentUserId != null) {
      ref.listen<AsyncValue<CallSession?>>(
        incomingCallsProvider(currentUserId),
        (_, next) {
          final incoming = next.valueOrNull;
          if (incoming != null) {
            _handleIncomingCall(incoming);
          }
        },
      );
    }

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
        titleSpacing: 16,
        title: InkWell(
          borderRadius: BorderRadius.circular(24),
          onTap: _showSwitchCircleSheet,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.groups_rounded,
                  size: 18,
                  color: scheme.primary,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    widget.circle.name,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 20,
                  color: scheme.onSurfaceVariant,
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
              AppPageRoute<void>(
                builder: (_) => CircleMembersScreen(circle: widget.circle),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Profile & Settings',
            onPressed: () => Navigator.of(context).push(
              AppPageRoute<void>(
                builder: (_) => EditProfileScreen(initialProfile: profile),
              ),
            ),
            icon: UserAvatar(
              displayName: profile?.displayName ?? 'Me',
              avatarUrl: profile?.avatarUrl,
              seed: profile?.id,
              radius: 15,
              enableViewer: false,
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
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: AnimatedOpacity(
              opacity: isOnline ? 0.0 : 1.0,
              duration: const Duration(milliseconds: 180),
              child: isOnline
                  ? const SizedBox.shrink()
                  : Material(
                      color: scheme.surfaceContainerHighest,
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.cloud_off_rounded,
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Offline — showing saved data',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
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
        onDestinationSelected: (index) {
          HapticFeedback.selectionClick();
          setState(() => _currentIndex = index);
        },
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
