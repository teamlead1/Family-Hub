import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/supabase_providers.dart';
import '../data/gemini_assistant_repository.dart';

/// Provides the Gemini API Edge Function client.
final geminiAssistantRepositoryProvider =
    Provider<GeminiAssistantRepository>((ref) {
  return GeminiAssistantRepository(ref.watch(supabaseClientProvider));
});
