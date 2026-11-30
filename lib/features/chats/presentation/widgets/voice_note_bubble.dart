import 'dart:async';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/chat_message.dart';
import '../chat_providers.dart';

/// Coordinates exclusive voice-note playback so only one note plays at a time.
final activeVoiceNoteIdProvider = StateProvider<String?>((ref) => null);

/// Compact Material 3 voice note player with live waveform scrubbing,
/// duration readout, single-active-playback coordination, and 1x/1.5x/2x speed.
class VoiceNoteBubble extends ConsumerStatefulWidget {
  const VoiceNoteBubble({
    super.key,
    required this.message,
    required this.isMe,
  });

  final ChatMessage message;
  final bool isMe;

  @override
  ConsumerState<VoiceNoteBubble> createState() => _VoiceNoteBubbleState();
}

class _VoiceNoteBubbleState extends ConsumerState<VoiceNoteBubble> {
  static const List<double> _speedSteps = [1.0, 1.5, 2.0];
  static const List<double> _fallbackWaveform = [
    0.28, 0.48, 0.72, 0.42, 0.88, 0.65, 0.35, 0.78, 0.92, 0.54,
    0.40, 0.75, 0.60, 0.32, 0.85, 0.68, 0.46, 0.80, 0.56, 0.38,
    0.66, 0.74, 0.44, 0.30,
  ];

  final AudioPlayer _player = AudioPlayer();
  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<void>? _completeSub;

  bool _isPlaying = false;
  bool _hasLoadedSource = false;
  int _speedIndex = 0;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  @override
  void initState() {
    super.initState();
    final initialMs =
        (widget.message.attachmentMeta?['duration_ms'] as num?)?.toInt();
    if (initialMs != null && initialMs > 0) {
      _duration = Duration(milliseconds: initialMs);
    }

    _stateSub = _player.onPlayerStateChanged.listen((state) {
      if (!mounted) return;
      final playing = state == PlayerState.playing;
      if (_isPlaying != playing) {
        setState(() => _isPlaying = playing);
      }
    });
    _posSub = _player.onPositionChanged.listen((pos) {
      if (mounted) setState(() => _position = pos);
    });
    _durSub = _player.onDurationChanged.listen((dur) {
      if (mounted && dur > Duration.zero) {
        setState(() => _duration = dur);
      }
    });
    _completeSub = _player.onPlayerComplete.listen((_) {
      if (!mounted) return;
      if (ref.read(activeVoiceNoteIdProvider) == widget.message.id) {
        ref.read(activeVoiceNoteIdProvider.notifier).state = null;
      }
      setState(() {
        _isPlaying = false;
        _position = Duration.zero;
      });
    });
  }

  @override
  void didUpdateWidget(covariant VoiceNoteBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.id != widget.message.id ||
        oldWidget.message.imageUrl != widget.message.imageUrl) {
      _hasLoadedSource = false;
      _position = Duration.zero;
      final initialMs =
          (widget.message.attachmentMeta?['duration_ms'] as num?)?.toInt();
      _duration = (initialMs != null && initialMs > 0)
          ? Duration(milliseconds: initialMs)
          : Duration.zero;
      unawaited(_player.stop());
    }
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _completeSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  List<double> _resolveWaveformBars() {
    final raw = widget.message.attachmentMeta?['amplitudes'];
    if (raw is List && raw.isNotEmpty) {
      final parsed = raw
          .whereType<num>()
          .map((n) => n.toDouble().clamp(0.12, 1.0))
          .toList(growable: false);
      if (parsed.isNotEmpty) return parsed;
    }
    return _fallbackWaveform;
  }

