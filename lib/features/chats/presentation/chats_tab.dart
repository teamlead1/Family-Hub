import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/navigation/app_page_route.dart';
import '../../../core/widgets/empty_state_view.dart';
import '../../../core/widgets/pressable_scale.dart';
import '../../../core/widgets/realtime_error_view.dart';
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

/// Chats tab displaying the Family Room hero card, 1-on-1 member DMs, and
/// local E2EE-safe search across decrypted messages.
class ChatsTab extends ConsumerStatefulWidget {
  const ChatsTab({super.key, required this.circle});

  final Circle circle;

  @override
  ConsumerState<ChatsTab> createState() => _ChatsTabState();
}

class _ChatsTabState extends ConsumerState<ChatsTab> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() {
      final next = _searchController.text.trim();
      if (next != _searchQuery) {
        setState(() => _searchQuery = next);
      }
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final currentUserId = ref.watch(currentUserProvider)?.id;
    final currentProfile = ref.watch(currentProfileProvider).valueOrNull;
    final liveCircle =
        ref.watch(circleByIdProvider(widget.circle.id)) ?? widget.circle;
    final membersAsync = ref.watch(circleMembersProvider(liveCircle.id));
    final presence = ref.watch(circlePresenceProvider(liveCircle.id));
    final messages =
        ref.watch(decryptedCircleMessagesProvider(liveCircle.id)).valueOrNull ??
            const <ChatMessage>[];

    return membersAsync.when(
      loading: () => const ChatsSkeletonView(),
      error: (error, _) => RealtimeErrorView(
        error: error,
        fallbackTitle: 'Could not load chats',
        onReconnect: () async {
          ref.invalidate(circleMembersProvider(liveCircle.id));
          ref.invalidate(circleMessagesStreamProvider(liveCircle.id));
          ref.invalidate(circleKeysStreamProvider(liveCircle.id));
          ref.invalidate(decryptedCircleMessagesProvider(liveCircle.id));
        },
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
          presenceRoomKey(circleId: liveCircle.id),
          excludeUserId: currentUserId,
        );
        final roomSubtitle = roomTyping.isNotEmpty
            ? (roomTyping.length == 1
                ? '${roomTyping.first.displayName} is typing...'
                : '${roomTyping.length} people are typing...')
            : (_messagePreview(roomLast) ??
                'Group chat for everyone in ${liveCircle.name}');

        final memberById = {for (final m in members) m.userId: m};
        final lowerQuery = _searchQuery.toLowerCase();
        final searchResults = lowerQuery.isEmpty
            ? const <ChatMessage>[]
            : (messages.where((m) {
                final textMatch = m.content.toLowerCase().contains(lowerQuery);
                final fileMatch =
                    ((m.attachmentMeta?['file_name'] as String?) ?? '')
                        .toLowerCase()
                        .contains(lowerQuery);
                if (!textMatch && !fileMatch) return false;
                if (m.receiverId == null) return true;
                return m.senderId == currentUserId ||
                    m.receiverId == currentUserId;
              }).toList()
              ..sort((a, b) => b.createdAt.compareTo(a.createdAt)));

        return RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(circleMembersProvider(liveCircle.id));
            ref.invalidate(userCirclesProvider);
          },
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: TextField(
                  controller: _searchController,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Search messages in ${liveCircle.name}...',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close_rounded),
                            onPressed: _searchController.clear,
                          )
                        : null,
                  ),
                ),
              ),
              if (lowerQuery.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
                  child: Text(
                    '${searchResults.length} ${searchResults.length == 1 ? 'result' : 'results'} (searched locally on-device)',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (searchResults.isEmpty)
                  const EmptyStateView(
                    icon: Icons.search_off_rounded,
                    title: 'No matching messages',
                    subtitle: 'Try a different keyword across your decrypted chats.',
                  )
                else
                  ...searchResults.map((msg) {
                    final isDm = msg.receiverId != null;
                    final dmPeerId = !isDm
                        ? null
                        : (msg.senderId == currentUserId
                            ? msg.receiverId
                            : msg.senderId);
                    final dmPeer = dmPeerId != null ? memberById[dmPeerId] : null;
                    final dmPeerName = (dmPeer?.profile.displayName.trim().isNotEmpty ?? false)
                        ? dmPeer!.profile.displayName.trim()
                        : 'Direct Message';
                    final roomTitle = isDm ? dmPeerName : 'Family Room';

                    final isMe = msg.senderId == currentUserId;
                    final senderMember = memberById[msg.senderId];
                    final senderProfile = isMe
                        ? (currentProfile ?? senderMember?.profile)
                        : senderMember?.profile;
                    final rawSenderName = senderProfile?.displayName.trim() ?? '';
                    final senderName = isMe
                        ? 'You'
                        : (rawSenderName.isNotEmpty ? rawSenderName : 'Member');

                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: ListTile(
                        leading: UserAvatar(
                          displayName: senderName,
                          avatarUrl: senderProfile?.avatarUrl,
                          seed: msg.senderId,
                          radius: 20,
                          enableViewer: false,
                        ),
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                '$senderName · $roomTitle',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              DateFormat.MMMd().format(msg.createdAt),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        subtitle: _SearchSnippetText(
                          text: msg.content.isNotEmpty
                              ? msg.content
                              : ((msg.attachmentMeta?['file_name'] as String?) ??
                                  'Attachment'),
                          query: _searchQuery,
                        ),
                        onTap: () => Navigator.of(context).push(
                          AppPageRoute<void>(
                            builder: (_) => ChatRoomScreen(
                              circle: liveCircle,
                              title: roomTitle,
                              peerUserId: dmPeerId,
                              initialSearchQuery: _searchQuery,
                              initialTargetMessageId: msg.id,
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
              ] else ...[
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
                          builder: (_) =>
                              AddFromContactsScreen(circle: liveCircle),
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
                      'Share invite code ${liveCircle.inviteCode} so family members can join and message 1-on-1.',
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
                      circleId: liveCircle.id,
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
                                  circle: liveCircle,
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
      if (message.attachmentMeta?['voice_note'] == true) {
        return '🎤 Voice note';
      }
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

class _SearchSnippetText extends StatelessWidget {
  const _SearchSnippetText({
    required this.text,
    required this.query,
  });

  final String text;
  final String query;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final baseStyle = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final lowerText = text.toLowerCase();
    final lowerQuery = query.toLowerCase();
    final matchIdx = lowerText.indexOf(lowerQuery);
    if (matchIdx == -1) {
      return Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: baseStyle,
      );
    }

    final startCut = matchIdx > 24 ? matchIdx - 24 : 0;
    final prefix = startCut > 0 ? '...${text.substring(startCut, matchIdx)}' : text.substring(0, matchIdx);
    final matched = text.substring(matchIdx, matchIdx + query.length);
    final suffix = text.substring(matchIdx + query.length);

    return Text.rich(
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      TextSpan(
        style: baseStyle,
        children: [
          TextSpan(text: prefix),
          TextSpan(
            text: matched,
            style: baseStyle?.copyWith(
              color: theme.colorScheme.onSurface,
              backgroundColor: Colors.amber.withValues(alpha: 0.45),
              fontWeight: FontWeight.w700,
            ),
          ),
          TextSpan(text: suffix),
        ],
      ),
    );
  }
}
