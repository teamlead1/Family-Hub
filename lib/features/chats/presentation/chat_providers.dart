import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/security/e2ee_service.dart';
import '../../../core/supabase/realtime_session_sync.dart';
import '../../../core/supabase/supabase_providers.dart';
import '../../circle/presentation/circle_providers.dart';
import '../data/chat_repository.dart';
import '../data/local_media_service.dart';
import '../data/offline_outbox_service.dart';
import '../domain/chat_message.dart';
import '../domain/message_reaction.dart';

/// Represents an in-flight or failed optimistic text message.
class PendingChatMessage {
  const PendingChatMessage({
    required this.message,
    this.isFailed = false,
  });

  final ChatMessage message;
  final bool isFailed;

  PendingChatMessage copyWith({bool? isFailed}) {
    return PendingChatMessage(
      message: message,
      isFailed: isFailed ?? this.isFailed,
    );
  }
}

class OptimisticMessagesNotifier
    extends StateNotifier<List<PendingChatMessage>> {
  OptimisticMessagesNotifier() : super(const []);

  void addPending(ChatMessage message) {
    state = [...state, PendingChatMessage(message: message)];
  }

  void markFailed(String tempId) {
    state = [
      for (final p in state)
        if (p.message.id == tempId) p.copyWith(isFailed: true) else p,
    ];
  }

  void markRetrying(String tempId) {
    state = [
      for (final p in state)
        if (p.message.id == tempId) p.copyWith(isFailed: false) else p,
    ];
  }

  void remove(String tempId) {
    state = state.where((p) => p.message.id != tempId).toList();
  }
}

/// Optimistic outgoing text messages keyed by `circleId`.
final optimisticMessagesProvider = StateNotifierProvider.family<
    OptimisticMessagesNotifier, List<PendingChatMessage>, String>(
  (ref, circleId) => OptimisticMessagesNotifier(),
);

class OptimisticReactionsNotifier
    extends StateNotifier<Map<String, String?>> {
  OptimisticReactionsNotifier() : super(const {});

  /// Sets an optimistic emoji for [messageId] (`''` = removed).
  void setOptimistic(String messageId, String emoji) {
    state = {...state, messageId: emoji};
  }

  void clear(String messageId) {
    if (!state.containsKey(messageId)) return;
    final next = {...state}..remove(messageId);
    state = next;
  }
}

/// Optimistic emoji reaction overrides keyed by `circleId` -> `messageId -> emoji`.
final optimisticReactionsProvider = StateNotifierProvider.family<
    OptimisticReactionsNotifier, Map<String, String?>, String>(
  (ref, circleId) => OptimisticReactionsNotifier(),
);

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  return ChatRepository(
    ref.watch(supabaseClientProvider),
    ref.watch(e2eeServiceProvider),
    ref.watch(offlineOutboxServiceProvider),
  );
});

final circleKeysStreamProvider =
    StreamProvider.family<void, String>((ref, circleId) {
  ref.watch(e2eeStateProvider);
  return ref.watch(e2eeServiceProvider).watchMyCircleKeys(circleId);
});

final decryptedCircleMessagesProvider =
    FutureProvider.family<List<ChatMessage>, String>((ref, circleId) async {
  final rawMessages =
      await ref.watch(circleMessagesStreamProvider(circleId).future);
  ref.watch(e2eeStateProvider);
  ref.watch(circleKeysStreamProvider(circleId));
  final members =
      ref.watch(circleMembersProvider(circleId)).valueOrNull ?? const [];
  final memberPublicKeys = {
    for (final m in members) m.userId: m.profile.publicKey,
  };
  return ref.watch(e2eeServiceProvider).decryptMessages(
        rawMessages,
        memberPublicKeys: memberPublicKeys,
      );
});

final localMediaServiceProvider = Provider<LocalMediaService>((ref) {
  return LocalMediaService();
});

final circleMessagesStreamProvider =
    StreamProvider.family<List<ChatMessage>, String>((ref, circleId) async* {
  final cache = ref.watch(localCacheServiceProvider);
  final cached = cache.getMessages(circleId);
  if (cached.isNotEmpty) {
    yield cached;
  }

  for (var attempt = 0; attempt < 2; attempt++) {
    try {
      await for (final fresh
          in ref.watch(chatRepositoryProvider).watchCircleMessages(circleId)) {
        await cache.saveMessages(circleId, fresh);
        yield fresh;
      }
      return;
    } catch (e) {
      if (attempt == 0 && isJwtOrRealtimeAuthError(e)) {
        await RealtimeSessionSync.refreshSessionAndSyncRealtime(force: true);
        continue;
      }
      if (cached.isEmpty && !isOfflineError(e)) rethrow;
      if (cached.isEmpty) rethrow;
      return;
    }
  }
});

Map<String, List<MessageReaction>> _groupReactions(
  List<MessageReaction> list,
) {
  final grouped = <String, List<MessageReaction>>{};
  for (final reaction in list) {
    grouped.putIfAbsent(reaction.messageId, () => []).add(reaction);
  }
  return grouped;
}

final circleReactionsProvider =
    StreamProvider.family<Map<String, List<MessageReaction>>, String>(
        (ref, circleId) async* {
  final cache = ref.watch(localCacheServiceProvider);
  final cached = cache.getReactions(circleId);
  if (cached.isNotEmpty) {
    yield _groupReactions(cached);
  }

  for (var attempt = 0; attempt < 2; attempt++) {
    try {
      await for (final fresh
          in ref.watch(chatRepositoryProvider).watchCircleReactions(circleId)) {
        await cache.saveReactions(circleId, fresh);
        yield _groupReactions(fresh);
      }
      return;
    } catch (e) {
      if (attempt == 0 && isJwtOrRealtimeAuthError(e)) {
        await RealtimeSessionSync.refreshSessionAndSyncRealtime(force: true);
        continue;
      }
      if (cached.isEmpty && !isOfflineError(e)) rethrow;
      if (cached.isEmpty) rethrow;
      return;
    }
  }
});

final signedImageUrlProvider =
    FutureProvider.family<String, String>((ref, storagePath) {
  return ref.watch(chatRepositoryProvider).getSignedImageUrl(storagePath);
});
