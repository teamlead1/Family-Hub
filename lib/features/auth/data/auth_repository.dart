import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/auth_identifier.dart';
import '../domain/profile.dart';

/// Handles Supabase authentication (Phone or Email) and profile updates.
class AuthRepository {
  AuthRepository(this._client);

  final SupabaseClient _client;

  Stream<AuthState> get authStateChanges => _client.auth.onAuthStateChange;

  User? get currentUser => _client.auth.currentUser;

  Future<void> signIn({
    required AuthLoginMethod method,
    required String identifier,
    required String password,
  }) async {
    final normalized = AuthIdentifier.normalize(
      method: method,
      input: identifier,
    );

    try {
      await _client.auth.signInWithPassword(
        email: normalized.supabaseEmail,
        password: password,
      );
    } on AuthException catch (e) {
      throw AuthException(_mapAuthError(e, method));
    }
  }

  Future<void> signUp({
    required AuthLoginMethod method,
    required String identifier,
    required String password,
    required String displayName,
  }) async {
    final trimmedName = displayName.trim();
    final normalized = AuthIdentifier.normalize(
      method: method,
      input: identifier,
    );

    final metadata = <String, dynamic>{
      'display_name': trimmedName,
      if (normalized.phoneE164 != null) 'phone': normalized.phoneE164,
    };

    try {
      final response = await _client.auth.signUp(
        email: normalized.supabaseEmail,
        password: password,
        data: metadata,
      );

      final user = response.user;
      if (user != null && response.session != null) {
        await _client.from('profiles').upsert({
          'id': user.id,
          'display_name': trimmedName,
        });
      }
    } on AuthException catch (e) {
      throw AuthException(_mapAuthError(e, method));
    }
  }

  String _mapAuthError(AuthException e, AuthLoginMethod method) {
    final lower = e.message.toLowerCase();
    final isPhone = method == AuthLoginMethod.phone;

    if (lower.contains('invalid login credentials') ||
        lower.contains('invalid_credentials')) {
      return isPhone
          ? 'Invalid phone number or password.'
          : 'Invalid email or password.';
    }

    if (lower.contains('already registered') ||
        lower.contains('user_already_exists')) {
      return isPhone
          ? 'This phone number is already registered.'
          : 'This email is already registered.';
    }

    if (lower.contains('@familyhub.local')) {
      return isPhone
          ? 'Could not sign in with that phone number. Please check and retry.'
          : e.message.replaceAll(RegExp(r'\S+@familyhub\.local'), 'account');
    }

    return e.message;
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
