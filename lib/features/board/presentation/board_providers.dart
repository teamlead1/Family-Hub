import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/supabase/supabase_providers.dart';
import '../data/board_repository.dart';
import '../domain/pinned_note.dart';

final boardRepositoryProvider = Provider<BoardRepository>((ref) {
  return BoardRepository(ref.watch(supabaseClientProvider));
});

final pinnedNotesProvider =
    StreamProvider.family<List<PinnedNote>, String>((ref, circleId) async* {
  final cache = ref.watch(localCacheServiceProvider);
  final cached = cache.getPinnedNotes(circleId);
  if (cached.isNotEmpty) {
    yield cached;
  }

  try {
    final fresh = await ref.watch(boardRepositoryProvider).fetchNotes(circleId);
    await cache.savePinnedNotes(circleId, fresh);
    yield fresh;
  } catch (e) {
    if (cached.isEmpty && !isOfflineError(e)) rethrow;
    if (cached.isEmpty) rethrow;
  }
});
