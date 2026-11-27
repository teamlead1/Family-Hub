import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/widgets/user_avatar.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../circle/domain/circle.dart';
import '../../circle/presentation/circle_providers.dart';
import '../domain/chat_message.dart';
import 'chat_providers.dart';
import 'chat_room_screen.dart';

/// Chats tab displaying the Family Room group chat and 1-on-1 member DMs.
class ChatsTab extends ConsumerWidget {
  const ChatsTab({super.key, required this.circle});

  final Circle circle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentUserId = ref.watch(currentUserProvider)?.id;
    final membersAsync = ref.watch(circleMembersProvider(circle.id));
    final messagesAsync = ref.watch(circleMessagesStreamProvider(circle.id));

    return membersAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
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
        final messages = messagesAsync.valueOrNull ?? const <ChatMessage>[];
        final otherMembers =
            members.where((m) => m.userId != currentUserId).toList();

        final roomMessages =
            messages.where((m) => m.receiverId == null).toList();
        final roomLast = roomMessages.isEmpty ? null : roomMessages.last;
        final roomUnread = roomMessages
            .where((m) => !m.isRead && m.senderId != currentUserId)
            .length;

        return RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(circleMembersProvider(circle.id));
          },
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              _ChatListTile(
                title: 'Family Room',
                subtitle: _messagePreview(roomLast) ??
                    'Group chat for everyone in ${circle.name}',
                timestamp: roomLast?.createdAt,
                unreadCount: roomUnread,
                leading: CircleAvatar(
                  backgroundColor:
                      Theme.of(context).colorScheme.primaryContainer,
                  child: Icon(
                    Icons.groups_rounded,
                    color: Theme.of(context).colorScheme.onPrimaryContainer,
                  ),
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ChatRoomScreen(
                      circle: circle,
                      title: 'Family Room',
                    ),
                  ),
                ),
              ),
              const Divider(height: 16, indent: 16, endIndent: 16),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Text(
                  'Direct Messages (${otherMembers.length})',
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ),
              if (otherMembers.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'Share invite code ${circle.inviteCode} so family members can join and chat 1-on-1.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                )
              else
                ...otherMembers.map((member) {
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

                  return _ChatListTile(
                    title: displayName,
                    subtitle: _messagePreview(lastDm) ??
                        'Start a private conversation',
                    timestamp: lastDm?.createdAt,
                    unreadCount: unreadDm,
                    leading: UserAvatar(
                      displayName: displayName,
                      avatarUrl: member.profile.avatarUrl,
                    ),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ChatRoomScreen(
                          circle: circle,
                          title: displayName,
                          peerUserId: member.userId,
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

String? _messagePreview(ChatMessage? message) {
  if (message == null) return null;
  final text = message.content.trim();
  if (text.isNotEmpty) return text;
  if (message.imageUrl != null && message.imageUrl!.isNotEmpty) {
    return '📷 Photo';
  }
  return null;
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
    final timeFormat = DateFormat.jm();

    return ListTile(
      leading: leading,
      title: Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (timestamp != null)
            Text(
              timeFormat.format(timestamp!),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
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
