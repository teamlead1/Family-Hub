import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

/// Metadata describing a newer Family Hub release on GitHub.
class AppUpdateInfo {
  const AppUpdateInfo({
    required this.latestVersion,
    required this.currentVersion,
    required this.releaseNotes,
    required this.downloadUrl,
    this.fileSizeBytes,
  });

  final String latestVersion;
  final String currentVersion;
  final String releaseNotes;
  final String downloadUrl;
  final int? fileSizeBytes;
}

final appUpdateServiceProvider = Provider<AppUpdateService>((ref) {
  return AppUpdateService();
});

/// Checks GitHub Releases for newer APKs, streams downloads to temp storage,
/// and invokes Android's package installer.
class AppUpdateService {
  static const String _latestReleaseUrl =
      'https://api.github.com/repos/teamlead1/Family-Hub/releases/latest';
  static const Duration _checkTimeout = Duration(seconds: 10);
  static const Duration _downloadConnectTimeout = Duration(seconds: 30);

  /// Guards automatic update checks so they run at most once per app session.
  static bool hasCheckedThisSession = false;

  /// Strips a leading `v` and any `+build`/`-pre` suffix from [rawVersion].
  static String normalizeVersion(String rawVersion) {
    var v = rawVersion.trim();
    if (v.startsWith('v') || v.startsWith('V')) {
      v = v.substring(1);
    }
    return v.split(RegExp(r'[+\-]')).first.trim();
  }

  /// Returns `true` when [latestVersion] is numerically newer than [currentVersion].
  static bool isNewerVersion(String latestVersion, String currentVersion) {
    final latestParts = _parseVersionParts(normalizeVersion(latestVersion));
    final currentParts = _parseVersionParts(normalizeVersion(currentVersion));
    final len = math.max(latestParts.length, currentParts.length);

    for (var i = 0; i < len; i++) {
      final a = i < latestParts.length ? latestParts[i] : 0;
      final b = i < currentParts.length ? currentParts[i] : 0;
      if (a > b) return true;
      if (a < b) return false;
    }
    return false;
  }

  static List<int> _parseVersionParts(String version) {
    if (version.isEmpty) return const [0, 0, 0];
    return version
        .split('.')
        .map((segment) => int.tryParse(segment.trim()) ?? 0)
        .toList(growable: false);
  }

  /// Returns the currently installed app semantic version (e.g. `1.0.0`).
  Future<String> getCurrentVersion() async {
    final info = await PackageInfo.fromPlatform();
    return normalizeVersion(info.version);
  }

  /// Fetches the latest GitHub Release and returns [AppUpdateInfo] if newer.
  ///
  /// When [throwOnError] is `false` (default for silent startup checks), network,
  /// timeout, and API rate-limit failures return `null`.
  Future<AppUpdateInfo?> checkForUpdate({bool throwOnError = false}) async {
    try {
      final response = await http
          .get(
            Uri.parse(_latestReleaseUrl),
            headers: const {
              'Accept': 'application/vnd.github+json',
              'User-Agent': 'Family-Hub-Android',
            },
          )
          .timeout(_checkTimeout);

      if (response.statusCode != 200) {
        if (throwOnError) {
          throw HttpException(
            'Update check returned HTTP ${response.statusCode}',
          );
        }
        return null;
      }

      final payload = jsonDecode(response.body);
      if (payload is! Map<String, dynamic>) return null;

      final tagName = (payload['tag_name'] as String?)?.trim() ?? '';
      final latestVersion = normalizeVersion(tagName);
      if (latestVersion.isEmpty) return null;

      final currentVersion = await getCurrentVersion();
      if (!isNewerVersion(latestVersion, currentVersion)) {
        return null;
      }

      final rawAssets = payload['assets'];
      if (rawAssets is! List) return null;

      final asset = _pickApkAsset(rawAssets);
      if (asset == null) return null;

      final downloadUrl = (asset['browser_download_url'] as String?)?.trim();
      if (downloadUrl == null || downloadUrl.isEmpty) return null;

      final body = (payload['body'] as String?)?.trim() ?? '';
      final releaseNotes = body.isNotEmpty
          ? body
          : 'Bug fixes and performance improvements.';

      return AppUpdateInfo(
        latestVersion: latestVersion,
        currentVersion: currentVersion,
        releaseNotes: releaseNotes,
        downloadUrl: downloadUrl,
        fileSizeBytes: asset['size'] as int?,
      );
    } catch (_) {
      if (throwOnError) rethrow;
      return null;
    }
  }

  Map<String, dynamic>? _pickApkAsset(List<dynamic> rawAssets) {
    final maps = rawAssets
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .where((m) {
      final name = (m['name'] as String?)?.toLowerCase() ?? '';
      final url = (m['browser_download_url'] as String?) ?? '';
      return name.endsWith('.apk') && url.isNotEmpty;
    }).toList();

    if (maps.isEmpty) return null;

    for (final asset in maps) {
      if (asset['name'] == 'app-arm64-v8a-release.apk') return asset;
    }
    for (final asset in maps) {
      if (asset['name'] == 'Family-Hub.apk') return asset;
    }
    return maps.first;
  }

  /// Downloads the APK at [downloadUrl] to temporary storage while reporting
  /// progress (`0.0..1.0`), then opens the Android package installer.
  Future<void> downloadAndInstallUpdate(
    String downloadUrl,
    void Function(double progress) onProgress,
  ) async {
    final tempDir = await getTemporaryDirectory();
    final targetFile = File('${tempDir.path}/family_hub_update.apk');
    final partFile = File('${targetFile.path}.part');
    final client = http.Client();

    try {
      final request = http.Request('GET', Uri.parse(downloadUrl))
        ..headers.addAll(const {
          'Accept': 'application/octet-stream',
          'User-Agent': 'Family-Hub-Android',
        });

      final response =
          await client.send(request).timeout(_downloadConnectTimeout);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Download failed (HTTP ${response.statusCode})',
          uri: Uri.parse(downloadUrl),
        );
      }

      final totalBytes = response.contentLength ?? 0;
      var receivedBytes = 0;
      var lastReportedPercent = -1;
      final sink = partFile.openWrite();

      try {
        await for (final chunk in response.stream) {
          sink.add(chunk);
          receivedBytes += chunk.length;
          if (totalBytes > 0) {
            final progress = (receivedBytes / totalBytes).clamp(0.0, 1.0);
            final percent = (progress * 100).floor();
            if (percent != lastReportedPercent) {
              lastReportedPercent = percent;
              onProgress(progress);
            }
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      final writtenBytes = await partFile.length();
      if (writtenBytes <= 0 ||
          (totalBytes > 0 && writtenBytes < totalBytes)) {
        throw const FileSystemException('Downloaded APK is incomplete.');
      }

      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      final apkFile = await partFile.rename(targetFile.path);
      onProgress(1.0);

      final result = await OpenFilex.open(
        apkFile.path,
        type: 'application/vnd.android.package-archive',
      );
      if (result.type != ResultType.done) {
        throw StateError(
          result.message.isNotEmpty
              ? result.message
              : 'Could not launch Android package installer.',
        );
      }
    } catch (_) {
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      client.close();
    }
  }
}
