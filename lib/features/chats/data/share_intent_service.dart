import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Represents a file copied from an Android share intent into app cache.
class SharedMediaItem {
  const SharedMediaItem({
    required this.path,
    required this.name,
    this.mimeType,
  });

  final String path;
  final String name;
  final String? mimeType;

  String get attachmentType {
    final mime = (mimeType ?? '').toLowerCase();
    if (mime.startsWith('image/')) return 'image';
    if (mime.startsWith('video/')) return 'video';
    if (mime.startsWith('audio/')) return 'audio';

    final lower = name.toLowerCase();
    if (lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.heic')) {
      return 'image';
    }
    if (lower.endsWith('.mp4') ||
        lower.endsWith('.mov') ||
        lower.endsWith('.mkv') ||
        lower.endsWith('.webm') ||
        lower.endsWith('.3gp')) {
      return 'video';
    }
    if (lower.endsWith('.mp3') ||
        lower.endsWith('.m4a') ||
        lower.endsWith('.wav') ||
        lower.endsWith('.ogg') ||
        lower.endsWith('.aac')) {
      return 'audio';
    }
    return 'file';
  }

  factory SharedMediaItem.fromMap(Map<dynamic, dynamic> map) {
    return SharedMediaItem(
      path: (map['path'] as String?) ?? '',
      name: (map['name'] as String?) ?? 'shared_file',
      mimeType: map['mimeType'] as String?,
    );
  }
}

/// Payload received from Android `ACTION_SEND` / `ACTION_SEND_MULTIPLE`.
class SharedPayload {
  const SharedPayload({
    this.text,
    this.subject,
    this.mimeType,
    this.mediaFiles = const [],
  });

  final String? text;
  final String? subject;
  final String? mimeType;
  final List<SharedMediaItem> mediaFiles;

  bool get hasMedia => mediaFiles.isNotEmpty;
  bool get hasText => (text ?? '').trim().isNotEmpty;
  bool get isEmpty => !hasMedia && !hasText;

  factory SharedPayload.fromMap(Map<dynamic, dynamic> map) {
    final rawMedia = (map['mediaFiles'] as List?) ?? const [];
    final media = rawMedia
        .whereType<Map<dynamic, dynamic>>()
        .map(SharedMediaItem.fromMap)
        .where((item) => item.path.isNotEmpty)
        .toList(growable: false);

    final rawText = (map['text'] as String?)?.trim();
    final rawSubject = (map['subject'] as String?)?.trim();
    return SharedPayload(
      text: (rawText != null && rawText.isNotEmpty) ? rawText : null,
      subject:
          (rawSubject != null && rawSubject.isNotEmpty) ? rawSubject : null,
      mimeType: map['mimeType'] as String?,
      mediaFiles: media,
    );
  }
}

final pendingShareProvider =
    StateNotifierProvider<ShareIntentNotifier, SharedPayload?>((ref) {
  return ShareIntentNotifier();
});

/// Bridges cold-start and warm-start Android share intents from `MainActivity`
/// into Riverpod state.
class ShareIntentNotifier extends StateNotifier<SharedPayload?> {
  ShareIntentNotifier() : super(null);

  static const MethodChannel _channel =
      MethodChannel('com.familyhub.family_hub/share_intent');

  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onShareReceived' && call.arguments is Map) {
        final payload =
            SharedPayload.fromMap(call.arguments as Map<dynamic, dynamic>);
        if (!payload.isEmpty && mounted) {
          state = payload;
        }
      }
    });

    try {
      final raw = await _channel.invokeMethod<dynamic>('getInitialShare');
      if (raw is Map) {
        final payload = SharedPayload.fromMap(raw);
        if (!payload.isEmpty && mounted) {
          state = payload;
        }
      }
    } catch (_) {
      // Safe no-op on non-Android or tests.
    }
  }

  void clear() {
    state = null;
    try {
      _channel.invokeMethod<bool>('clearInitialShare');
    } catch (_) {}
  }
}
