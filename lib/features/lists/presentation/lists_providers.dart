import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/supabase/supabase_providers.dart';
import '../data/lists_repository.dart';
import '../domain/list_item.dart';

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

  try {
    await for (final fresh
        in ref.watch(listsRepositoryProvider).watchListItems(circleId)) {
      await cache.saveListItems(circleId, fresh);
      yield fresh;
    }
  } catch (e) {
    if (cached.isEmpty && !isOfflineError(e)) rethrow;
    if (cached.isEmpty) rethrow;
  }
});
