import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/supabase/supabase_providers.dart';
import '../data/chat_repository.dart';
import '../domain/chat_message.dart';

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  return ChatRepository(ref.watch(supabaseClientProvider));
});

final circleMessagesStreamProvider =
    StreamProvider.family<List<ChatMessage>, String>((ref, circleId) async* {
  final cache = ref.watch(localCacheServiceProvider);
  final cached = cache.getMessages(circleId);
  if (cached.isNotEmpty) {
    yield cached;
  }

  try {
    await for (final fresh
        in ref.watch(chatRepositoryProvider).watchCircleMessages(circleId)) {
      await cache.saveMessages(circleId, fresh);
      yield fresh;
    }
  } catch (e) {
    if (cached.isEmpty && !isOfflineError(e)) rethrow;
    if (cached.isEmpty) rethrow;
  }
});

final signedImageUrlProvider =
    FutureProvider.family<String, String>((ref, storagePath) {
  return ref.watch(chatRepositoryProvider).getSignedImageUrl(storagePath);
});
