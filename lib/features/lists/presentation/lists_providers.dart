import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/supabase/realtime_session_sync.dart';
import '../../../core/supabase/supabase_providers.dart';
import '../data/lists_repository.dart';
import '../domain/list_item.dart';

class OptimisticListTogglesNotifier extends StateNotifier<Map<String, bool>> {
  OptimisticListTogglesNotifier() : super(const {});

  void setToggle(String itemId, bool isChecked) {
    state = {...state, itemId: isChecked};
  }

  void clear(String itemId) {
    if (!state.containsKey(itemId)) return;
    final next = {...state}..remove(itemId);
    state = next;
  }
}

/// Optimistic checklist toggle overrides keyed by `circleId` -> `itemId -> isChecked`.
final optimisticListTogglesProvider = StateNotifierProvider.family<
    OptimisticListTogglesNotifier, Map<String, bool>, String>(
  (ref, circleId) => OptimisticListTogglesNotifier(),
);

final listsRepositoryProvider = Provider<ListsRepository>((ref) {
  return ListsRepository(ref.watch(supabaseClientProvider));
});

final circleListItemsStreamProvider =
    StreamProvider.family<List<ListItem>, String>((ref, circleId) async* {
  final cache = ref.watch(localCacheServiceProvider);
  final cached = cache.getListItems(circleId);
  if (cached.isNotEmpty) {
    yield cached;
  }

  for (var attempt = 0; attempt < 2; attempt++) {
    try {
      await for (final fresh
          in ref.watch(listsRepositoryProvider).watchListItems(circleId)) {
        await cache.saveListItems(circleId, fresh);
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
