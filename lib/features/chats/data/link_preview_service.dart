import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;

import '../../../core/network/connectivity_providers.dart';

final RegExp _rawUrlRegex = RegExp(
  r'https?://[^\s<>\[\]{}|\\^`"]+',
  caseSensitive: false,
);

/// Match slice describing a URL substring within message text.
class TextUrlMatch {
  const TextUrlMatch({
    required this.start,
    required this.end,
    required this.url,
  });

  final int start;
  final int end;
  final String url;
}

/// Extracts all `http://` and `https://` URLs in [text] with clean boundary
/// punctuation trimming (keeping balanced parentheses intact).
List<TextUrlMatch> extractUrlMatches(String text) {
  if (text.isEmpty) return const [];
  final matches = <TextUrlMatch>[];

  for (final match in _rawUrlRegex.allMatches(text)) {
    final start = match.start;
    var end = match.end;
    var candidate = text.substring(start, end);

    while (candidate.isNotEmpty) {
      final last = candidate[candidate.length - 1];
      if (last == '.' ||
          last == ',' ||
          last == '!' ||
          last == '?' ||
          last == ';' ||
          last == ':' ||
          last == "'" ||
          last == '"') {
        candidate = candidate.substring(0, candidate.length - 1);
        end--;
        continue;
      }
      if (last == ')' &&
          '('.allMatches(candidate).length < ')'.allMatches(candidate).length) {
        candidate = candidate.substring(0, candidate.length - 1);
        end--;
        continue;
      }
      if (last == ']' &&
          '['.allMatches(candidate).length < ']'.allMatches(candidate).length) {
        candidate = candidate.substring(0, candidate.length - 1);
        end--;
        continue;
      }
      break;
    }

    final uri = Uri.tryParse(candidate);
    if (uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty) {
      matches.add(TextUrlMatch(start: start, end: end, url: candidate));
    }
  }
  return matches;
}

/// Returns the first valid `http://` or `https://` URL in [text], or `null`.
String? extractFirstUrl(String text) {
  final matches = extractUrlMatches(text);
  return matches.isEmpty ? null : matches.first.url;
}

/// Cached client-side OpenGraph / HTML link preview metadata.
class LinkPreviewData {
  const LinkPreviewData({
    required this.url,
    required this.domain,
    this.title,
    this.description,
    this.imageUrl,
    required this.fetchedAt,
    this.isNegative = false,
    this.ttlSeconds = 604800,
  });

  final String url;
  final String domain;
  final String? title;
  final String? description;
  final String? imageUrl;
  final DateTime fetchedAt;
  final bool isNegative;
  final int ttlSeconds;

  bool get hasDisplayContent =>
      !isNegative &&
      ((title?.trim().isNotEmpty ?? false) ||
          (description?.trim().isNotEmpty ?? false) ||
          (imageUrl?.trim().isNotEmpty ?? false));

  bool get isExpired =>
      DateTime.now().toUtc().difference(fetchedAt.toUtc()).inSeconds >=
      ttlSeconds;

  factory LinkPreviewData.fromMap(Map<String, dynamic> map) {
    return LinkPreviewData(
      url: (map['url'] as String?) ?? '',
      domain: (map['domain'] as String?) ?? '',
      title: map['title'] as String?,
      description: map['description'] as String?,
      imageUrl: map['imageUrl'] as String?,
      fetchedAt: DateTime.parse(map['fetchedAt'] as String),
      isNegative: (map['isNegative'] as bool?) ?? false,
      ttlSeconds: (map['ttlSeconds'] as num?)?.toInt() ?? 604800,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'url': url,
      'domain': domain,
      'title': title,
      'description': description,
      'imageUrl': imageUrl,
      'fetchedAt': fetchedAt.toUtc().toIso8601String(),
      'isNegative': isNegative,
      'ttlSeconds': ttlSeconds,
    };
  }
}

final linkPreviewServiceProvider = Provider<LinkPreviewService>((ref) {
  return LinkPreviewService(Hive.box<dynamic>(LinkPreviewService.boxName));
});

final linkPreviewProvider = FutureProvider.autoDispose
    .family<LinkPreviewData?, String>((ref, url) {
  ref.watch(isOnlineProvider.select((v) => v.valueOrNull ?? true));
  return ref.watch(linkPreviewServiceProvider).getPreview(url);
});