  Future<void> _togglePlay(String signedUrl) async {
    HapticFeedback.selectionClick();
    if (_isPlaying) {
      await _player.pause();
      if (ref.read(activeVoiceNoteIdProvider) == widget.message.id) {
        ref.read(activeVoiceNoteIdProvider.notifier).state = null;
      }
      return;
    }

    ref.read(activeVoiceNoteIdProvider.notifier).state = widget.message.id;
    final rate = _speedSteps[_speedIndex];

    if (_hasLoadedSource && _position > Duration.zero && _position < _duration) {
      await _player.setPlaybackRate(rate);
      await _player.resume();
    } else {
      await _player.setSourceUrl(signedUrl);
      await _player.setPlaybackRate(rate);
      _hasLoadedSource = true;
      await _player.resume();
    }
  }

  Future<void> _cycleSpeed() async {
    HapticFeedback.selectionClick();
    setState(() {
      _speedIndex = (_speedIndex + 1) % _speedSteps.length;
    });
    if (_isPlaying || _hasLoadedSource) {
      await _player.setPlaybackRate(_speedSteps[_speedIndex]);
    }
  }

  Future<void> _seekToFraction(double fraction, String signedUrl) async {
    final clamped = fraction.clamp(0.0, 1.0);
    if (_duration <= Duration.zero) return;
    final target = Duration(
      milliseconds: (_duration.inMilliseconds * clamped).round(),
    );
    setState(() => _position = target);
    if (!_hasLoadedSource) {
      await _player.setSourceUrl(signedUrl);
      _hasLoadedSource = true;
    }
    await _player.seek(target);
  }

  String _formatDuration(Duration d) {
    final mins = d.inMinutes;
    final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(activeVoiceNoteIdProvider, (_, next) {
      if (next != widget.message.id && _isPlaying) {
        unawaited(_player.pause());
      }
    });

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final path = (widget.message.imageUrl ?? '').trim();
    final urlAsync = ref.watch(signedImageUrlProvider(path));
    final bars = _resolveWaveformBars();
    final speed = _speedSteps[_speedIndex];
    final speedLabel = speed == 1.0
        ? '1x'
        : (speed == 1.5 ? '1.5x' : '2x');

    final progress = _duration.inMilliseconds > 0
        ? (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final shownDuration = _isPlaying || _position > Duration.zero
        ? _position
        : _duration;

    return Container(
      width: 248,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: widget.isMe ? 0.45 : 0.72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: urlAsync.when(
        loading: () => const SizedBox(
          height: 46,
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ),
        error: (_, _) => Row(
          children: [
            Icon(Icons.mic_off_outlined, size: 20, color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Text(
              'Voice note unavailable',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        data: (signedUrl) => Row(
          children: [
            IconButton.filled(
              visualDensity: VisualDensity.compact,
              onPressed: () => _togglePlay(signedUrl),
              icon: Icon(
                _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                size: 22,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final barAreaWidth = math.max(40.0, constraints.maxWidth);
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (d) => _seekToFraction(
                          d.localPosition.dx / barAreaWidth,
                          signedUrl,
                        ),
                        onHorizontalDragUpdate: (d) => _seekToFraction(
                          d.localPosition.dx / barAreaWidth,
                          signedUrl,
                        ),
                        child: SizedBox(
                          height: 28,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: List.generate(bars.length, (i) {
                              final barFraction = (i + 0.5) / bars.length;
                              final isPlayed = progress > 0 && barFraction <= progress;
                              return Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 0.9,
                                  ),
                                  child: Align(
                                    alignment: Alignment.center,
                                    child: Container(
                                      height: 6 + (bars[i] * 18),
                                      decoration: BoxDecoration(
                                        color: isPlayed
                                            ? scheme.primary
                                            : scheme.onSurfaceVariant
                                                .withValues(alpha: 0.35),
                                        borderRadius: BorderRadius.circular(2),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }),
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 2),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _formatDuration(shownDuration),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: _cycleSpeed,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: _speedIndex == 0
                                ? scheme.surfaceContainerHighest
                                : scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            speedLabel,
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: _speedIndex == 0
                                  ? scheme.onSurfaceVariant
                                  : scheme.onPrimaryContainer,
                            ),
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
    );
  }
}
