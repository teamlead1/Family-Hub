import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/navigation/app_page_route.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/domain/profile.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../calls/presentation/call_screen.dart';
import '../../chats/data/presence_service.dart';
import '../../chats/presentation/chat_room_screen.dart';
import '../domain/circle.dart';
import 'circle_providers.dart';

/// Displays a circle member's profile photo, live online status, role badge,
/// phone number (if available), and quick Call / Message actions.
class MemberProfileScreen extends ConsumerWidget {
  const MemberProfileScreen({
    super.key,
    required this.circle,
    required this.userId,
    this.initialMember,
    this.initialProfile,
    this.openedFromDm = false,
  });

  final Circle circle;
  final String userId;
  final CircleMember? initialMember;
  final Profile? initialProfile;
  final bool openedFromDm;

  void _startCall(
    BuildContext context, {
    required Circle liveCircle,
    required String displayName,
    required String callType,
    String? avatarUrl,
  }) {
    HapticFeedback.lightImpact();
    Navigator.of(context).push(
      AppPageRoute<void>(
        builder: (_) => CallScreen(
          circleId: liveCircle.id,
          peerUserId: userId,
          peerName: displayName,
          peerAvatarUrl: avatarUrl,
          callType: callType,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final liveCircle = ref.watch(circleByIdProvider(circle.id)) ?? circle;
    final currentUserId = ref.watch(currentUserProvider)?.id;
    final isMe = currentUserId == userId;
    final currentProfile = ref.watch(currentProfileProvider).valueOrNull;
    final members =
        ref.watch(circleMembersProvider(liveCircle.id)).valueOrNull ??
            const <CircleMember>[];
    final presence = ref.watch(circlePresenceProvider(liveCircle.id));

    CircleMember? member = initialMember;
    for (final m in members) {
      if (m.userId == userId) {
        member = m;
        break;
      }
    }

    final profile = isMe
        ? (currentProfile ?? member?.profile ?? initialProfile)
        : (member?.profile ?? initialProfile);
    final rawName = profile?.displayName.trim() ?? '';
    final displayName = rawName.isNotEmpty ? rawName : 'Family Member';
    final phone = profile?.phone?.trim();
    final hasPhone = phone != null && phone.isNotEmpty;
    final isOnline = presence.isUserOnline(userId);
    final isAdmin = member?.role == 'admin';
    final isCreator = userId == liveCircle.createdBy;
    final hasPublicKey = (profile?.publicKey?.trim().isNotEmpty ?? false);

    return Scaffold(
      appBar: AppBar(title: const Text('Member Info')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
        children: [
          Card(
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 26, 20, 22),
              child: Column(
                children: [
                  UserAvatar(
                    displayName: displayName,
                    avatarUrl: profile?.avatarUrl,
                    seed: userId,
                    radius: 54,
                    showOnlineIndicator: true,
                    isOnline: isOnline,
                    enableViewer: true,
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text(
                          displayName,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (isMe) ...[
                        const SizedBox(width: 8),
                        Text(
                          '(You)',
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: isAdmin
                              ? scheme.primaryContainer
                              : scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isAdmin
                                ? scheme.primary.withValues(alpha: 0.35)
                                : scheme.outlineVariant.withValues(alpha: 0.5),
                          ),
                        ),
                        child: Text(
                          isAdmin ? 'Admin' : 'Member',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: isAdmin
                                ? scheme.onPrimaryContainer
                                : scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: isOnline
                              ? const Color(0xFF22C55E).withValues(alpha: 0.14)
                              : scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: isOnline
                                    ? const Color(0xFF22C55E)
                                    : scheme.outline,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              isOnline ? 'Online' : 'Offline',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: isOnline
                                    ? const Color(0xFF16A34A)
                                    : scheme.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (!isMe) ...[
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: _QuickActionButton(
                            icon: Icons.call_rounded,
                            label: 'Audio',
                            onTap: () => _startCall(
                              context,
                              liveCircle: liveCircle,
                              displayName: displayName,
                              callType: 'audio',
                              avatarUrl: profile?.avatarUrl,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _QuickActionButton(
                            icon: Icons.videocam_rounded,
                            label: 'Video',
                            onTap: () => _startCall(
                              context,
                              liveCircle: liveCircle,
                              displayName: displayName,
                              callType: 'video',
                              avatarUrl: profile?.avatarUrl,
                            ),
                          ),
                        ),
                        if (!openedFromDm) ...[
                          const SizedBox(width: 10),
                          Expanded(
                            child: _QuickActionButton(
                              icon: Icons.chat_bubble_rounded,
                              label: 'Message',
                              onTap: () {
                                HapticFeedback.lightImpact();
                                Navigator.of(context).push(
                                  AppPageRoute<void>(
                                    builder: (_) => ChatRoomScreen(
                                      circle: liveCircle,
                                      title: displayName,
                                      peerUserId: userId,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                if (hasPhone) ...[
                  ListTile(
                    leading: Icon(Icons.phone_outlined, color: scheme.primary),
                    title: const Text(
                      'Phone Number',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(phone),
                    trailing: IconButton(
                      tooltip: 'Copy Phone Number',
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: phone));
                        HapticFeedback.selectionClick();
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Phone number copied.'),
                          ),
                        );
                      },
                    ),
                  ),
                  const Divider(height: 1, indent: 56, endIndent: 16),
                ],
                ListTile(
                  leading: Icon(Icons.groups_outlined, color: scheme.primary),
                  title: Text(
                    liveCircle.name,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    isCreator
                        ? 'Group creator · Admin'
                        : (isAdmin ? 'Group admin' : 'Circle member'),
                  ),
                ),
                if (member != null) ...[
                  const Divider(height: 1, indent: 56, endIndent: 16),
                  ListTile(
                    leading: Icon(
                      Icons.calendar_today_outlined,
                      color: scheme.primary,
                    ),
                    title: const Text(
                      'Joined Circle',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      DateFormat.yMMMd().format(member.joinedAt.toLocal()),
                    ),
                  ),
                ],
                const Divider(height: 1, indent: 56, endIndent: 16),
                ListTile(
                  leading: Icon(
                    Icons.lock_outline_rounded,
                    color: scheme.primary,
                  ),
                  title: const Text(
                    'End-to-End Encryption',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    hasPublicKey
                        ? 'Encrypted key active for 1-on-1 messages'
                        : 'Pending app update to enable 1-on-1 keys',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickActionButton extends StatelessWidget {
  const _QuickActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Material(
      color: scheme.primaryContainer.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: scheme.primary, size: 22),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onPrimaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
