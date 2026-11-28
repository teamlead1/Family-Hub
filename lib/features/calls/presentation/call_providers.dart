import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/supabase_providers.dart';
import '../data/call_repository.dart';
import '../domain/call_session.dart';

final callRepositoryProvider = Provider<CallRepository>((ref) {
  return CallRepository(ref.watch(supabaseClientProvider));
});

/// Guards against presenting duplicate incoming/active call screens.
final isCallScreenOpenProvider = StateProvider<bool>((ref) => false);

/// Streams the latest active incoming ringing call (`<= 60s` old) for `userId`.
final incomingCallsProvider =
    StreamProvider.family<CallSession?, String>((ref, userId) {
  return ref.watch(callRepositoryProvider).watchIncomingCalls(userId);
});
