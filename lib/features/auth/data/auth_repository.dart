import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/profile.dart';

/// Handles Supabase authentication and profile lookups.
class AuthRepository {
  AuthRepository(this._client);

  final SupabaseClient _client;

  Stream<AuthState> get authStateChanges => _client.auth.onAuthStateChange;

  User? get currentUser => _client.auth.currentUser;

  Future<void> signInWithEmail({
    required String email,
    required String password,
  }) async {
    await _client.auth.signInWithPassword(
      email: email.trim(),
      password: password,
    );
  }

  Future<void> signUpWithEmail({
    required String email,
    required String password,
    required String displayName,
  }) async {
    final trimmedName = displayName.trim();
    final response = await _client.auth.signUp(
      email: email.trim(),
      password: password,
      data: {'display_name': trimmedName},
    );

    // Ensure profile exists with display_name when session is immediately active.
    final user = response.user;
    if (user != null && response.session != null) {
      await _client.from('profiles').upsert({
        'id': user.id,
        'display_name': trimmedName,
      });
    }
  }

  Future<void> signOut({Future<void> Function()? beforeSignOut}) async {
    if (beforeSignOut != null) {
      await beforeSignOut();
    }
    await _client.auth.signOut();
  }

  Future<Profile?> fetchProfile(String userId) async {
    final data = await _client
        .from('profiles')
        .select()
        .eq('id', userId)
        .maybeSingle();
    if (data == null) return null;
    return Profile.fromMap(data);
  }
}
