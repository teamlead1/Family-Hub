import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/supabase/realtime_session_sync.dart';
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

  for (var attempt = 0; attempt < 2; attempt++) {
    try {
      final fresh =
          await ref.watch(boardRepositoryProvider).fetchNotes(circleId);
      await cache.savePinnedNotes(circleId, fresh);
      yield fresh;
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
