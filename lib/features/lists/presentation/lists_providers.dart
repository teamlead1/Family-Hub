import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/supabase_providers.dart';
import '../data/lists_repository.dart';
import '../domain/list_item.dart';

final listsRepositoryProvider = Provider<ListsRepository>((ref) {
  return ListsRepository(ref.watch(supabaseClientProvider));
});

final circleListItemsStreamProvider =
    StreamProvider.family<List<ListItem>, String>((ref, circleId) {
  return ref.watch(listsRepositoryProvider).watchListItems(circleId);
});
