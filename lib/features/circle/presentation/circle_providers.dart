import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/supabase_providers.dart';
import '../../auth/presentation/auth_providers.dart';
import '../data/circle_repository.dart';
import '../domain/circle.dart';

final circleRepositoryProvider = Provider<CircleRepository>((ref) {
  return CircleRepository(ref.watch(supabaseClientProvider));
});

final myCirclesProvider = FutureProvider<List<Circle>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return const [];
  return ref.watch(circleRepositoryProvider).fetchMyCircles();
});

final selectedCircleIdProvider = StateProvider<String?>((ref) => null);

final activeCircleProvider = Provider<Circle?>((ref) {
  final circles = ref.watch(myCirclesProvider).valueOrNull ?? const [];
  if (circles.isEmpty) return null;

  final selectedId = ref.watch(selectedCircleIdProvider);
  if (selectedId != null) {
    for (final c in circles) {
      if (c.id == selectedId) return c;
    }
  }
  return circles.first;
});

final circleMembersProvider =
    FutureProvider.family<List<CircleMember>, String>((ref, circleId) async {
  return ref.watch(circleRepositoryProvider).fetchCircleMembers(circleId);
});
