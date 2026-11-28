import 'package:flutter_dotenv/flutter_dotenv.dart';

/// Environment configuration loaded from `.env`.
class Env {
  const Env._();

  static const String _defaultDownloadUrl =
      'https://github.com/teamlead1/Family-Hub/releases/latest/download/app-arm64-v8a-release.apk';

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
}
