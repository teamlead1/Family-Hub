import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_native_splash/flutter_native_splash.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';
import 'core/cache/local_cache_service.dart';
import 'core/config/env.dart';
import 'core/notifications/notification_service.dart';
import 'features/chats/data/link_preview_service.dart';
import 'features/chats/data/offline_outbox_service.dart';

Future<void> main() async {
  final widgetsBinding = WidgetsFlutterBinding.ensureInitialized();
  FlutterNativeSplash.preserve(widgetsBinding: widgetsBinding);

  try {
    await dotenv.load(fileName: '.env');
    await Hive.initFlutter();
    await Hive.openBox<dynamic>(LocalCacheService.boxName);
    await Hive.openBox<dynamic>(OfflineOutboxService.boxName);
    await Hive.openBox<dynamic>(LinkPreviewService.boxName);
    await NotificationService.initializeFirebase();

    await Supabase.initialize(
      url: Env.supabaseUrl,
      publishableKey: Env.supabasePublishableKey,
    );
  } finally {
    FlutterNativeSplash.remove();
  }

  runApp(
    const ProviderScope(
      child: FamilyHubApp(),
    ),
  );
}
