import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/supabase_providers.dart';
import '../data/board_repository.dart';
import '../domain/pinned_note.dart';

final boardRepositoryProvider = Provider<BoardRepository>((ref) {
  return BoardRepository(ref.watch(supabaseClientProvider));
});

final pinnedNotesProvider =
    FutureProvider.family<List<PinnedNote>, String>((ref, circleId) async {
  return ref.watch(boardRepositoryProvider).fetchNotes(circleId);
});
