import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/security/e2ee_service.dart';
import '../../../core/supabase/supabase_providers.dart';
import '../../auth/presentation/auth_providers.dart';
import '../data/circle_repository.dart';
import '../domain/circle.dart';

final circleRepositoryProvider = Provider<CircleRepository>((ref) {
  return CircleRepository(
    ref.watch(supabaseClientProvider),
    ref.watch(e2eeServiceProvider),
  );
});

/// Fetches all circles the signed-in user belongs to.
final userCirclesProvider = FutureProvider<List<Circle>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return const [];
  return ref.watch(circleRepositoryProvider).fetchMyCircles();
});

class ActiveCircleIdNotifier extends StateNotifier<String?> {
  ActiveCircleIdNotifier(this._cache) : super(_cache.getActiveCircleId());

  final LocalCacheService _cache;

  Future<void> setCircleId(String? circleId) async {
    state = circleId;
    await _cache.setActiveCircleId(circleId);
  }
}

/// Persisted active circle ID across app launches (cleared on sign-out).
final activeCircleIdProvider =
    StateNotifierProvider<ActiveCircleIdNotifier, String?>((ref) {
  return ActiveCircleIdNotifier(ref.watch(localCacheServiceProvider));
});

final activeCircleProvider = Provider<Circle?>((ref) {
  final circles = ref.watch(userCirclesProvider).valueOrNull ?? const [];
  if (circles.isEmpty) return null;

  final selectedId = ref.watch(activeCircleIdProvider);
  if (selectedId != null) {
    for (final c in circles) {
      if (c.id == selectedId) return c;
    }
  }
  return circles.first;
});

final circleMembersProvider =
    StreamProvider.family<List<CircleMember>, String>((ref, circleId) async* {
  final cache = ref.watch(localCacheServiceProvider);
  final cached = cache.getCircleMembers(circleId);
  if (cached.isNotEmpty) {
    yield cached;
  }

  try {
    final fresh =
        await ref.watch(circleRepositoryProvider).fetchCircleMembers(circleId);
    await cache.saveCircleMembers(circleId, fresh);
    yield fresh;
    unawaited(
      ref.read(e2eeServiceProvider).syncMissingMemberCircleKeys(circleId),
    );
  } catch (e) {
    if (cached.isEmpty && !isOfflineError(e)) rethrow;
    if (cached.isEmpty) rethrow;
  }
});
