import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../../core/navigation/app_page_route.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/notifications/notification_providers.dart';
import '../../../core/security/recovery_pin_dialog.dart';
import '../../../core/widgets/empty_state_view.dart';
import '../../../core/widgets/pressable_scale.dart';
import '../../../core/widgets/realtime_error_view.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../calls/presentation/call_screen.dart';
import '../../circle/domain/circle.dart';
import '../../circle/presentation/circle_providers.dart';
import '../../circle/presentation/group_info_screen.dart';
import '../../circle/presentation/member_profile_screen.dart';
import '../../circle/presentation/widgets/group_avatar.dart';
import '../data/link_preview_service.dart';
import '../data/offline_outbox_service.dart';
import '../data/presence_service.dart';
import '../domain/chat_message.dart';
import '../domain/message_reaction.dart';
import 'chat_providers.dart';
import 'widgets/link_preview_card.dart';
import 'widgets/rich_message_widgets.dart';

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
  static const _reactionEmojis = ['❤️', '😂', '👍', '😮', '🙏'];

  final _messageController = TextEditingController();
  final _scrollController = ScrollController();
  final _imagePicker = ImagePicker();
  final Set<String> _markedIds = {};
  bool _isUploadingAttachment = false;
  double? _attachmentProgress;
  String? _attachmentStatusLabel;
  bool _hasText = false;
  bool _showScrollToBottom = false;
  late final StateController<String?> _activeRoomController;
  late final String _roomKey;
  late final String _presenceRoomKey;
  late final PresenceService _presenceService;

  @override
  void initState() {
    super.initState();
    final currentUserId = ref.read(currentUserProvider)?.id;
    _roomKey = '${widget.circle.id}:${widget.peerUserId ?? 'room'}';
    _presenceRoomKey = presenceRoomKey(
      circleId: widget.circle.id,
      peerUserId: widget.peerUserId,
      currentUserId: currentUserId,
    );
    _activeRoomController = ref.read(activeChatRoomKeyProvider.notifier);
    _presenceService = ref.read(presenceServiceProvider);
    _messageController.addListener(_onTextChanged);
    _scrollController.addListener(_onScrollChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _activeRoomController.state = _roomKey;
      if (currentUserId != null &&
          _presenceService.state.circleId != widget.circle.id) {
        final profile = ref.read(currentProfileProvider).valueOrNull;
        unawaited(
          _presenceService.syncCirclePresence(
            circleId: widget.circle.id,
            userId: currentUserId,
            displayName: profile?.displayName ?? 'Family Member',
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    _presenceService.clearTyping(_presenceRoomKey);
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
    if (hasText) {
      _presenceService.setTyping(_presenceRoomKey);
    } else {
      _presenceService.clearTyping(_presenceRoomKey);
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
              !m.id.startsWith('pending_') &&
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
    final currentUserId = ref.read(currentUserProvider)?.id;
    if (text.isEmpty || _isUploadingAttachment || currentUserId == null) return;

    HapticFeedback.lightImpact();
    _presenceService.clearTyping(_presenceRoomKey);
    _messageController.clear();

    final tempId = 'pending_${DateTime.now().microsecondsSinceEpoch}';
    final pendingMsg = ChatMessage(
      id: tempId,
      circleId: widget.circle.id,
      senderId: currentUserId,
      receiverId: widget.peerUserId,
      content: text,
      isRead: false,
      createdAt: DateTime.now(),
    );

    final notifier =
        ref.read(optimisticMessagesProvider(widget.circle.id).notifier);
    notifier.addPending(pendingMsg);
    _scrollToBottom();

    await _dispatchPendingMessage(pendingMsg);
  }

  Future<void> _dispatchPendingMessage(ChatMessage pendingMsg) async {
    final notifier =
        ref.read(optimisticMessagesProvider(widget.circle.id).notifier);
    try {
      await ref.read(chatRepositoryProvider).sendMessage(
            circleId: widget.circle.id,
            content: pendingMsg.content,
            receiverId: widget.peerUserId,
            createdAt: pendingMsg.createdAt,
          );
      notifier.remove(pendingMsg.id);
    } on StateError catch (e) {
      notifier.markFailed(pendingMsg.id);
      if (mounted) {
        final profile = ref.read(currentProfileProvider).valueOrNull;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message),
            action: (profile != null && e.message.contains('Recovery PIN'))
                ? SnackBarAction(
                    label: 'Unlock',
                    onPressed: () {
                      unawaited(
                        showRestoreRecoveryPinDialog(context, ref, profile),
                      );
                    },
                  )
                : null,
          ),
        );
      }
    } catch (_) {
      notifier.markFailed(pendingMsg.id);
    }
  }

  Future<void> _retryPendingMessage(PendingChatMessage pending) async {
    HapticFeedback.lightImpact();
    ref
        .read(optimisticMessagesProvider(widget.circle.id).notifier)
        .markRetrying(pending.message.id);
    await _dispatchPendingMessage(pending.message);
  }

  Future<void> _showAttachmentGridSheet() async {
    if (_isUploadingAttachment) return;

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        final items = [
          _AttachmentOption(
            icon: Icons.photo_camera_outlined,
            label: 'Photo',
            color: scheme.primary,
            onTap: () {
              Navigator.pop(sheetContext);
              _pickImageSource();
            },
          ),
          _AttachmentOption(
            icon: Icons.videocam_outlined,
            label: 'Video',
            color: scheme.secondary,
            onTap: () {
              Navigator.pop(sheetContext);
              _pickVideoSource();
            },
          ),
          _AttachmentOption(
            icon: Icons.music_note_outlined,
            label: 'Audio',
            color: scheme.tertiary,
            onTap: () {
              Navigator.pop(sheetContext);
              _pickAudioOrFile(isAudio: true);
            },
          ),
          _AttachmentOption(
            icon: Icons.description_outlined,
            label: 'File / PDF',
            color: scheme.primary,
            onTap: () {
              Navigator.pop(sheetContext);
              _pickAudioOrFile(isAudio: false);
            },
          ),
          _AttachmentOption(
            icon: Icons.location_on_outlined,
            label: 'Location',
            color: scheme.secondary,
            onTap: () {
              Navigator.pop(sheetContext);
              _shareCurrentLocation();
            },
          ),
          _AttachmentOption(
            icon: Icons.contacts_outlined,
            label: 'Contact',
            color: scheme.tertiary,
            onTap: () {
              Navigator.pop(sheetContext);
              _shareContact();
            },
          ),
        ];

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: GridView.count(
              shrinkWrap: true,
              crossAxisCount: 3,
              mainAxisSpacing: 14,
              crossAxisSpacing: 12,
              childAspectRatio: 1.05,
              children: items,
            ),
          ),
        );
      },
    );
  }

  Future<void> _pickImageSource() async {
    final source = await _showCameraGallerySheet(title: 'Send Photo');
    if (source == null) return;

    final picked = await _imagePicker.pickImage(
      source: source,
      maxWidth: 1280,
      maxHeight: 1280,
      imageQuality: 75,
    );
    if (picked == null || !mounted) return;

    await _uploadMedia(
      file: File(picked.path),
      attachmentType: 'image',
      fileName: picked.name,
    );
  }

  String _ensureMp4Name(String fileName) {
    final dot = fileName.lastIndexOf('.');
    final base = dot > 0 ? fileName.substring(0, dot) : fileName;
    return '$base.mp4';
  }

  Future<void> _pickVideoSource() async {
    final source = await _showCameraGallerySheet(title: 'Send Video');
    if (source == null) return;

    final picked = await _imagePicker.pickVideo(
      source: source,
      maxDuration: const Duration(minutes: 5),
    );
    if (picked == null || !mounted) return;

    final localMedia = ref.read(localMediaServiceProvider);
    setState(() {
      _isUploadingAttachment = true;
      _attachmentProgress = 0.0;
      _attachmentStatusLabel = 'Preparing video...';
    });

    try {
      final prepared = await localMedia.compressVideoForUpload(
        File(picked.path),
        onProgress: (p) {
          if (!mounted) return;
          setState(() {
            _attachmentProgress = p;
            _attachmentStatusLabel = 'Compressing video... ${(p * 100).round()}%';
          });
        },
      );

      if (!mounted) {
        if (prepared.isTemporaryFile) {
          await localMedia.deleteTempFile(prepared.file);
        }
        return;
      }

      await _uploadMedia(
        file: prepared.file,
        attachmentType: 'video',
        fileName: prepared.wasCompressed
            ? _ensureMp4Name(picked.name)
            : picked.name,
        mimeType: prepared.wasCompressed ? 'video/mp4' : null,
        deleteSourceAfterUpload: prepared.isTemporaryFile,
      );
    } on ArgumentError catch (e) {
      if (!mounted) return;
      setState(() {
        _isUploadingAttachment = false;
        _attachmentProgress = null;
        _attachmentStatusLabel = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message.toString())),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isUploadingAttachment = false;
        _attachmentProgress = null;
        _attachmentStatusLabel = null;
      });
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Failed to prepare video',
      );
    }
  }

  Future<ImageSource?> _showCameraGallerySheet({required String title}) {
    return showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: Text('$title from Camera'),
              onTap: () => Navigator.pop(context, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text('$title from Gallery'),
              onTap: () => Navigator.pop(context, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickAudioOrFile({required bool isAudio}) async {
    final files = await FilePicker.pickFiles(
      type: isAudio ? FileType.audio : FileType.any,
    );
    final picked = files.firstOrNull;
    if (picked == null || picked.path == null || !mounted) return;

    await _uploadMedia(
      file: File(picked.path!),
      attachmentType: isAudio ? 'audio' : 'file',
      fileName: picked.name,
    );
  }

  Future<void> _uploadMedia({
    required File file,
    required String attachmentType,
    required String fileName,
    String? mimeType,
    bool deleteSourceAfterUpload = false,
  }) async {
    HapticFeedback.lightImpact();
    final caption = _messageController.text.trim();
    if (caption.isNotEmpty) {
      _messageController.clear();
    }

    final fileBytes = await file.length();
    final sizeMb = (fileBytes / (1024 * 1024)).toStringAsFixed(1);
    final localMedia = ref.read(localMediaServiceProvider);

    if (mounted) {
      setState(() {
        _isUploadingAttachment = true;
        _attachmentProgress = null;
        _attachmentStatusLabel = attachmentType == 'video'
            ? 'Uploading video ($sizeMb MB)...'
            : 'Uploading attachment...';
      });
    }

    try {
      final storagePath =
          await ref.read(chatRepositoryProvider).sendMediaMessage(
                circleId: widget.circle.id,
                file: file,
                attachmentType: attachmentType,
                fileName: fileName,
                mimeType: mimeType,
                receiverId: widget.peerUserId,
                caption: caption,
              );
      if (attachmentType == 'video') {
        await localMedia.saveUploadedMediaCopy(
          sourceFile: file,
          storagePath: storagePath,
        );
      }
      _scrollToBottom();
    } on ArgumentError catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message.toString())),
      );
    } catch (e) {
      if (!mounted) return;
      if (caption.isNotEmpty && _messageController.text.isEmpty) {
        _messageController.text = caption;
      }
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Failed to send attachment',
      );
    } finally {
      if (deleteSourceAfterUpload) {
        await localMedia.deleteTempFile(file);
      }
      if (mounted) {
        setState(() {
          _isUploadingAttachment = false;
          _attachmentProgress = null;
          _attachmentStatusLabel = null;
        });
      }
    }
  }

  Future<void> _shareCurrentLocation() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please enable Location Services.')),
        );
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Location permission denied.')),
        );
        return;
      }

      setState(() => _isUploadingAttachment = true);
      final pos = await Geolocator.getCurrentPosition();
      await ref.read(chatRepositoryProvider).sendLocationMessage(
            circleId: widget.circle.id,
            lat: pos.latitude,
            lng: pos.longitude,
            receiverId: widget.peerUserId,
          );
      HapticFeedback.lightImpact();
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Could not share location',
      );
    } finally {
      if (mounted) setState(() => _isUploadingAttachment = false);
    }
  }

  Future<void> _shareContact() async {
    try {
      final granted = await FlutterContacts.requestPermission(readonly: true);
      if (!granted) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Contacts permission denied.')),
        );
        return;
      }

      final contact = await FlutterContacts.openExternalPick();
      if (contact == null || !mounted) return;

      final name = contact.displayName.trim().isNotEmpty
          ? contact.displayName.trim()
          : 'Contact';
      final phone = contact.phones.isNotEmpty
          ? contact.phones.first.number.trim()
          : '';

      if (phone.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Selected contact has no phone number.'),
          ),
        );
        return;
      }

      await ref.read(chatRepositoryProvider).sendContactMessage(
            circleId: widget.circle.id,
            name: name,
            phone: phone,
            receiverId: widget.peerUserId,
          );
      HapticFeedback.lightImpact();
      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Could not share contact',
      );
    }
  }

  Future<void> _toggleReactionOptimistic({
    required String messageId,
    required String emoji,
    required String? currentActiveEmoji,
  }) async {
    final notifier =
        ref.read(optimisticReactionsProvider(widget.circle.id).notifier);
    final nextEmoji = currentActiveEmoji == emoji ? '' : emoji;
    notifier.setOptimistic(messageId, nextEmoji);

    try {
      await ref.read(chatRepositoryProvider).toggleReaction(
            messageId: messageId,
            circleId: widget.circle.id,
            emoji: emoji,
          );
      notifier.clear(messageId);
    } catch (e) {
      notifier.clear(messageId);
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Could not react',
      );
    }
  }

  Future<void> _showMessageOptions(
    ChatMessage message, {
    required bool isMe,
    required List<MessageReaction> reactions,
    required String? currentUserId,
    OutboxMessage? outboxItem,
  }) async {
    if (message.id.startsWith('pending_')) return;
    if (outboxItem != null) {
      if (!outboxItem.isFailed) return;
      HapticFeedback.mediumImpact();
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) {
          final scheme = Theme.of(sheetContext).colorScheme;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: Icon(Icons.refresh_rounded, color: scheme.primary),
                    title: const Text('Retry Sending'),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      unawaited(
                        ref
                            .read(offlineOutboxServiceProvider)
                            .retryMessage(outboxItem.localId),
                      );
                    },
                  ),
                  ListTile(
                    leading:
                        Icon(Icons.delete_outline_rounded, color: scheme.error),
                    title: Text(
                      'Delete Queued Message',
                      style: TextStyle(color: scheme.error),
                    ),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      unawaited(
                        ref
                            .read(offlineOutboxServiceProvider)
                            .remove(outboxItem.localId),
                      );
                    },
                  ),
                ],
              ),
            ),
          );
        },
      );
      return;
    }

    HapticFeedback.mediumImpact();
    final myEmoji = reactions
        .where((r) => r.userId == currentUserId)
        .map((r) => r.emoji)
        .firstOrNull;

    final remaining =
        _deleteWindow - DateTime.now().difference(message.createdAt);
    final canDelete = isMe && remaining > Duration.zero;
    final minsLeft = remaining.inMinutes;
    final timeLeftLabel = minsLeft >= 1 ? '${minsLeft}m left' : '<1m left';

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: _reactionEmojis.map((emoji) {
                      final isActive = emoji == myEmoji;
                      return PressableScale(
                        scaleDown: 0.9,
                        child: GestureDetector(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            Navigator.pop(sheetContext);
                            _toggleReactionOptimistic(
                              messageId: message.id,
                              emoji: emoji,
                              currentActiveEmoji: myEmoji,
                            );
                          },
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: isActive
                                  ? scheme.primaryContainer
                                  : Colors.transparent,
                              shape: BoxShape.circle,
                            ),
                            child: Text(
                              emoji,
                              style: const TextStyle(fontSize: 26),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                if (isMe) ...[
                  const SizedBox(height: 6),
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
              ],
            ),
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
      final mediaPath = message.imageUrl?.trim() ?? '';
      if (mediaPath.isNotEmpty) {
        unawaited(
          ref.read(localMediaServiceProvider).deleteLocalMedia(mediaPath),
        );
      }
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

  void _startCall({
    required String callType,
    String? peerAvatarUrl,
  }) {
    final peerId = widget.peerUserId;
    if (peerId == null) return;
    HapticFeedback.lightImpact();
    Navigator.of(context).push(
      AppPageRoute<void>(
        builder: (_) => CallScreen(
          circleId: widget.circle.id,
          peerUserId: peerId,
          peerName: widget.title,
          peerAvatarUrl: peerAvatarUrl,
          callType: callType,
        ),
      ),
    );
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

  List<MessageReaction> _mergeReactions(
    String messageId,
    List<MessageReaction> base,
    String? optimisticEmoji,
    String? currentUserId,
  ) {
    if (optimisticEmoji == null || currentUserId == null) return base;
    final filtered = base.where((r) => r.userId != currentUserId).toList();
    if (optimisticEmoji.isNotEmpty) {
      filtered.add(
        MessageReaction(
          id: 'optimistic_$messageId',
          messageId: messageId,
          circleId: widget.circle.id,
          userId: currentUserId,
          emoji: optimisticEmoji,
          createdAt: DateTime.now(),
        ),
      );
    }
    return filtered;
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
        ref.watch(decryptedCircleMessagesProvider(widget.circle.id));
    final pendingList =
        ref.watch(optimisticMessagesProvider(widget.circle.id));
    final reactionsMap = ref.watch(
      circleReactionsProvider(widget.circle.id)
          .select((v) => v.valueOrNull ?? const <String, List<MessageReaction>>{}),
    );
    final optimisticReactions =
        ref.watch(optimisticReactionsProvider(widget.circle.id));
    final isGroupChat = widget.peerUserId == null;
    final liveCircle =
        ref.watch(circleByIdProvider(widget.circle.id)) ?? widget.circle;
    final isOnline =
        ref.watch(isOnlineProvider.select((v) => v.valueOrNull ?? true));
    final presence = ref.watch(circlePresenceProvider(widget.circle.id));
    final typingMembers = ref.watch(
      roomTypingProvider(
        (circleId: widget.circle.id, roomKey: _presenceRoomKey),
      ),
    );
    final outboxItems = ref.watch(
      roomOutboxMessagesProvider(
        (circleId: widget.circle.id, peerUserId: widget.peerUserId),
      ),
    );
    final isPeerOnline = !isGroupChat &&
        widget.peerUserId != null &&
        presence.isUserOnline(widget.peerUserId!);
    final otherOnlineCount = presence.members.keys
        .where((uid) => uid != currentUserId)
        .length;

    final peerMember =
        widget.peerUserId == null ? null : memberMap[widget.peerUserId!];
    final peerProfile = peerMember?.profile;
    final rawPeerName = peerProfile?.displayName.trim() ?? '';
    final peerName = rawPeerName.isNotEmpty ? rawPeerName : widget.title;

    final typingSummary = typingMembers.isEmpty
        ? null
        : (typingMembers.length == 1
            ? '${typingMembers.first.displayName} is typing...'
            : '${typingMembers.length} people are typing...');

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: isGroupChat
            ? InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => Navigator.of(context).push(
                  AppPageRoute<void>(
                    builder: (_) => GroupInfoScreen(circle: liveCircle),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      GroupAvatar(
                        avatarUrl: liveCircle.avatarUrl,
                        radius: 19,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    widget.title,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 2),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ],
                            ),
                            if (typingSummary != null)
                              Text(
                                typingSummary,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              )
                            else if (otherOnlineCount > 0)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: const BoxDecoration(
                                      color: Color(0xFF22C55E),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      '${liveCircle.name} · $otherOnlineCount online · Tap for info',
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            else
                              Text(
                                '${liveCircle.name} · Tap for group info',
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              )
            : InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: widget.peerUserId == null
                    ? null
                    : () => Navigator.of(context).push(
                          AppPageRoute<void>(
                            builder: (_) => MemberProfileScreen(
                              circle: liveCircle,
                              userId: widget.peerUserId!,
                              initialMember: peerMember,
                              initialProfile: peerProfile,
                              openedFromDm: true,
                            ),
                          ),
                        ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      UserAvatar(
                        displayName: peerName,
                        avatarUrl: peerProfile?.avatarUrl,
                        seed: widget.peerUserId ?? peerName,
                        radius: 19,
                        showOnlineIndicator: true,
                        isOnline: isPeerOnline,
                        enableViewer: false,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    peerName,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 2),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ],
                            ),
                            if (typingSummary != null)
                              Text(
                                typingSummary,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              )
                            else if (isPeerOnline)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: const BoxDecoration(
                                      color: Color(0xFF22C55E),
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    'Online',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: const Color(0xFF16A34A),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              )
                            else
                              Text(
                                'Direct Message',
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
        actions: isGroupChat || widget.peerUserId == null
            ? null
            : [
                IconButton(
                  tooltip: 'Audio Call',
                  icon: const Icon(Icons.call_rounded),
                  onPressed: () => _startCall(
                    callType: 'audio',
                    peerAvatarUrl: memberMap[widget.peerUserId!]?.profile.avatarUrl,
                  ),
                ),
                IconButton(
                  tooltip: 'Video Call',
                  icon: const Icon(Icons.videocam_rounded),
                  onPressed: () => _startCall(
                    callType: 'video',
                    peerAvatarUrl: memberMap[widget.peerUserId!]?.profile.avatarUrl,
                  ),
                ),
              ],
      ),
      body: Column(
        children: [
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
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
                            size: 15,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Offline — messages will send automatically',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
          if (_isUploadingAttachment) ...[
            if (_attachmentStatusLabel != null)
              Container(
                width: double.infinity,
                color: scheme.surfaceContainerHigh,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Text(
                  _attachmentStatusLabel!,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            LinearProgressIndicator(value: _attachmentProgress, minHeight: 3),
          ],
          Expanded(
            child: Stack(
              children: [
                messagesAsync.when(
                  skipLoadingOnReload: true,
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (error, _) => RealtimeErrorView(
                    error: error,
                    fallbackTitle: 'Could not load messages',
                    onReconnect: () async {
                      ref.invalidate(
                        circleMessagesStreamProvider(widget.circle.id),
                      );
                      ref.invalidate(
                        circleKeysStreamProvider(widget.circle.id),
                      );
                      ref.invalidate(
                        decryptedCircleMessagesProvider(widget.circle.id),
                      );
                    },
                  ),
                  data: (allMessages) {
                    final streamed =
                        _filterMessages(allMessages, currentUserId);
                    _markUnreadAsRead(streamed, currentUserId);

                    final roomPending = pendingList.where((p) {
                      final matchesRoom = widget.peerUserId == null
                          ? p.message.receiverId == null
                          : p.message.receiverId == widget.peerUserId;
                      if (!matchesRoom) return false;
                      final alreadyArrived = streamed.any(
                        (s) =>
                            s.senderId == p.message.senderId &&
                            s.content == p.message.content &&
                            s.createdAt
                                    .difference(p.message.createdAt)
                                    .abs() <
                                const Duration(seconds: 10),
                      );
                      return !alreadyArrived;
                    }).toList();

                    final visibleOutbox = outboxItems.where((o) {
                      final alreadyArrived = streamed.any(
                        (s) =>
                            s.senderId == o.senderId &&
                            s.content == o.text &&
                            s.createdAt.difference(o.createdAt).abs() <
                                const Duration(seconds: 20),
                      );
                      return !alreadyArrived;
                    }).toList(growable: false);

                    final outboxById = {
                      for (final o in visibleOutbox) 'outbox_${o.localId}': o,
                    };

                    final pendingById = {
                      for (final p in roomPending) p.message.id: p,
                    };
                    final queuedMessages = [
                      ...visibleOutbox.map((o) => o.toChatMessage()),
                      ...roomPending.map((p) => p.message),
                    ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));

                    final combined = [
                      ...streamed,
                      ...queuedMessages,
                    ];

                    if (combined.isEmpty) {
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
                      // ignore: deprecated_member_use
                      cacheExtent: 600,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 16,
                      ),
                      itemCount: combined.length,
                      itemBuilder: (context, index) {
                        final msg = combined[index];
                        final prev = index > 0 ? combined[index - 1] : null;
                        final showDateDivider = prev == null ||
                            !_isSameCalendarDay(prev.createdAt, msg.createdAt);
                        final isGroupedWithPrevious = prev != null &&
                            !showDateDivider &&
                            prev.senderId == msg.senderId &&
                            msg.createdAt.difference(prev.createdAt) <
                                const Duration(minutes: 2);

                        final isMe = msg.senderId == currentUserId;
                        final sender = memberMap[msg.senderId];
                        final resolvedProfile = isMe
                            ? (currentProfile ?? sender?.profile)
                            : sender?.profile;
                        final rawName =
                            resolvedProfile?.displayName.trim() ?? '';
                        final senderName =
                            rawName.isNotEmpty ? rawName : 'Family Member';
                        final msgReactions = _mergeReactions(
                          msg.id,
                          reactionsMap[msg.id] ?? const <MessageReaction>[],
                          optimisticReactions[msg.id],
                          currentUserId,
                        );
                        final pendingItem = pendingById[msg.id];
                        final outboxItem = outboxById[msg.id];
                        final bubblePending =
                            (pendingItem != null && !pendingItem.isFailed) ||
                                (outboxItem != null && !outboxItem.isFailed);
                        final bubbleFailed = (pendingItem?.isFailed ?? false) ||
                            (outboxItem?.isFailed ?? false);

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
                                onLongPress: () => _showMessageOptions(
                                  msg,
                                  isMe: isMe,
                                  reactions: msgReactions,
                                  currentUserId: currentUserId,
                                  outboxItem: outboxItem,
                                ),
                                child: RepaintBoundary(
                                  child: _MessageBubble(
                                    message: msg,
                                    isMe: isMe,
                                    isPending: bubblePending,
                                    isFailed: bubbleFailed,
                                    onRetry: outboxItem != null
                                        ? () => ref
                                            .read(offlineOutboxServiceProvider)
                                            .retryMessage(outboxItem.localId)
                                        : (pendingItem != null
                                            ? () => _retryPendingMessage(
                                                  pendingItem,
                                                )
                                            : null),
                                    onDeleteFailed: outboxItem != null
                                        ? () => ref
                                            .read(offlineOutboxServiceProvider)
                                            .remove(outboxItem.localId)
                                        : (pendingItem != null
                                            ? () => ref
                                                .read(
                                                  optimisticMessagesProvider(
                                                    widget.circle.id,
                                                  ).notifier,
                                                )
                                                .remove(pendingItem.message.id)
                                            : null),
                                    showGroupIdentity: isGroupChat,
                                    senderName: senderName,
                                    senderSeed: msg.senderId,
                                    senderAvatarUrl:
                                        resolvedProfile?.avatarUrl,
                                    onTapSender: isGroupChat
                                        ? () => Navigator.of(context).push(
                                              AppPageRoute<void>(
                                                builder: (_) =>
                                                    MemberProfileScreen(
                                                  circle: liveCircle,
                                                  userId: msg.senderId,
                                                  initialMember: sender,
                                                  initialProfile:
                                                      resolvedProfile,
                                                ),
                                              ),
                                            )
                                        : null,
                                    reactions: msgReactions,
                                    currentUserId: currentUserId,
                                    onTapReactions: () => showWhoReactedSheet(
                                      context,
                                      reactions: msgReactions,
                                      memberMap: memberMap,
                                    ),
                                  ),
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
          _TypingIndicatorBar(typingMembers: typingMembers),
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
                      tooltip: 'Attach',
                      onPressed: _isUploadingAttachment
                          ? null
                          : _showAttachmentGridSheet,
                      icon: Icon(
                        Icons.add_circle_outline_rounded,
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
                              (_isUploadingAttachment || !_hasText) ? null : _send,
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

class _AttachmentOption extends StatelessWidget {
  const _AttachmentOption({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PressableScale(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(icon, color: color, size: 26),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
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
    required this.isPending,
    required this.isFailed,
    required this.showGroupIdentity,
    required this.senderName,
    required this.senderSeed,
    required this.reactions,
    required this.currentUserId,
    required this.onTapReactions,
    this.onRetry,
    this.onDeleteFailed,
    this.onTapSender,
    this.senderAvatarUrl,
  });

  final ChatMessage message;
  final bool isMe;
  final bool isPending;
  final bool isFailed;
  final VoidCallback? onRetry;
  final VoidCallback? onDeleteFailed;
  final VoidCallback? onTapSender;
  final bool showGroupIdentity;
  final String senderName;
  final String senderSeed;
  final String? senderAvatarUrl;
  final List<MessageReaction> reactions;
  final String? currentUserId;
  final VoidCallback onTapReactions;

  Widget? _buildAttachmentWidget() {
    switch (message.attachmentType) {
      case 'video':
        return VideoBubbleCard(message: message);
      case 'audio':
        return AudioBubblePlayer(message: message);
      case 'file':
        return FileBubbleCard(message: message);
      case 'location':
        return LocationBubbleCard(message: message);
      case 'contact':
        return ContactBubbleCard(message: message);
      case 'image':
        if (message.imageUrl != null && message.imageUrl!.trim().isNotEmpty) {
          return _ChatImageThumbnail(
            messageId: message.id,
            storagePath: message.imageUrl!,
          );
        }
        return null;
      default:
        if (message.imageUrl != null && message.imageUrl!.trim().isNotEmpty) {
          return _ChatImageThumbnail(
            messageId: message.id,
            storagePath: message.imageUrl!,
          );
        }
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textColor = isMe ? scheme.onPrimaryContainer : scheme.onSurface;
    final timeString = DateFormat.jm().format(message.createdAt);
    final senderAccent = UserAvatar.accentColorFor(
      senderSeed,
      theme.brightness,
    );
    final attachmentWidget = _buildAttachmentWidget();

    final bubbleBody = Column(
      crossAxisAlignment:
          isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        Container(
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
                GestureDetector(
                  onTap: onTapSender,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      senderName,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: senderAccent,
                      ),
                    ),
                  ),
                ),
              if (attachmentWidget != null) ...[
                attachmentWidget,
                if (message.content.isNotEmpty) const SizedBox(height: 8),
              ],
              if (message.content.isNotEmpty) ...[
                _LinkifiedMessageText(
                  text: message.content,
                  style: theme.textTheme.bodyMedium?.copyWith(color: textColor),
                  linkColor: scheme.primary,
                ),
                if (extractFirstUrl(message.content) case final firstUrl?)
                  LinkPreviewCard(url: firstUrl, isMe: isMe),
              ],
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (message.isEncrypted) ...[
                    Icon(
                      Icons.lock_outline_rounded,
                      size: 11,
                      color: textColor.withValues(alpha: 0.62),
                    ),
                    const SizedBox(width: 3),
                  ],
                  Text(
                    timeString,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: textColor.withValues(alpha: 0.68),
                    ),
                  ),
                  if (isMe) ...[
                    const SizedBox(width: 4),
                    if (isFailed)
                      Icon(
                        Icons.error_outline_rounded,
                        size: 14,
                        color: scheme.error,
                      )
                    else if (isPending)
                      Icon(
                        Icons.schedule_rounded,
                        size: 14,
                        color: textColor.withValues(alpha: 0.68),
                      )
                    else
                      Icon(
                        message.isRead
                            ? Icons.done_all_rounded
                            : Icons.done_rounded,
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
        ),
        if (isFailed && (onRetry != null || onDeleteFailed != null))
          Wrap(
            spacing: 4,
            children: [
              if (onRetry != null)
                TextButton.icon(
                  onPressed: onRetry,
                  icon: Icon(Icons.refresh_rounded, size: 16, color: scheme.error),
                  label: Text(
                    'Tap to retry',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.error,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
              if (onDeleteFailed != null)
                TextButton.icon(
                  onPressed: onDeleteFailed,
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 16,
                    color: scheme.error,
                  ),
                  label: Text(
                    'Delete',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
            ],
          ),
        ReactionPillsRow(
          reactions: reactions,
          currentUserId: currentUserId,
          onTap: onTapReactions,
        ),
      ],
    );

    if (!showGroupIdentity) {
      return Align(
        alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
        child: bubbleBody,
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
        enableViewer: onTapSender == null,
        onTap: onTapSender,
      ),
    );

    return Row(
      mainAxisAlignment:
          isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: isMe
          ? [Flexible(child: bubbleBody), avatar]
          : [avatar, Flexible(child: bubbleBody)],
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
      data: (signedUrl) {
        final cacheKey = (storagePath.startsWith('http://') ||
                storagePath.startsWith('https://'))
            ? null
            : storagePath;
        return GestureDetector(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => _FullScreenImageViewer(
              heroTag: heroTag,
              imageUrl: signedUrl,
              cacheKey: cacheKey,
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
                  cacheKey: cacheKey,
                  memCacheWidth: 720,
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
      );
      },
    );
  }
}

class _FullScreenImageViewer extends StatelessWidget {
  const _FullScreenImageViewer({
    required this.heroTag,
    required this.imageUrl,
    this.cacheKey,
  });

  final String heroTag;
  final String imageUrl;
  final String? cacheKey;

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
              cacheKey: cacheKey,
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

class _TypingIndicatorBar extends StatefulWidget {
  const _TypingIndicatorBar({required this.typingMembers});

  final List<PresenceMember> typingMembers;

  @override
  State<_TypingIndicatorBar> createState() => _TypingIndicatorBarState();
}

class _TypingIndicatorBarState extends State<_TypingIndicatorBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (widget.typingMembers.isNotEmpty) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant _TypingIndicatorBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.typingMembers.isNotEmpty && !_controller.isAnimating) {
      _controller.repeat();
    } else if (widget.typingMembers.isEmpty && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final members = widget.typingMembers;
    final label = members.isEmpty
        ? ''
        : (members.length == 1
            ? '${members.first.displayName} is typing...'
            : '${members.length} people are typing...');

    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      child: members.isEmpty
          ? const SizedBox.shrink()
          : Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 2),
              child: Row(
                children: [
                  AnimatedBuilder(
                    animation: _controller,
                    builder: (context, _) {
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: List.generate(3, (i) {
                          final phase = (_controller.value * 2 * math.pi) -
                              (i * math.pi / 2.2);
                          final offsetY = -2.5 * math.sin(phase).clamp(0.0, 1.0);
                          return Padding(
                            padding: const EdgeInsets.only(right: 3),
                            child: Transform.translate(
                              offset: Offset(0, offsetY),
                              child: Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: scheme.primary,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                          );
                        }),
                      );
                    },
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

class _LinkifiedMessageText extends StatefulWidget {
  const _LinkifiedMessageText({
    required this.text,
    required this.style,
    required this.linkColor,
  });

  final String text;
  final TextStyle? style;
  final Color linkColor;

  @override
  State<_LinkifiedMessageText> createState() => _LinkifiedMessageTextState();
}

class _LinkifiedMessageTextState extends State<_LinkifiedMessageText> {
  final List<TapGestureRecognizer> _recognizers = [];
  late List<TextUrlMatch> _matches;

  @override
  void initState() {
    super.initState();
    _rebuildRecognizers();
  }

  @override
  void didUpdateWidget(covariant _LinkifiedMessageText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _disposeRecognizers();
      _rebuildRecognizers();
    }
  }

  void _rebuildRecognizers() {
    _matches = extractUrlMatches(widget.text);
    for (final match in _matches) {
      final recognizer = TapGestureRecognizer()
        ..onTap = () => launchChatExternalUrl(context, match.url);
      _recognizers.add(recognizer);
    }
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_matches.isEmpty) {
      return Text(widget.text, style: widget.style);
    }

    final spans = <InlineSpan>[];
    var cursor = 0;

    for (var i = 0; i < _matches.length; i++) {
      final m = _matches[i];
      if (m.start > cursor) {
        spans.add(
          TextSpan(
            text: widget.text.substring(cursor, m.start),
            style: widget.style,
          ),
        );
      }
      spans.add(
        TextSpan(
          text: widget.text.substring(m.start, m.end),
          style: (widget.style ?? const TextStyle()).copyWith(
            color: widget.linkColor,
            decoration: TextDecoration.underline,
            decorationColor: widget.linkColor,
            fontWeight: FontWeight.w500,
          ),
          recognizer: _recognizers[i],
        ),
      );
      cursor = m.end;
    }

    if (cursor < widget.text.length) {
      spans.add(
        TextSpan(
          text: widget.text.substring(cursor),
          style: widget.style,
        ),
      );
    }

    return Text.rich(TextSpan(children: spans));
  }
}
