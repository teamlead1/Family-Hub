import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/navigation/app_page_route.dart';
import '../../../core/widgets/empty_state_view.dart';
import '../../../core/widgets/pressable_scale.dart';
import '../../../core/widgets/shimmer_box.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../circle/domain/circle.dart';
import '../../circle/presentation/add_from_contacts_screen.dart';
import '../../circle/presentation/circle_providers.dart';
import '../../circle/presentation/widgets/group_avatar.dart';
import '../data/presence_service.dart';
import '../domain/chat_message.dart';
import 'chat_providers.dart';
import 'chat_room_screen.dart';

/// Chats tab displaying the Family Room hero card and 1-on-1 member DMs.
class ChatsTab extends ConsumerWidget {
  const ChatsTab({super.key, required this.circle});

  final Circle circle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final currentUserId = ref.watch(currentUserProvider)?.id;
    final liveCircle = ref.watch(circleByIdProvider(circle.id)) ?? circle;
    final membersAsync = ref.watch(circleMembersProvider(liveCircle.id));
    final presence = ref.watch(circlePresenceProvider(liveCircle.id));
    final messages =
        ref.watch(decryptedCircleMessagesProvider(liveCircle.id)).valueOrNull ??
            const <ChatMessage>[];

    return membersAsync.when(
      loading: () => const ChatsSkeletonView(),
      error: (error, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Failed to load members: $error'),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () =>
                    ref.invalidate(circleMembersProvider(circle.id)),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
      data: (members) {
        final otherMembers =
            members.where((m) => m.userId != currentUserId).toList();

        final roomMessages =
            messages.where((m) => m.receiverId == null).toList();
        final roomLast = roomMessages.isEmpty ? null : roomMessages.last;
        final roomUnread = roomMessages
            .where((m) => !m.isRead && m.senderId != currentUserId)
            .length;
        final roomTyping = presence.typingInRoom(
          presenceRoomKey(circleId: circle.id),
          excludeUserId: currentUserId,
        );
        final roomSubtitle = roomTyping.isNotEmpty
            ? (roomTyping.length == 1
                ? '${roomTyping.first.displayName} is typing...'
                : '${roomTyping.length} people are typing...')
            : (_messagePreview(roomLast) ??
                'Group chat for everyone in ${liveCircle.name}');

        return RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(circleMembersProvider(liveCircle.id));
            ref.invalidate(userCirclesProvider);
          },
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              StaggeredFadeSlide(
                index: 0,
                child: PressableScale(
                  child: _FamilyRoomHeroCard(
                    circleName: liveCircle.name,
                    avatarUrl: liveCircle.avatarUrl,
                    subtitle: roomSubtitle,
                    timestamp: roomLast?.createdAt,
                    unreadCount: roomUnread,
                    onTap: () => Navigator.of(context).push(
                      AppPageRoute<void>(
                        builder: (_) => ChatRoomScreen(
                          circle: liveCircle,
                          title: 'Family Room',
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Direct Messages (${otherMembers.length})',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => Navigator.of(context).push(
                        AppPageRoute<void>(
                          builder: (_) => AddFromContactsScreen(circle: circle),
                        ),
                      ),
                      icon: const Icon(
                        Icons.person_add_alt_1_rounded,
                        size: 18,
                      ),
                      label: const Text('Add Contacts'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              if (otherMembers.isEmpty)
                EmptyStateView(
                  icon: Icons.person_add_alt_1_rounded,
                  title: 'No other members yet',
                  subtitle:
                      'Share invite code ${circle.inviteCode} so family members can join and message 1-on-1.',
                )
              else
                ...List.generate(otherMembers.length, (index) {
                  final member = otherMembers[index];
                  final dmMessages = messages.where((m) {
                    return (m.senderId == currentUserId &&
                            m.receiverId == member.userId) ||
                        (m.senderId == member.userId &&
                            m.receiverId == currentUserId);
                  }).toList();
                  final lastDm = dmMessages.isEmpty ? null : dmMessages.last;
                  final unreadDm = dmMessages
                      .where((m) => !m.isRead && m.senderId == member.userId)
                      .length;
                  final displayName = member.profile.displayName.isNotEmpty
                      ? member.profile.displayName
                      : 'Family Member';
                  final isMemberOnline = presence.isUserOnline(member.userId);
                  final dmTyping = presence.typingInRoom(
                    presenceRoomKey(
                      circleId: circle.id,
                      peerUserId: member.userId,
                      currentUserId: currentUserId,
                    ),
                    excludeUserId: currentUserId,
                  );
                  final dmSubtitle = dmTyping.isNotEmpty
                      ? 'Typing...'
                      : (_messagePreview(lastDm) ??
                          'Start a private conversation');

                  return StaggeredFadeSlide(
                    index: index + 1,
                    child: PressableScale(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Card(
                          child: _ChatListTile(
                            title: displayName,
                            subtitle: dmSubtitle,
                            timestamp: lastDm?.createdAt,
                            unreadCount: unreadDm,
                            leading: UserAvatar(
                              displayName: displayName,
                              avatarUrl: member.profile.avatarUrl,
                              seed: member.userId,
                              radius: 22,
                              showOnlineIndicator: true,
                              isOnline: isMemberOnline,
                            ),
                            onTap: () => Navigator.of(context).push(
                              AppPageRoute<void>(
                                builder: (_) => ChatRoomScreen(
                                  circle: circle,
                                  title: displayName,
                                  peerUserId: member.userId,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }),
            ],
          ),
        );
      },
    );
  }
}

class _FamilyRoomHeroCard extends StatelessWidget {
  const _FamilyRoomHeroCard({
    required this.circleName,
    required this.subtitle,
    required this.unreadCount,
    required this.onTap,
    this.avatarUrl,
    this.timestamp,
  });

  final String circleName;
  final String? avatarUrl;
  final String subtitle;
  final int unreadCount;
  final VoidCallback onTap;
  final DateTime? timestamp;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final timeFormat = DateFormat.jm();

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: LinearGradient(
              colors: [
                scheme.primaryContainer.withValues(alpha: 0.65),
                scheme.secondaryContainer.withValues(alpha: 0.45),
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            border: Border.all(
              color: scheme.primary.withValues(alpha: 0.25),
            ),
          ),
          child: Row(
            children: [
              GroupAvatar(
                avatarUrl: avatarUrl,
                radius: 25,
                borderRadius: BorderRadius.circular(16),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Family Room',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.primary.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            circleName,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (timestamp != null)
                    Text(
                      timeFormat.format(timestamp!),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  if (unreadCount > 0) ...[
                    const SizedBox(height: 6),
                    Badge.count(count: unreadCount),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String? _messagePreview(ChatMessage? message) {
  if (message == null) return null;
  final text = message.content.trim();
  if (text.isNotEmpty) return text;
  switch (message.attachmentType) {
    case 'video':
      return '🎥 Video';
    case 'audio':
      return '🎵 Audio';
    case 'file':
      return '📄 File';
    case 'location':
      return '📍 Location';
    case 'contact':
      return '👤 Contact';
    case 'image':
      return '📷 Photo';
    default:
      if (message.imageUrl != null && message.imageUrl!.isNotEmpty) {
        return '📷 Photo';
      }
      return null;
  }
}

class _ChatListTile extends StatelessWidget {
  const _ChatListTile({
    required this.title,
    required this.subtitle,
    required this.leading,
    required this.onTap,
    this.timestamp,
    this.unreadCount = 0,
  });

  final String title;
  final String subtitle;
  final Widget leading;
  final VoidCallback onTap;
  final DateTime? timestamp;
  final int unreadCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final timeFormat = DateFormat.jm();

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      leading: leading,
      title: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (timestamp != null)
            Text(
              timeFormat.format(timestamp!),
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          if (unreadCount > 0) ...[
            const SizedBox(height: 4),
            Badge.count(count: unreadCount),
          ],
        ],
      ),
      onTap: onTap,
    );
  }
}
