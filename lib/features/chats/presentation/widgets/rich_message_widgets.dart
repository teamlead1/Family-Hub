import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../../../../core/supabase/supabase_providers.dart';
import '../../../../core/widgets/pressable_scale.dart';
import '../../../../core/widgets/user_avatar.dart';
import '../../../circle/domain/circle.dart';
import '../../domain/chat_message.dart';
import '../../domain/message_reaction.dart';
import '../chat_providers.dart';

String _formatFileSize(int? bytes) {
  if (bytes == null || bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// Compact grouped emoji reaction pills below a message bubble.
class ReactionPillsRow extends StatelessWidget {
  const ReactionPillsRow({
    super.key,
    required this.reactions,
    required this.currentUserId,
    required this.onTap,
  });

  final List<MessageReaction> reactions;
  final String? currentUserId;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    if (reactions.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final counts = <String, int>{};
    String? myEmoji;
    for (final r in reactions) {
      counts[r.emoji] = (counts[r.emoji] ?? 0) + 1;
      if (r.userId == currentUserId) {
        myEmoji = r.emoji;
      }
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          child: Wrap(
            key: ValueKey(counts.entries.map((e) => '${e.key}${e.value}').join()),
            spacing: 4,
            runSpacing: 4,
            children: counts.entries.map((entry) {
              final isMine = entry.key == myEmoji;
              return PressableScale(
                scaleDown: 0.94,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: isMine
                        ? scheme.primaryContainer
                        : scheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: isMine
                          ? scheme.primary
                          : scheme.outlineVariant.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Text(
                    '${entry.key} ${entry.value}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: isMine ? FontWeight.w700 : FontWeight.w500,
                      color: isMine
                          ? scheme.onPrimaryContainer
                          : scheme.onSurface,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }
}

/// Bottom sheet listing everyone who reacted to a message.
void showWhoReactedSheet(
  BuildContext context, {
  required List<MessageReaction> reactions,
  required Map<String, CircleMember> memberMap,
}) {
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            child: Text(
              'Reactions (${reactions.length})',
              style: Theme.of(sheetContext).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
          const SizedBox(height: 4),
          ...reactions.map((r) {
            final member = memberMap[r.userId];
            final name = (member?.profile.displayName.isNotEmpty ?? false)
                ? member!.profile.displayName
                : 'Family Member';
            return ListTile(
              leading: UserAvatar(
                displayName: name,
                avatarUrl: member?.profile.avatarUrl,
                seed: r.userId,
                radius: 18,
              ),
              title: Text(name),
              trailing: Text(r.emoji, style: const TextStyle(fontSize: 22)),
            );
          }),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

/// Styled video message card that auto-saves received videos locally,
/// triggers temporary cloud cleanup after receipt, and plays offline.
class VideoBubbleCard extends ConsumerStatefulWidget {
  const VideoBubbleCard({super.key, required this.message});

  final ChatMessage message;

  @override
  ConsumerState<VideoBubbleCard> createState() => _VideoBubbleCardState();
}

class _VideoBubbleCardState extends ConsumerState<VideoBubbleCard> {
  File? _localFile;
  String? _remoteUrl;
  bool _checkingLocal = true;
  bool _isDownloading = false;
  double? _downloadProgress;
  bool _downloadFailed = false;
  bool _cloudPurged = false;

  @override
  void initState() {
    super.initState();
    _resolveOrAutoDownload();
  }

  @override
  void didUpdateWidget(covariant VideoBubbleCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldPath = oldWidget.message.imageUrl ?? '';
    final newPath = widget.message.imageUrl ?? '';
    if (oldWidget.message.id != widget.message.id || oldPath != newPath) {
      _localFile = null;
      _remoteUrl = null;
      _checkingLocal = true;
      _isDownloading = false;
      _downloadProgress = null;
      _downloadFailed = false;
      _cloudPurged = false;
      _resolveOrAutoDownload();
    } else if (_localFile == null &&
        !_isDownloading &&
        oldWidget.message.mediaPurgedAt != widget.message.mediaPurgedAt &&
        widget.message.mediaPurgedAt != null) {
      setState(() {
        _cloudPurged = true;
        _checkingLocal = false;
      });
    }
  }

  Future<void> _resolveOrAutoDownload({bool userInitiatedRetry = false}) async {
    final path = (widget.message.imageUrl ?? '').trim();
    if (path.isEmpty) {
      if (mounted) setState(() => _checkingLocal = false);
      return;
    }

    if (path.startsWith('http://') || path.startsWith('https://')) {
      if (mounted) {
        setState(() {
          _remoteUrl = path;
          _checkingLocal = false;
        });
      }
      return;
    }

    final localMedia = ref.read(localMediaServiceProvider);
    final chatRepo = ref.read(chatRepositoryProvider);
    final currentUserId = ref.read(supabaseClientProvider).auth.currentUser?.id;

    final existing = await localMedia.findLocalMedia(path);
    if (existing != null) {
      if (currentUserId != null &&
          widget.message.senderId != currentUserId &&
          widget.message.mediaPurgedAt == null) {
        unawaited(chatRepo.acknowledgeAndCleanupMedia(widget.message));
      }
      if (!mounted) return;
      setState(() {
        _localFile = existing;
        _checkingLocal = false;
        _isDownloading = false;
        _downloadFailed = false;
      });
      return;
    }

    if (widget.message.mediaPurgedAt != null) {
      if (mounted) {
        setState(() {
          _cloudPurged = true;
          _checkingLocal = false;
          _isDownloading = false;
        });
      }
      return;
    }

    if (_isDownloading || (_downloadFailed && !userInitiatedRetry)) {
      if (mounted && _checkingLocal) {
        setState(() => _checkingLocal = false);
      }
      return;
    }

    if (mounted) {
      setState(() {
        _checkingLocal = false;
        _isDownloading = true;
        _downloadFailed = false;
        _downloadProgress = localMedia.activeProgressFor(path);
      });
    }

    try {
      final downloaded = await localMedia.downloadToLocal(
        storagePath: path,
        getSignedUrl: () => chatRepo.getSignedImageUrl(path),
        onProgress: (p) {
          if (!mounted) return;
          setState(() => _downloadProgress = p);
        },
      );

      // Acknowledge & trigger cloud cleanup even if widget unmounted mid-transfer.
      await chatRepo.acknowledgeAndCleanupMedia(widget.message);

      if (!mounted) return;
      setState(() {
        _localFile = downloaded;
        _isDownloading = false;
        _downloadProgress = null;
        _downloadFailed = false;
      });
    } catch (e) {
      if (!mounted) return;
      final errText = e.toString().toLowerCase();
      final missingInCloud = errText.contains('404') ||
          errText.contains('not_found') ||
          errText.contains('object not found');
      setState(() {
        _isDownloading = false;
        _downloadProgress = null;
        _cloudPurged = missingInCloud;
        _downloadFailed = !missingInCloud;
      });
    }
  }

  void _openVideo(String fileName) {
    final local = _localFile;
    final remote = _remoteUrl;
    if (local == null && remote == null) {
      if (_downloadFailed && !_isDownloading && !_cloudPurged) {
        _resolveOrAutoDownload(userInitiatedRetry: true);
      }
      return;
    }

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _FullScreenVideoDialog(
          localFile: local,
          videoUrl: remote,
          title: fileName,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fileName =
        (widget.message.attachmentMeta?['file_name'] as String?) ?? 'Video';
    final fileSize = widget.message.attachmentMeta?['file_size'] as int?;
    final sizeLabel = _formatFileSize(fileSize);

    String statusText;
    IconData leadingIcon;
    Color leadingBg = scheme.primary;
    Color leadingFg = scheme.onPrimary;

    if (_localFile != null || _remoteUrl != null) {
      statusText = sizeLabel.isNotEmpty
          ? 'Tap to play • $sizeLabel'
          : 'Tap to play';
      leadingIcon = Icons.play_arrow_rounded;
    } else if (_cloudPurged) {
      statusText = sizeLabel.isNotEmpty
          ? 'Cleaned from cloud • $sizeLabel'
          : 'Cleaned from cloud';
      leadingIcon = Icons.cloud_done_outlined;
      leadingBg = scheme.surfaceContainerHighest;
      leadingFg = scheme.onSurfaceVariant;
    } else if (_downloadFailed) {
      statusText = sizeLabel.isNotEmpty
          ? 'Tap to retry download • $sizeLabel'
          : 'Tap to retry download';
      leadingIcon = Icons.refresh_rounded;
      leadingBg = scheme.errorContainer;
      leadingFg = scheme.onErrorContainer;
    } else {
      final pct = _downloadProgress != null
          ? ' ${(_downloadProgress! * 100).round()}%'
          : '';
      statusText = sizeLabel.isNotEmpty
          ? 'Saving$pct... • $sizeLabel'
          : 'Saving$pct...';
      leadingIcon = Icons.downloading_rounded;
    }

    return RepaintBoundary(
      child: GestureDetector(
        onTap: () => _openVideo(fileName),
        child: Container(
          width: 240,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: leadingBg,
                  shape: BoxShape.circle,
                ),
                child: (_checkingLocal || _isDownloading) &&
                        _localFile == null &&
                        _remoteUrl == null
                    ? Padding(
                        padding: const EdgeInsets.all(10),
                        child: CircularProgressIndicator(
                          value: _downloadProgress,
                          strokeWidth: 2.5,
                          color: leadingFg,
                        ),
                      )
                    : Icon(leadingIcon, color: leadingFg, size: 26),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        if (_localFile != null) ...[
                          Icon(
                            Icons.offline_pin_rounded,
                            size: 13,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: Text(
                            statusText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FullScreenVideoDialog extends StatefulWidget {
  const _FullScreenVideoDialog({
    this.localFile,
    this.videoUrl,
    required this.title,
  }) : assert(localFile != null || videoUrl != null);

  final File? localFile;
  final String? videoUrl;
  final String title;

  @override
  State<_FullScreenVideoDialog> createState() => _FullScreenVideoDialogState();
}

class _FullScreenVideoDialogState extends State<_FullScreenVideoDialog> {
  late final VideoPlayerController _controller;
  bool _initialized = false;
  bool _hasError = false;

  @override
  void initState() {
    super.initState();
    _controller = widget.localFile != null
        ? VideoPlayerController.file(widget.localFile!)
        : VideoPlayerController.networkUrl(Uri.parse(widget.videoUrl!));
    _controller.initialize().then((_) {
      if (!mounted) return;
      setState(() => _initialized = true);
      _controller.play();
    }).catchError((_) {
      if (mounted) setState(() => _hasError = true);
    });
    _controller.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: scheme.scrim,
      appBar: AppBar(
        backgroundColor: scheme.scrim,
        foregroundColor: scheme.surface,
        title: Text(widget.title, overflow: TextOverflow.ellipsis),
      ),
      body: Center(
        child: _hasError
            ? Icon(Icons.error_outline, color: scheme.surface, size: 48)
            : !_initialized
                ? const CircularProgressIndicator()
                : Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: AspectRatio(
                          aspectRatio: _controller.value.aspectRatio,
                          child: VideoPlayer(_controller),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: VideoProgressIndicator(
                          _controller,
                          allowScrubbing: true,
                          colors: VideoProgressColors(
                            playedColor: scheme.primary,
                            bufferedColor:
                                scheme.surface.withValues(alpha: 0.3),
                            backgroundColor:
                                scheme.surface.withValues(alpha: 0.15),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      IconButton.filled(
                        iconSize: 32,
                        onPressed: () {
                          _controller.value.isPlaying
                              ? _controller.pause()
                              : _controller.play();
                        },
                        icon: Icon(
                          _controller.value.isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                      ),
                    ],
                  ),
      ),
    );
  }
}

/// Inline audio player bubble using `audioplayers`.
class AudioBubblePlayer extends ConsumerStatefulWidget {
  const AudioBubblePlayer({super.key, required this.message});

  final ChatMessage message;

  @override
  ConsumerState<AudioBubblePlayer> createState() => _AudioBubblePlayerState();
}

class _AudioBubblePlayerState extends ConsumerState<AudioBubblePlayer> {
  final AudioPlayer _player = AudioPlayer();
  bool _isPlaying = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  @override
  void initState() {
    super.initState();
    _player.onPlayerStateChanged.listen((state) {
      if (!mounted) return;
      setState(() => _isPlaying = state == PlayerState.playing);
    });
    _player.onPositionChanged.listen((pos) {
      if (mounted) setState(() => _position = pos);
    });
    _player.onDurationChanged.listen((dur) {
      if (mounted) setState(() => _duration = dur);
    });
    _player.onPlayerComplete.listen((_) {
      if (mounted) {
        setState(() {
          _isPlaying = false;
          _position = Duration.zero;
        });
      }
    });
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  String _formatDuration(Duration d) {
    final mins = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final path = widget.message.imageUrl ?? '';
    final fileName =
        (widget.message.attachmentMeta?['file_name'] as String?) ?? 'Audio';
    final urlAsync = ref.watch(signedImageUrlProvider(path));
    final maxMs = _duration.inMilliseconds > 0
        ? _duration.inMilliseconds.toDouble()
        : 1.0;

    return RepaintBoundary(
      child: Container(
        width: 240,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: urlAsync.when(
        loading: () => const SizedBox(
          height: 48,
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ),
        error: (_, _) => const Row(
          children: [
            Icon(Icons.audio_file_outlined),
            SizedBox(width: 8),
            Text('Audio unavailable'),
          ],
        ),
        data: (signedUrl) => Row(
          children: [
            IconButton.filledTonal(
              onPressed: () async {
                HapticFeedback.selectionClick();
                if (_isPlaying) {
                  await _player.pause();
                } else {
                  await _player.play(UrlSource(signedUrl));
                }
              },
              icon: Icon(
                _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape:
                          const RoundSliderThumbShape(enabledThumbRadius: 5),
                      overlayShape:
                          const RoundSliderOverlayShape(overlayRadius: 10),
                    ),
                    child: Slider(
                      value: _position.inMilliseconds
                          .toDouble()
                          .clamp(0.0, maxMs),
                      max: maxMs,
                      onChanged: (v) async {
                        await _player.seek(Duration(milliseconds: v.round()));
                      },
                    ),
                  ),
                  Text(
                    '${_formatDuration(_position)} / ${_formatDuration(_duration)}',
                    style: theme.textTheme.labelSmall?.copyWith(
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
    );
  }
}

/// Document / file bubble card that downloads to temp and opens with `open_filex`.
class FileBubbleCard extends ConsumerStatefulWidget {
  const FileBubbleCard({super.key, required this.message});

  final ChatMessage message;

  @override
  ConsumerState<FileBubbleCard> createState() => _FileBubbleCardState();
}

class _FileBubbleCardState extends ConsumerState<FileBubbleCard> {
  bool _isOpening = false;

  Future<void> _openFile(String signedUrl, String fileName) async {
    if (_isOpening) return;
    setState(() => _isOpening = true);
    try {
      final tempDir = await getTemporaryDirectory();
      final safeName = fileName.replaceAll(RegExp(r'[^\w\.\-]'), '_');
      final targetFile = File('${tempDir.path}/$safeName');

      final client = HttpClient();
      final request = await client.getUrl(Uri.parse(signedUrl));
      final response = await request.close();
      final sink = targetFile.openWrite();
      await response.pipe(sink);
      await sink.close();
      client.close();

      await OpenFilex.open(targetFile.path);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open file: $e')),
      );
    } finally {
      if (mounted) setState(() => _isOpening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final path = widget.message.imageUrl ?? '';
    final fileName =
        (widget.message.attachmentMeta?['file_name'] as String?) ?? 'Document';
    final fileSize = widget.message.attachmentMeta?['file_size'] as int?;
    final isPdf = fileName.toLowerCase().endsWith('.pdf');
    final urlAsync = ref.watch(signedImageUrlProvider(path));

    return urlAsync.when(
      loading: () => const SizedBox(
        width: 220,
        height: 60,
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      ),
      error: (_, _) => const Text('File unavailable'),
      data: (signedUrl) => RepaintBoundary(
        child: GestureDetector(
        onTap: () => _openFile(signedUrl, fileName),
        child: Container(
          width: 230,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: _isOpening
                    ? const Padding(
                        padding: EdgeInsets.all(10),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        isPdf
                            ? Icons.picture_as_pdf_rounded
                            : Icons.insert_drive_file_rounded,
                        color: scheme.primary,
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      fileName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (fileSize != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        '${_formatFileSize(fileSize)} • Tap to open',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

/// Location bubble card with Google Maps launcher.
class LocationBubbleCard extends StatelessWidget {
  const LocationBubbleCard({super.key, required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lat = (message.attachmentMeta?['lat'] as num?)?.toDouble() ?? 0.0;
    final lng = (message.attachmentMeta?['lng'] as num?)?.toDouble() ?? 0.0;

    return Container(
      width: 230,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(Icons.location_on_rounded, color: scheme.primary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Shared Location',
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${lat.toStringAsFixed(4)}, ${lng.toStringAsFixed(4)}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          FilledButton.tonalIcon(
            onPressed: () async {
              final uri = Uri.parse(
                'https://www.google.com/maps/search/?api=1&query=$lat,$lng',
              );
              await launchUrl(uri, mode: LaunchMode.externalApplication);
            },
            icon: const Icon(Icons.map_outlined, size: 18),
            label: const Text('Open in Google Maps'),
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
    );
  }
}

/// Contact bubble card with one-tap Call button.
class ContactBubbleCard extends StatelessWidget {
  const ContactBubbleCard({super.key, required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final name =
        (message.attachmentMeta?['contact_name'] as String?) ?? 'Contact';
    final phone = (message.attachmentMeta?['contact_phone'] as String?) ?? '';

    return Container(
      width: 230,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              UserAvatar(
                displayName: name,
                seed: name,
                radius: 20,
                enableViewer: false,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (phone.isNotEmpty)
                      Text(
                        phone,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (phone.isNotEmpty) ...[
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: () async {
                final uri = Uri(scheme: 'tel', path: phone);
                await launchUrl(uri);
              },
              icon: const Icon(Icons.call_outlined, size: 18),
              label: const Text('Call'),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
