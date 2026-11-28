import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../../core/network/connectivity_providers.dart';
import '../../../core/notifications/notification_providers.dart';
import '../../../core/widgets/empty_state_view.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../circle/domain/circle.dart';
import '../../circle/presentation/circle_providers.dart';
import '../domain/chat_message.dart';
import 'chat_providers.dart';

/// Real-time chat room for either Family Room (`peerUserId == null`) or 1-on-1 DM.
class ChatRoomScreen extends ConsumerStatefulWidget {
  const ChatRoomScreen({
    super.key,
    required this.circle,
    required this.title,
    this.peerUserId,
  });

  final Circle circle;
  final String title;
  final String? peerUserId;

  @override
  ConsumerState<ChatRoomScreen> createState() => _ChatRoomScreenState();
}

class _ChatRoomScreenState extends ConsumerState<ChatRoomScreen> {
  static const _deleteWindow = Duration(minutes: 5);

  final _messageController = TextEditingController();
  final _scrollController = ScrollController();
  final _imagePicker = ImagePicker();
  final Set<String> _markedIds = {};
  bool _isSending = false;
  bool _isUploadingImage = false;
  bool _hasText = false;
  bool _showScrollToBottom = false;
  late final StateController<String?> _activeRoomController;
  late final String _roomKey;

