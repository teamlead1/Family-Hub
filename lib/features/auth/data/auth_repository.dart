import 'dart:io';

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

  Future<Profile> updateProfile({
    required String displayName,
    File? avatarFile,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw StateError('You must be signed in to update your profile.');
    }

    final trimmedName = displayName.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('Display name cannot be empty.');
    }

    String? avatarUrl;
    if (avatarFile != null) {
      final path = '$userId/avatar.jpg';
      await _client.storage.from('avatars').upload(
            path,
            avatarFile,
            fileOptions: const FileOptions(
              contentType: 'image/jpeg',
              upsert: true,
            ),
          );
      final publicUrl = _client.storage.from('avatars').getPublicUrl(path);
      avatarUrl = '$publicUrl?v=${DateTime.now().millisecondsSinceEpoch}';
    }

    final updates = <String, dynamic>{
      'display_name': trimmedName,
      'avatar_url': ?avatarUrl,
    };

    final updated = await _client
        .from('profiles')
        .update(updates)
        .eq('id', userId)
        .select()
        .single();

    return Profile.fromMap(updated);
  }
}