/// Fetches OpenGraph / HTML link metadata strictly on-device (preserving E2EE)
/// and caches results—including short-TTL negative entries—in Hive (`link_previews`).
class LinkPreviewService {
  LinkPreviewService(this._box);

  static const String boxName = 'link_previews';
  static const Duration _timeout = Duration(seconds: 5);
  static const int _maxHtmlBytes = 393216; // 384 KB cap for head/OG tags
  static const int _positiveTtlSeconds = 7 * 24 * 60 * 60; // 7 days
  static const int _negativeTtlSeconds = 15 * 60; // 15 minutes
  static const Duration _networkCooldown = Duration(minutes: 2);
  static const String _browserUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  static final RegExp _metaTagRegex = RegExp(
    r'<meta\b[^>]*>',
    caseSensitive: false,
    dotAll: true,
  );
  static final RegExp _attrRegex = RegExp(
    r'''([a-zA-Z0-9_:\-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))''',
    dotAll: true,
  );
  static final RegExp _titleTagRegex = RegExp(
    r'<title\b[^>]*>(.*?)</title>',
    caseSensitive: false,
    dotAll: true,
  );

  final Box<dynamic> _box;
  final Map<String, LinkPreviewData> _memoryCache = {};
  final Map<String, Future<LinkPreviewData?>> _inFlight = {};
  final Map<String, DateTime> _networkCooldowns = {};

  /// Returns cached preview metadata or fetches it once on-device.
  /// Returns `null` on offline / blocked / missing metadata without throwing.
  Future<LinkPreviewData?> getPreview(String rawUrl) async {
    final normalized = rawUrl.trim();
    if (normalized.isEmpty) return null;

    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return null;
    }

    final cached = _readCached(normalized);
    if (cached != null && !cached.isExpired) {
      return cached.hasDisplayContent ? cached : null;
    }

    final cooldownUntil = _networkCooldowns[normalized];
    if (cooldownUntil != null && DateTime.now().isBefore(cooldownUntil)) {
      return null;
    }

    final active = _inFlight[normalized];
    if (active != null) return active;