  @override
  void initState() {
    super.initState();
    _roomKey = '${widget.circle.id}:${widget.peerUserId ?? 'room'}';
    _activeRoomController = ref.read(activeChatRoomKeyProvider.notifier);
    _messageController.addListener(_onTextChanged);
    _scrollController.addListener(_onScrollChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _activeRoomController.state = _roomKey;
      }
    });
  }

  @override
  void dispose() {
    if (_activeRoomController.state == _roomKey) {
      _activeRoomController.state = null;
    }
    _messageController.removeListener(_onTextChanged);
    _scrollController.removeListener(_onScrollChanged);
    _messageController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    final hasText = _messageController.text.trim().isNotEmpty;
    if (hasText != _hasText) {
      setState(() => _hasText = hasText);
    }
  }

  void _onScrollChanged() {
    if (!_scrollController.hasClients) return;
    final distanceFromBottom = _scrollController.position.maxScrollExtent -
        _scrollController.position.pixels;
    final shouldShow = distanceFromBottom > 180;
    if (shouldShow != _showScrollToBottom) {
      setState(() => _showScrollToBottom = shouldShow);
    }
  }

  List<ChatMessage> _filterMessages(
    List<ChatMessage> allMessages,
    String? currentUserId,
  ) {
    if (widget.peerUserId == null) {
      return allMessages.where((m) => m.receiverId == null).toList();
    }
    final peerId = widget.peerUserId!;
    return allMessages.where((m) {
      return (m.senderId == currentUserId && m.receiverId == peerId) ||
          (m.senderId == peerId && m.receiverId == currentUserId);
    }).toList();
  }

  void _markUnreadAsRead(List<ChatMessage> visible, String? currentUserId) {
    if (currentUserId == null) return;
    final toMark = visible
        .where(
          (m) =>
              !m.isRead &&
              m.senderId != currentUserId &&
              !_markedIds.contains(m.id),
        )
        .map((m) => m.id)
        .toList();

    if (toMark.isEmpty) return;
    _markedIds.addAll(toMark);
    ref
        .read(chatRepositoryProvider)
        .markMessagesAsRead(toMark)
        .catchError((_) {});
  }

  Future<void> _send() async {
    final text = _messageController.text.trim();
    if (text.isEmpty || _isSending || _isUploadingImage) return;

    HapticFeedback.lightImpact();
    setState(() => _isSending = true);
    _messageController.clear();

    try {
      await ref.read(chatRepositoryProvider).sendMessage(
            circleId: widget.circle.id,
            content: text,
            receiverId: widget.peerUserId,
          );
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      _messageController.text = text;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Failed to send message',
      );
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future<void> _showImageSourceSheet() async {
    if (_isUploadingImage) return;

    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Camera'),
              onTap: () => Navigator.pop(context, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Gallery'),
              onTap: () => Navigator.pop(context, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );

    if (source != null) {
      await _pickAndUploadImage(source);
    }
  }

  Future<void> _pickAndUploadImage(ImageSource source) async {
    final picked = await _imagePicker.pickImage(
      source: source,
      maxWidth: 1280,
      maxHeight: 1280,
      imageQuality: 75,
    );
    if (picked == null || !mounted) return;

    HapticFeedback.lightImpact();
    final caption = _messageController.text.trim();
    if (caption.isNotEmpty) {
      _messageController.clear();
    }

    setState(() => _isUploadingImage = true);
    try {
      await ref.read(chatRepositoryProvider).uploadAndSendImage(
            circleId: widget.circle.id,
            file: File(picked.path),
            receiverId: widget.peerUserId,
            caption: caption,
          );
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      if (caption.isNotEmpty && _messageController.text.isEmpty) {
        _messageController.text = caption;
      }
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Failed to upload image',
      );
    } finally {
      if (mounted) setState(() => _isUploadingImage = false);
    }
  }

  Future<void> _showMessageOptions(ChatMessage message) async {
    HapticFeedback.mediumImpact();
    final remaining = _deleteWindow - DateTime.now().difference(message.createdAt);
    final canDelete = remaining > Duration.zero;
    final minsLeft = remaining.inMinutes;
    final timeLeftLabel = minsLeft >= 1 ? '${minsLeft}m left' : '<1m left';

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (canDelete)
                ListTile(
                  leading: Icon(
                    Icons.delete_outline_rounded,
                    color: scheme.error,
                  ),
                  title: Text(
                    'Delete Message ($timeLeftLabel)',
                    style: TextStyle(
                      color: scheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _confirmDeleteMessage(message);
                  },
                )
              else
                ListTile(
                  enabled: false,
                  leading: Icon(
                    Icons.info_outline_rounded,
                    color: scheme.onSurfaceVariant,
                  ),
                  title: Text(
                    'Messages can only be deleted within 5 minutes',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmDeleteMessage(ChatMessage message) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Message?'),
        content: const Text(
          'This message will be permanently removed for everyone in the chat.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await ref.read(chatRepositoryProvider).deleteMessage(message);
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Could not delete message',
      );
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  bool _isSameCalendarDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  String _formatDateDivider(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(date.year, date.month, date.day);
    final diffDays = today.difference(target).inDays;

    if (diffDays == 0) return 'Today';
    if (diffDays == 1) return 'Yesterday';
    return DateFormat('MMM d').format(date);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final currentUserId = ref.watch(currentUserProvider)?.id;
    final currentProfile = ref.watch(currentProfileProvider).valueOrNull;
    final members =
        ref.watch(circleMembersProvider(widget.circle.id)).valueOrNull ??
            const [];
    final memberMap = {for (final m in members) m.userId: m};
    final messagesAsync =
        ref.watch(circleMessagesStreamProvider(widget.circle.id));
    final isGroupChat = widget.peerUserId == null;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title),
            Text(
              isGroupChat ? widget.circle.name : 'Direct Message',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          if (_isUploadingImage) const LinearProgressIndicator(minHeight: 3),
          Expanded(
            child: Stack(
              children: [
                messagesAsync.when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (error, _) => Center(
                    child: Text('Error loading messages: $error'),
                  ),
                  data: (allMessages) {
                    final messages =
                        _filterMessages(allMessages, currentUserId);
                    _markUnreadAsRead(messages, currentUserId);

                    if (messages.isEmpty) {
                      return EmptyStateView(
                        icon: Icons.chat_bubble_outline_rounded,
                        title: 'No messages yet',
                        subtitle: isGroupChat
                            ? 'Break the ice and say hello to ${widget.circle.name}!'
                            : 'Start your private conversation with ${widget.title}.',
                      );
                    }

                    return ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 16,
                      ),
                      itemCount: messages.length,
                      itemBuilder: (context, index) {
                        final msg = messages[index];
                        final prev = index > 0 ? messages[index - 1] : null;
                        final showDateDivider = prev == null ||
                            !_isSameCalendarDay(prev.createdAt, msg.createdAt);
                        final isGroupedWithPrevious = prev != null &&
                            !showDateDivider &&
                            prev.senderId == msg.senderId &&
                            msg.createdAt.difference(prev.createdAt) <
                                const Duration(minutes: 2);

                        final isMe = msg.senderId == currentUserId;
                        final sender = memberMap[msg.senderId];
                        final resolvedProfile =
                            isMe ? (currentProfile ?? sender?.profile) : sender?.profile;
                        final rawName =
                            resolvedProfile?.displayName.trim() ?? '';
                        final senderName =
                            rawName.isNotEmpty ? rawName : 'Family Member';

                        return _AnimatedMessageEntry(
                          key: ValueKey(msg.id),
                          child: Column(
                            children: [
                              if (showDateDivider)
                                _DateDividerPill(
                                  label: _formatDateDivider(msg.createdAt),
                                ),
                              SizedBox(height: isGroupedWithPrevious ? 2 : 8),
                              GestureDetector(
                                onLongPress: isMe
                                    ? () => _showMessageOptions(msg)
                                    : null,
                                child: _MessageBubble(
                                  message: msg,
                                  isMe: isMe,
                                  showGroupIdentity: isGroupChat,
                                  senderName: senderName,
                                  senderSeed: msg.senderId,
                                  senderAvatarUrl: resolvedProfile?.avatarUrl,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
                Positioned(
                  right: 16,
                  bottom: 12,
                  child: IgnorePointer(
                    ignoring: !_showScrollToBottom,
                    child: AnimatedScale(
                      scale: _showScrollToBottom ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutBack,
                      child: AnimatedOpacity(
                        opacity: _showScrollToBottom ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 160),
                        child: FloatingActionButton.small(
                          heroTag: 'scroll_to_bottom',
                          onPressed: _scrollToBottom,
                          tooltip: 'Jump to latest',
                          child: const Icon(Icons.keyboard_arrow_down_rounded),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Send photo',
                      onPressed:
                          _isUploadingImage ? null : _showImageSourceSheet,
                      icon: Icon(
                        Icons.add_photo_alternate_outlined,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    Expanded(
                      child: TextField(
                        controller: _messageController,
                        textCapitalization: TextCapitalization.sentences,
                        minLines: 1,
                        maxLines: 4,
                        onSubmitted: (_) => _send(),
                        decoration: const InputDecoration(
                          hintText: 'Message...',
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 10,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    AnimatedScale(
                      scale: _hasText ? 1.0 : 0.9,
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutBack,
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        child: IconButton.filled(
                          key: ValueKey(_hasText),
                          onPressed:
                              (_isSending || _isUploadingImage || !_hasText)
                                  ? null
                                  : _send,
                          style: IconButton.styleFrom(
                            shape: const CircleBorder(),
                          ),
                          icon: const Icon(Icons.arrow_upward_rounded),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AnimatedMessageEntry extends StatelessWidget {
  const _AnimatedMessageEntry({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      builder: (context, value, child) {
        return Opacity(
          opacity: value,
          child: Transform.translate(
            offset: Offset(0, 12 * (1 - value)),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}

class _DateDividerPill extends StatelessWidget {
  const _DateDividerPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          child: Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.isMe,
    required this.showGroupIdentity,
    required this.senderName,
    required this.senderSeed,
    this.senderAvatarUrl,
  });

  final ChatMessage message;
  final bool isMe;
  final bool showGroupIdentity;
  final String senderName;
  final String senderSeed;
  final String? senderAvatarUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textColor =
        isMe ? scheme.onPrimaryContainer : scheme.onSurface;
    final timeString = DateFormat.jm().format(message.createdAt);
    final hasImage =
        message.imageUrl != null && message.imageUrl!.trim().isNotEmpty;
    final senderAccent = UserAvatar.accentColorFor(
      senderSeed,
      theme.brightness,
    );

    final bubble = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width *
            (showGroupIdentity ? 0.68 : 0.76),
      ),
      decoration: BoxDecoration(
        color: isMe ? null : scheme.surfaceContainerHigh,
        gradient: isMe
            ? LinearGradient(
                colors: [
                  scheme.primaryContainer,
                  scheme.secondaryContainer,
                ],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              )
            : null,
        border: isMe
            ? null
            : Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(20),
          topRight: const Radius.circular(20),
          bottomLeft: Radius.circular(isMe ? 20 : 6),
          bottomRight: Radius.circular(isMe ? 6 : 20),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showGroupIdentity)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                senderName,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: senderAccent,
                ),
              ),
            ),
          if (hasImage) ...[
            _ChatImageThumbnail(
              messageId: message.id,
              storagePath: message.imageUrl!,
            ),
            if (message.content.isNotEmpty) const SizedBox(height: 8),
          ],
          if (message.content.isNotEmpty)
            Text(
              message.content,
              style: theme.textTheme.bodyMedium?.copyWith(color: textColor),
            ),
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                timeString,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: textColor.withValues(alpha: 0.68),
                ),
              ),
              if (isMe) ...[
                const SizedBox(width: 4),
                Icon(
                  message.isRead ? Icons.done_all_rounded : Icons.done_rounded,
                  size: 14,
                  color: message.isRead
                      ? scheme.primary
                      : textColor.withValues(alpha: 0.68),
                ),
              ],
            ],
          ),
        ],
      ),
    );

    if (!showGroupIdentity) {
      return Align(
        alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
        child: bubble,
      );
    }

    final avatar = Padding(
      padding: EdgeInsets.only(
        left: isMe ? 8 : 0,
        right: isMe ? 0 : 8,
        bottom: 2,
      ),
      child: UserAvatar(
        displayName: senderName,
        avatarUrl: senderAvatarUrl,
        seed: senderSeed,
        radius: 14,
      ),
    );

    return Row(
      mainAxisAlignment:
          isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: isMe
          ? [Flexible(child: bubble), avatar]
          : [avatar, Flexible(child: bubble)],
    );
  }
}

class _ChatImageThumbnail extends ConsumerWidget {
  const _ChatImageThumbnail({
    required this.messageId,
    required this.storagePath,
  });

  final String messageId;
  final String storagePath;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final urlAsync = ref.watch(signedImageUrlProvider(storagePath));
    final heroTag = 'chat_image_$messageId';

    return urlAsync.when(
      loading: () => const SizedBox(
        width: 220,
        height: 160,
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      ),
      error: (_, _) => const SizedBox(
        width: 220,
        height: 120,
        child: Center(child: Icon(Icons.broken_image_outlined, size: 36)),
      ),
      data: (signedUrl) => GestureDetector(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => _FullScreenImageViewer(
              heroTag: heroTag,
              imageUrl: signedUrl,
            ),
          ),
        ),
        child: Hero(
          tag: heroTag,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: scheme.shadow.withValues(alpha: 0.14),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: ConstrainedBox(
                constraints:
                    const BoxConstraints(maxWidth: 240, maxHeight: 260),
                child: CachedNetworkImage(
                  imageUrl: signedUrl,
                  fit: BoxFit.cover,
                  placeholder: (_, _) => const SizedBox(
                    width: 220,
                    height: 160,
                    child: Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                  errorWidget: (_, _, _) => const SizedBox(
                    width: 220,
                    height: 120,
                    child: Center(
                      child: Icon(Icons.broken_image_outlined, size: 36),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FullScreenImageViewer extends StatelessWidget {
  const _FullScreenImageViewer({
    required this.heroTag,
    required this.imageUrl,
  });

  final String heroTag;
  final String imageUrl;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: scheme.scrim,
      appBar: AppBar(
        backgroundColor: scheme.scrim,
        foregroundColor: scheme.surface,
        leading: IconButton(
          tooltip: 'Close',
          icon: const Icon(Icons.close_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: Center(
        child: InteractiveViewer(
          minScale: 0.5,
          maxScale: 4.0,
          child: Hero(
            tag: heroTag,
            child: CachedNetworkImage(
              imageUrl: imageUrl,
              fit: BoxFit.contain,
              placeholder: (_, _) => const CircularProgressIndicator(),
              errorWidget: (_, _, _) => Icon(
                Icons.broken_image_outlined,
                color: scheme.surface,
                size: 48,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
