import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/navigation/app_page_route.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../circle/domain/circle.dart';
import '../../circle/presentation/circle_providers.dart';
import '../../circle/presentation/widgets/group_avatar.dart';
import '../data/presence_service.dart';
import '../data/share_intent_service.dart';
import 'chat_providers.dart';
import 'chat_room_screen.dart';

/// Shows the Material 3 "Send to..." picker sheet for an incoming Android share
/// intent and always clears [pendingShareProvider] once sent or cancelled.
Future<void> showShareTargetSheet(
  BuildContext context,
  WidgetRef ref, {
  required Circle circle,
  required SharedPayload payload,
}) async {
  try {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _ShareTargetSheet(circle: circle, payload: payload),
    );
  } finally {
    ref.read(pendingShareProvider.notifier).clear();
  }
}

class _ShareTargetSheet extends ConsumerStatefulWidget {
  const _ShareTargetSheet({
    required this.circle,
    required this.payload,
  });

  final Circle circle;
  final SharedPayload payload;

  @override
  ConsumerState<_ShareTargetSheet> createState() => _ShareTargetSheetState();
}

class _ShareTargetSheetState extends ConsumerState<_ShareTargetSheet> {
  late final TextEditingController _captionController;
  bool _isSending = false;
  String? _statusLabel;
  double? _progress;

  @override
  void initState() {
    super.initState();
    _captionController = TextEditingController(
      text: widget.payload.hasMedia ? '' : (widget.payload.text ?? ''),
    );
  }

  @override
  void dispose() {
    _captionController.dispose();
    super.dispose();
  }

  Future<void> _sendToTarget({
    required Circle circle,
    required String title,
    String? peerUserId,
  }) async {
    if (_isSending) return;
    HapticFeedback.lightImpact();

    final chatRepo = ref.read(chatRepositoryProvider);
    final localMedia = ref.read(localMediaServiceProvider);
    final caption = _captionController.text.trim();
    final files = widget.payload.mediaFiles;

    if (files.isEmpty && caption.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nothing to send.')),
      );
      return;
    }

    setState(() {
      _isSending = true;
      _statusLabel = files.isEmpty
          ? 'Sending message...'
          : 'Preparing 1 of ${files.length}...';
      _progress = null;
    });

