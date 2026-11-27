import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../../core/network/connectivity_providers.dart';
import '../../../core/notifications/notification_providers.dart';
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
  final _messageController = TextEditingController();
  final _scrollController = ScrollController();
  final _imagePicker = ImagePicker();
  final Set<String> _markedIds = {};
  bool _isSending = false;
  bool _isUploadingImage = false;
  late final StateController<String?> _activeRoomController;
  late final String _roomKey;

  @override
  void initState() {
    super.initState();
    _roomKey = '${widget.circle.id}:${widget.peerUserId ?? 'room'}';
    _activeRoomController = ref.read(activeChatRoomKeyProvider.notifier);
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
    _messageController.dispose();
    _scrollController.dispose();
    super.dispose();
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

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final currentUserId = ref.watch(currentUserProvider)?.id;
    final members =
        ref.watch(circleMembersProvider(widget.circle.id)).valueOrNull ??
            const [];
    final memberMap = {for (final m in members) m.userId: m};

    final messagesAsync = ref.watch(circleMessagesStreamProvider(widget.circle.id));

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title),
            Text(
              widget.peerUserId == null ? widget.circle.name : 'Direct Message',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          if (_isUploadingImage) const LinearProgressIndicator(minHeight: 3),
          Expanded(
            child: messagesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(
                child: Text('Error loading messages: $error'),
              ),
              data: (allMessages) {
                final messages = _filterMessages(allMessages, currentUserId);
                _markUnreadAsRead(messages, currentUserId);

                if (messages.isEmpty) {
                  return Center(
                    child: Text(
                      'No messages yet. Say hello!',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  );
                }

                return ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 16,
                  ),
                  itemCount: messages.length,
                  itemBuilder: (context, index) {
                    final msg = messages[index];
                    final isMe = msg.senderId == currentUserId;
                    final sender = memberMap[msg.senderId];
                    final senderName =
                        (sender?.profile.displayName.isNotEmpty ?? false)
                            ? sender!.profile.displayName
                            : 'Member';
                    return _MessageBubble(
                      message: msg,
                      isMe: isMe,
                      showSenderName: widget.peerUserId == null && !isMe,
                      senderName: senderName,
                      senderAvatarUrl: sender?.profile.avatarUrl,
                    );
                  },
                );
              },
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 12, 12),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Send photo',
                    onPressed:
                        _isUploadingImage ? null : _showImageSourceSheet,
                    icon: const Icon(Icons.add_photo_alternate_outlined),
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
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: (_isSending || _isUploadingImage) ? null : _send,
                    icon: const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.isMe,
    required this.showSenderName,
    required this.senderName,
    this.senderAvatarUrl,
  });

  final ChatMessage message;
  final bool isMe;
  final bool showSenderName;
  final String senderName;
  final String? senderAvatarUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bubbleColor = isMe
        ? theme.colorScheme.primaryContainer
        : theme.colorScheme.surfaceContainerHighest;
    final textColor = isMe
        ? theme.colorScheme.onPrimaryContainer
        : theme.colorScheme.onSurface;
    final timeString = DateFormat.jm().format(message.createdAt);
    final hasImage =
        message.imageUrl != null && message.imageUrl!.trim().isNotEmpty;

    final bubble = Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * (showSenderName ? 0.68 : 0.76),
      ),
      decoration: BoxDecoration(
        color: bubbleColor,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(16),
          topRight: const Radius.circular(16),
          bottomLeft: Radius.circular(isMe ? 16 : 4),
          bottomRight: Radius.circular(isMe ? 4 : 16),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showSenderName)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                senderName,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          if (hasImage) ...[
            _ChatImageThumbnail(storagePath: message.imageUrl!),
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
                  color: textColor.withValues(alpha: 0.7),
                ),
              ),
              if (isMe) ...[
                const SizedBox(width: 4),
                Icon(
                  message.isRead ? Icons.done_all_rounded : Icons.done_rounded,
                  size: 14,
                  color: message.isRead
                      ? theme.colorScheme.primary
                      : textColor.withValues(alpha: 0.7),
                ),
              ],
            ],
          ),
        ],
      ),
    );

    if (!showSenderName) {
      return Align(
        alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
        child: bubble,
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8, bottom: 4),
            child: UserAvatar(
              displayName: senderName,
              avatarUrl: senderAvatarUrl,
              radius: 14,
            ),
          ),
          Flexible(child: bubble),
        ],
      ),
    );
  }
}

class _ChatImageThumbnail extends ConsumerWidget {
  const _ChatImageThumbnail({required this.storagePath});

  final String storagePath;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final urlAsync = ref.watch(signedImageUrlProvider(storagePath));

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
            builder: (_) => _FullScreenImageViewer(imageUrl: signedUrl),
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240, maxHeight: 260),
            child: CachedNetworkImage(
              imageUrl: signedUrl,
              fit: BoxFit.cover,
              placeholder: (_, _) => const SizedBox(
                width: 220,
                height: 160,
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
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
    );
  }
}

class _FullScreenImageViewer extends StatelessWidget {
  const _FullScreenImageViewer({required this.imageUrl});

  final String imageUrl;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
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
          child: CachedNetworkImage(
            imageUrl: imageUrl,
            fit: BoxFit.contain,
            placeholder: (_, _) => const CircularProgressIndicator(),
            errorWidget: (_, _, _) => const Icon(
              Icons.broken_image_outlined,
              color: Colors.white70,
              size: 48,
            ),
          ),
        ),
      ),
    );
  }
}