    final future = _fetchAndCache(normalized, uri);
    _inFlight[normalized] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(normalized);
    }
  }

  LinkPreviewData? _readCached(String url) {
    final inMem = _memoryCache[url];
    if (inMem != null && !inMem.isExpired) {
      return inMem;
    }
    final raw = _box.get(url);
    if (raw is! String || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final data = LinkPreviewData.fromMap(map);
      if (!data.isExpired) {
        _memoryCache[url] = data;
      }
      return data;
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveCached(LinkPreviewData data) async {
    _memoryCache[data.url] = data;
    try {
      await _box.put(data.url, jsonEncode(data.toJson()));
    } catch (_) {}
  }

  Future<LinkPreviewData?> _fetchAndCache(String rawUrl, Uri uri) async {
    final domain = _cleanDomain(uri.host);
    final client = http.Client();

    try {
      final request = http.Request('GET', uri)
        ..followRedirects = true
        ..maxRedirects = 4
        ..headers.addAll(const {
          'User-Agent': _browserUserAgent,
          'Accept':
              'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'en-US,en;q=0.9',
        });

      final response = await client.send(request).timeout(_timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await _saveNegative(rawUrl, domain);
        return null;
      }

      final contentType =
          (response.headers['content-type'] ?? '').toLowerCase();
      if (contentType.isNotEmpty &&
          !contentType.contains('text/html') &&
          !contentType.contains('application/xhtml+xml')) {
        await _saveNegative(rawUrl, domain);
        return null;
      }

      final htmlBytes = <int>[];
      await for (final chunk in response.stream.timeout(_timeout)) {
        final remaining = _maxHtmlBytes - htmlBytes.length;
        if (remaining <= 0) break;
        if (chunk.length <= remaining) {
          htmlBytes.addAll(chunk);
        } else {
          htmlBytes.addAll(chunk.sublist(0, remaining));
          break;
        }
      }

      if (htmlBytes.isEmpty) {
        await _saveNegative(rawUrl, domain);
        return null;
      }

      final html = utf8.decode(htmlBytes, allowMalformed: true);
      final finalUri = response.request?.url ?? uri;
      final parsed = _parseMetadata(
        html: html,
        originalUrl: rawUrl,
        finalUri: finalUri,
      );

      if (parsed == null || !parsed.hasDisplayContent) {
        await _saveNegative(rawUrl, domain);
        return null;
      }

      await _saveCached(parsed);
      _networkCooldowns.remove(rawUrl);
      return parsed;
    } on TimeoutException {
      _networkCooldowns[rawUrl] = DateTime.now().add(_networkCooldown);
      return null;
    } on SocketException {
      _networkCooldowns[rawUrl] = DateTime.now().add(_networkCooldown);
      return null;
    } on http.ClientException {
      _networkCooldowns[rawUrl] = DateTime.now().add(_networkCooldown);
      return null;
    } catch (_) {
      await _saveNegative(rawUrl, domain);
      return null;
    } finally {
      client.close();
    }
  }

  Future<void> _saveNegative(String url, String domain) async {
    await _saveCached(
      LinkPreviewData(
        url: url,
        domain: domain,
        fetchedAt: DateTime.now().toUtc(),
        isNegative: true,
        ttlSeconds: _negativeTtlSeconds,
      ),
    );
  }

  LinkPreviewData? _parseMetadata({
    required String html,
    required String originalUrl,
    required Uri finalUri,
  }) {
    String? ogTitle;
    String? twitterTitle;
    String? ogDesc;
    String? twitterDesc;
    String? metaDesc;
    String? ogImage;
    String? ogImageSecure;
    String? twitterImage;

    for (final tagMatch in _metaTagRegex.allMatches(html)) {
      final tag = tagMatch.group(0);
      if (tag == null) continue;

      String? key;
      String? content;
      for (final attr in _attrRegex.allMatches(tag)) {
        final name = (attr.group(1) ?? '').toLowerCase();
        final value = attr.group(2) ?? attr.group(3) ?? attr.group(4) ?? '';
        if (name == 'property' || name == 'name') {
          key = value.trim().toLowerCase();
        } else if (name == 'content') {
          content = value.trim();
        }
      }

      if (key == null || content == null || content.isEmpty) continue;
      switch (key) {
        case 'og:title':
          ogTitle ??= content;
        case 'twitter:title':
          twitterTitle ??= content;
        case 'og:description':
          ogDesc ??= content;
        case 'twitter:description':
          twitterDesc ??= content;
        case 'description':
          metaDesc ??= content;
        case 'og:image:secure_url':
          ogImageSecure ??= content;
        case 'og:image':
          ogImage ??= content;
        case 'twitter:image':
        case 'twitter:image:src':
          twitterImage ??= content;
      }
    }

    String? htmlTitle;
    final titleMatch = _titleTagRegex.firstMatch(html);
    if (titleMatch != null) {
      htmlTitle = titleMatch.group(1)?.replaceAll(RegExp(r'\s+'), ' ').trim();
    }

    final resolvedTitle = _cleanMetaText(ogTitle ?? twitterTitle ?? htmlTitle);
    final resolvedDesc = _cleanMetaText(ogDesc ?? twitterDesc ?? metaDesc);
    final rawImage = _cleanMetaText(ogImageSecure ?? ogImage ?? twitterImage);
    final resolvedImage = _resolveImageUrl(rawImage, finalUri);

    if (resolvedTitle == null &&
        resolvedDesc == null &&
        resolvedImage == null) {
      return null;
    }

    return LinkPreviewData(
      url: originalUrl,
      domain: _cleanDomain(finalUri.host),
      title: resolvedTitle,
      description: resolvedDesc,
      imageUrl: resolvedImage,
      fetchedAt: DateTime.now().toUtc(),
      isNegative: false,
      ttlSeconds: _positiveTtlSeconds,
    );
  }

  String _cleanDomain(String host) {
    final lower = host.trim().toLowerCase();
    return lower.startsWith('www.') ? lower.substring(4) : lower;
  }

  String? _resolveImageUrl(String? raw, Uri baseUri) {
    if (raw == null || raw.isEmpty) return null;
    var candidate = raw.trim();
    if (candidate.startsWith('//')) {
      candidate = '${baseUri.scheme}:$candidate';
    }
    final parsed = Uri.tryParse(candidate);
    if (parsed == null) return null;
    final resolved = baseUri.resolveUri(parsed);
    if (resolved.scheme != 'http' && resolved.scheme != 'https') return null;
    return resolved.toString();
  }

  String? _cleanMetaText(String? input) {
    if (input == null) return null;
    final unescaped = _decodeHtmlEntities(input)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return unescaped.isEmpty ? null : unescaped;
  }

  String _decodeHtmlEntities(String input) {
    return input
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&#039;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1)!, radix: 16);
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    }).replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1)!);
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    });
  }
}