    try {
      if (files.isEmpty) {
        await chatRepo.sendMessage(
          circleId: circle.id,
          content: caption,
          receiverId: peerUserId,
        );
      } else {
        for (var i = 0; i < files.length; i++) {
          final item = files[i];
          final sourceFile = File(item.path);
          if (!await sourceFile.exists()) continue;

          final itemCaption = i == 0 ? caption : '';
          final attachmentType = item.attachmentType;

          if (attachmentType == 'video') {
            if (mounted) {
              setState(() {
                _statusLabel =
                    'Compressing video (${i + 1} of ${files.length})...';
                _progress = 0.0;
              });
            }
            final prepared = await localMedia.compressVideoForUpload(
              sourceFile,
              onProgress: (p) {
                if (!mounted) return;
                setState(() {
                  _progress = p;
                  _statusLabel =
                      'Compressing video (${i + 1} of ${files.length})... ${(p * 100).round()}%';
                });
              },
            );
            try {
              if (mounted) {
                setState(() {
                  _statusLabel =
                      'Uploading video (${i + 1} of ${files.length})...';
                  _progress = null;
                });
              }
              final storagePath = await chatRepo.sendMediaMessage(
                circleId: circle.id,
                file: prepared.file,
                attachmentType: 'video',
                fileName: _ensureMp4Name(item.name),
                mimeType: 'video/mp4',
                receiverId: peerUserId,
                caption: itemCaption,
              );
              await localMedia.saveUploadedMediaCopy(
                sourceFile: prepared.file,
                storagePath: storagePath,
              );
            } finally {
              if (prepared.isTemporaryFile) {
                await localMedia.deleteTempFile(prepared.file);
              }
            }
          } else {
            if (mounted) {
              setState(() {
                _statusLabel = files.length > 1
                    ? 'Uploading ${i + 1} of ${files.length}...'
                    : 'Uploading attachment...';
                _progress = null;
              });
            }
            await chatRepo.sendMediaMessage(
              circleId: circle.id,
              file: sourceFile,
              attachmentType: attachmentType,
              fileName: item.name,
              mimeType: item.mimeType,
              receiverId: peerUserId,
              caption: itemCaption,
            );
          }

          await localMedia.deleteTempFile(sourceFile);
        }
      }

      ref.read(pendingShareProvider.notifier).clear();
      if (!mounted) return;
      final navigator = Navigator.of(context);
      navigator.pop();
      navigator.popUntil((route) => route.isFirst);
      unawaited(
        navigator.push(
          AppPageRoute<void>(
            builder: (_) => ChatRoomScreen(
              circle: circle,
              title: title,
              peerUserId: peerUserId,
            ),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSending = false;
        _statusLabel = null;
        _progress = null;
      });
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Could not send shared content',
      );
    }
  }

  String _ensureMp4Name(String fileName) {
    final dot = fileName.lastIndexOf('.');
    final base = dot > 0 ? fileName.substring(0, dot) : fileName;
    return '$base.mp4';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final liveCircle =
        ref.watch(circleByIdProvider(widget.circle.id)) ?? widget.circle;
    final currentUserId = ref.watch(currentUserProvider)?.id;
    final members =
        ref.watch(circleMembersProvider(liveCircle.id)).valueOrNull ??
            const <CircleMember>[];
    final otherMembers =
        members.where((m) => m.userId != currentUserId).toList(growable: false);
    final presence = ref.watch(circlePresenceProvider(liveCircle.id));
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final maxHeight = MediaQuery.of(context).size.height * 0.85;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
              child: Row(
                children: [
                  Icon(Icons.share_rounded, color: scheme.primary, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Send to...',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Cancel',
                    onPressed:
                        _isSending ? null : () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            if (_isSending) ...[
              if (_statusLabel != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                  child: Text(
                    _statusLabel!,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              LinearProgressIndicator(value: _progress, minHeight: 3),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: _SharePreviewCard(payload: widget.payload),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: TextField(
                controller: _captionController,
                enabled: !_isSending,
                textCapitalization: TextCapitalization.sentences,
                minLines: 1,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: widget.payload.hasMedia
                      ? 'Caption (optional)'
                      : 'Message / Link',
                  hintText: widget.payload.hasMedia
                      ? 'Add a note...'
                      : 'Add or edit message...',
                  prefixIcon: Icon(
                    widget.payload.hasMedia
                        ? Icons.short_text_rounded
                        : Icons.chat_bubble_outline_rounded,
                  ),
                ),
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 6),
                children: [
                  ListTile(
                    enabled: !_isSending,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 4,
                    ),
                    leading: GroupAvatar(
                      avatarUrl: liveCircle.avatarUrl,
                      radius: 22,
                    ),
                    title: const Text(
                      'Family Room',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(liveCircle.name),
                    trailing: FilledButton.tonalIcon(
                      onPressed: _isSending
                          ? null
                          : () => _sendToTarget(
                                circle: liveCircle,
                                title: 'Family Room',
                              ),
                      icon: const Icon(Icons.send_rounded, size: 16),
                      label: const Text('Send'),
                    ),
                    onTap: _isSending
                        ? null
                        : () => _sendToTarget(
                              circle: liveCircle,
                              title: 'Family Room',
                            ),
                  ),
                  if (otherMembers.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
                      child: Text(
                        'Direct Messages',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    ...otherMembers.map((member) {
                      final name = member.profile.displayName.trim().isNotEmpty
                          ? member.profile.displayName.trim()
                          : 'Family Member';
                      final isMemberOnline =
                          presence.isUserOnline(member.userId);
                      return ListTile(
                        enabled: !_isSending,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 2,
                        ),
                        leading: UserAvatar(
                          displayName: name,
                          avatarUrl: member.profile.avatarUrl,
                          seed: member.userId,
                          radius: 20,
                          showOnlineIndicator: true,
                          isOnline: isMemberOnline,
                          enableViewer: false,
                        ),
                        title: Text(
                          name,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(isMemberOnline ? 'Online' : 'Direct Message'),
                        trailing: IconButton.filledTonal(
                          tooltip: 'Send to $name',
                          onPressed: _isSending
                              ? null
                              : () => _sendToTarget(
                                    circle: liveCircle,
                                    title: name,
                                    peerUserId: member.userId,
                                  ),
                          icon: const Icon(Icons.send_rounded, size: 18),
                        ),
                        onTap: _isSending
                            ? null
                            : () => _sendToTarget(
                                  circle: liveCircle,
                                  title: name,
                                  peerUserId: member.userId,
                                ),
                      );
                    }),
                  ],
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SharePreviewCard extends StatelessWidget {
  const _SharePreviewCard({required this.payload});

  final SharedPayload payload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    if (payload.hasMedia) {
      final first = payload.mediaFiles.first;
      final count = payload.mediaFiles.length;
      final type = first.attachmentType;

      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 56,
                height: 56,
                child: type == 'image'
                    ? Image.file(
                        File(first.path),
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Container(
                          color: scheme.primaryContainer,
                          child: Icon(Icons.image_outlined, color: scheme.primary),
                        ),
                      )
                    : Container(
                        color: scheme.primaryContainer,
                        child: Icon(
                          type == 'video'
                              ? Icons.videocam_rounded
                              : (type == 'audio'
                                  ? Icons.audiotrack_rounded
                                  : Icons.insert_drive_file_rounded),
                          color: scheme.onPrimaryContainer,
                          size: 28,
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    count == 1
                        ? first.name
                        : '$count ${type == 'image' ? 'photos' : (type == 'video' ? 'videos' : 'files')} selected',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    type == 'image'
                        ? 'Image attachment'
                        : (type == 'video'
                            ? 'Video attachment (auto-compressed if needed)'
                            : 'File attachment'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (count > 1)
              Chip(
                label: Text('$count'),
                visualDensity: VisualDensity.compact,
              ),
          ],
        ),
      );
    }

    final text = (payload.text ?? '').trim();
    final isUrl = text.contains('http://') || text.contains('https://');
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              isUrl ? Icons.link_rounded : Icons.notes_rounded,
              color: scheme.onPrimaryContainer,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if ((payload.subject ?? '').isNotEmpty)
                  Text(
                    payload.subject!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                Text(
                  text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: isUrl ? scheme.primary : scheme.onSurfaceVariant,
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
