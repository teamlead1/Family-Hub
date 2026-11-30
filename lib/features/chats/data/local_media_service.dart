import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:path_provider/path_provider.dart';
import 'package:video_compress_next/video_compress_next.dart';

/// Result of preparing a video for chat upload.
class PreparedVideoUpload {
  const PreparedVideoUpload({
    required this.file,
    required this.originalBytes,
    required this.outputBytes,
    required this.wasCompressed,
    required this.isTemporaryFile,
  });

  final File file;
  final int originalBytes;
  final int outputBytes;
  final bool wasCompressed;
  final bool isTemporaryFile;
}

/// Handles on-device video compression and persistent local media storage
/// so received videos play offline after Supabase Storage cleanup.
class LocalMediaService {
  static const int maxUploadBytes = 52428800; // 50 MB (Supabase Free max)
  static const int _targetCompressedBytes = 47185920; // 45 MB safety target
  static const int _skipCompressionThresholdBytes = 10485760; // 10 MB
  static const int _defaultVideoBitrate = 2000000; // ~2 Mbps at 720p30
  static const int _audioBitrateReserve = 128000;
  static const int _minVideoBitrate = 250000;

  final Map<String, Future<File>> _inFlightDownloads = {};
  final Map<String, double> _downloadProgress = {};

  Future<Directory> _mediaDirectory() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/family_hub_media');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _localFileFor(String storagePath) async {
    final dir = await _mediaDirectory();
    final safeName = storagePath.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_');
    return File('${dir.path}/$safeName');
  }

  /// Returns an already-downloaded local copy of [storagePath], if intact.
  Future<File?> findLocalMedia(String storagePath) async {
    final trimmed = storagePath.trim();
    if (trimmed.isEmpty ||
        trimmed.startsWith('http://') ||
        trimmed.startsWith('https://')) {
      return null;
    }

    final file = await _localFileFor(trimmed);
    if (!await file.exists()) return null;
    final size = await file.length();
    return size > 0 ? file : null;
  }

  /// Current normalized download progress (`0.0..1.0`) if a transfer is active.
  double? activeProgressFor(String storagePath) =>
      _downloadProgress[storagePath.trim()];

  /// Saves a sender's uploaded video copy into persistent local storage so
  /// cleanup by the recipient never breaks playback on the sender's device.
  Future<File> saveUploadedMediaCopy({
    required File sourceFile,
    required String storagePath,
  }) async {
    final target = await _localFileFor(storagePath.trim());
    if (await target.exists() && await target.length() > 0) {
      return target;
    }
    final part = File('${target.path}.part');
    try {
      await sourceFile.copy(part.path);
      if (await target.exists()) {
        await target.delete();
      }
      return await part.rename(target.path);
    } finally {
      if (await part.exists()) {
        try {
          await part.delete();
        } catch (_) {}
      }
    }
  }

  /// Downloads [storagePath] into persistent app documents storage once,
  /// deduplicating concurrent requests for the same path.
  Future<File> downloadToLocal({
    required String storagePath,
    required Future<String> Function() getSignedUrl,
    void Function(double progress)? onProgress,
  }) async {
    final key = storagePath.trim();
    final existing = await findLocalMedia(key);
    if (existing != null) return existing;

    final inFlight = _inFlightDownloads[key];
    if (inFlight != null) return inFlight;

    final future = _performDownload(
      storagePath: key,
      getSignedUrl: getSignedUrl,
      onProgress: onProgress,
    );
    _inFlightDownloads[key] = future;
    try {
      return await future;
    } finally {
      _inFlightDownloads.remove(key);
      _downloadProgress.remove(key);
    }
  }

  Future<File> _performDownload({
    required String storagePath,
    required Future<String> Function() getSignedUrl,
    void Function(double progress)? onProgress,
  }) async {
    final target = await _localFileFor(storagePath);
    final part = File('${target.path}.part');
    final client = HttpClient();

    try {
      final signedUrl = await getSignedUrl();
      final request = await client.getUrl(Uri.parse(signedUrl));
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Media download failed (${response.statusCode})',
          uri: Uri.parse(signedUrl),
        );
      }

      final totalBytes = response.contentLength;
      var receivedBytes = 0;
      final sink = part.openWrite();

      try {
        await for (final chunk in response) {
          sink.add(chunk);
          receivedBytes += chunk.length;
          if (totalBytes > 0) {
            final progress = (receivedBytes / totalBytes).clamp(0.0, 1.0);
            _downloadProgress[storagePath] = progress;
            onProgress?.call(progress);
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      final writtenBytes = await part.length();
      if (writtenBytes <= 0 ||
          (totalBytes > 0 && writtenBytes < totalBytes)) {
        throw const FileSystemException('Incomplete video download');
      }

      if (await target.exists()) {
        await target.delete();
      }
      return await part.rename(target.path);
    } catch (_) {
      if (await part.exists()) {
        try {
          await part.delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      client.close();
    }
  }

  /// Compresses [sourceFile] to 720p H.264/AAC targeting under 50 MB.
  Future<PreparedVideoUpload> compressVideoForUpload(
    File sourceFile, {
    void Function(double progress)? onProgress,
  }) async {
    final originalBytes = await sourceFile.length();
    VideoInfo? info;
    try {
      info = await VideoCompressor.getMediaInfo(sourceFile.path);
    } catch (_) {
      info = null;
    }

    if (info != null) {
      final shortSide = math.min(info.width, info.height);
      final isH264 = (info.videoMimeType ?? '').toLowerCase().contains('avc');
      if (originalBytes <= _skipCompressionThresholdBytes &&
          shortSide > 0 &&
          shortSide <= 720 &&
          isH264) {
        return PreparedVideoUpload(
          file: sourceFile,
          originalBytes: originalBytes,
          outputBytes: originalBytes,
          wasCompressed: false,
          isTemporaryFile: false,
        );
      }
    }

    final durationSeconds = math.max(1, info?.duration.inSeconds ?? 60);
    final maxTotalBps = (_targetCompressedBytes * 8) ~/ durationSeconds;
    final audioReserve = (info?.hasAudio ?? true) ? _audioBitrateReserve : 0;
    final budgetVideoBps = math.max(_minVideoBitrate, maxTotalBps - audioReserve);
    var targetVideoBps = math.min(_defaultVideoBitrate, budgetVideoBps);
    final sourceBitrate = info?.bitrate;
    if (sourceBitrate != null && sourceBitrate > 0) {
      targetVideoBps = math.min(targetVideoBps, sourceBitrate);
    }

    final task = VideoCompressor.compress(
      sourceFile.path,
      options: CompressOptions(
        maxShortSide: 720,
        maxFrameRate: 30,
        videoBitrate: targetVideoBps,
        codec: VideoCodec.h264,
      ),
    );

    final sub = task.progress.listen((p) {
      onProgress?.call(p.clamp(0.0, 1.0));
    });

    try {
      final result = await task.result;
      final compressedFile = File(result.path);
      final outputBytes = await compressedFile.length();

      if (outputBytes >= originalBytes && originalBytes <= maxUploadBytes) {
        await deleteTempFile(compressedFile);
        return PreparedVideoUpload(
          file: sourceFile,
          originalBytes: originalBytes,
          outputBytes: originalBytes,
          wasCompressed: false,
          isTemporaryFile: false,
        );
      }

      if (outputBytes > maxUploadBytes) {
        await deleteTempFile(compressedFile);
        final mb = (outputBytes / (1024 * 1024)).toStringAsFixed(1);
        throw ArgumentError(
          'Compressed video is still $mb MB (max 50 MB). Try a shorter clip.',
        );
      }

      return PreparedVideoUpload(
        file: compressedFile,
        originalBytes: originalBytes,
        outputBytes: outputBytes,
        wasCompressed: true,
        isTemporaryFile: true,
      );
    } catch (e) {
      if (e is ArgumentError) rethrow;
      if (originalBytes <= maxUploadBytes) {
        return PreparedVideoUpload(
          file: sourceFile,
          originalBytes: originalBytes,
          outputBytes: originalBytes,
          wasCompressed: false,
          isTemporaryFile: false,
        );
      }
      final mb = (originalBytes / (1024 * 1024)).toStringAsFixed(1);
      throw ArgumentError(
        'Could not compress $mb MB video under the 50 MB limit.',
      );
    } finally {
      await sub.cancel();
    }
  }

  /// Best-effort deletion of a temporary compressed file after upload completes.
  Future<void> deleteTempFile(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  /// Best-effort deletion of a locally persisted media file (e.g. unsend).
  Future<void> deleteLocalMedia(String storagePath) async {
    final trimmed = storagePath.trim();
    if (trimmed.isEmpty) return;
    try {
      final file = await _localFileFor(trimmed);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }
}
