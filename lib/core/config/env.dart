import 'package:flutter_dotenv/flutter_dotenv.dart';

/// Environment configuration loaded from `.env`.
class Env {
  const Env._();

  static const String _defaultDownloadUrl =
      'https://teamlead1.github.io/Family-Hub/';

  static String get appDownloadUrl {
    final value = dotenv.env['APP_DOWNLOAD_URL']?.trim() ?? '';
    return value.isNotEmpty ? value : _defaultDownloadUrl;
  }

  static String get supabaseUrl {
    final value = dotenv.env['SUPABASE_URL']?.trim() ?? '';
    if (value.isEmpty) {
      throw StateError('Missing SUPABASE_URL in .env');
    }
    return value;
  }

  static String get supabasePublishableKey {
    final value = (dotenv.env['SUPABASE_PUBLISHABLE_KEY'] ??
            dotenv.env['SUPABASE_ANON_KEY'] ??
            '')
        .trim();
    if (value.isEmpty) {
      throw StateError(
        'Missing SUPABASE_PUBLISHABLE_KEY (or SUPABASE_ANON_KEY) in .env',
      );
    }
    return value;
  }

  static String get turnUrl => (dotenv.env['TURN_URL'] ?? '').trim();

  /// Parses one or more comma/semicolon-separated TURN URLs from [raw] (or
  /// `Env.turnUrl` when omitted) so UDP, TCP, and TLS-443 relays can all be
  /// configured together.
  static List<String> parseTurnUrls([String? raw]) {
    final source = raw ?? turnUrl;
    if (source.trim().isEmpty) return const [];
    return source
        .split(RegExp(r'[,;\s]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }

  static List<String> get turnUrls => parseTurnUrls();

  static String get turnUsername => (dotenv.env['TURN_USERNAME'] ?? '').trim();

  static String get turnCredential =>
      (dotenv.env['TURN_CREDENTIAL'] ?? '').trim();
}
