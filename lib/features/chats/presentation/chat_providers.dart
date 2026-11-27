import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/supabase_providers.dart';
import '../data/chat_repository.dart';
import '../domain/chat_message.dart';

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  return ChatRepository(ref.watch(supabaseClientProvider));
});

final circleMessagesStreamProvider =
    StreamProvider.family<List<ChatMessage>, String>((ref, circleId) {
  return ref.watch(chatRepositoryProvider).watchCircleMessages(circleId);
});

final signedImageUrlProvider =
    FutureProvider.family<String, String>((ref, storagePath) {
  return ref.watch(chatRepositoryProvider).getSignedImageUrl(storagePath);
});
