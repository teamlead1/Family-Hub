import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/auth_identifier.dart';
import '../domain/profile.dart';

/// Handles Supabase authentication (Unified Sign Up & Phone/Email Sign In).
class AuthRepository {
  AuthRepository(this._client);

  final SupabaseClient _client;

  Stream<AuthState> get authStateChanges => _client.auth.onAuthStateChange;

  User? get currentUser => _client.auth.currentUser;

  Future<void> signIn({
    required String identifier,
    required String password,
  }) async {
    final detected = AuthIdentifier.detectLoginInput(identifier);
    String emailToUse = detected.value;

    if (detected.isPhone) {
      final resolved = await _client.rpc(
        'get_email_by_phone',
        params: {'p_phone': detected.value},
      ) as String?;

      if (resolved == null || resolved.trim().isEmpty) {
        throw const AuthException('Invalid phone number/email or password.');
      }
      emailToUse = resolved.trim().toLowerCase();
    }

    try {
      await _client.auth.signInWithPassword(
        email: emailToUse,
        password: password,
      );
    } on AuthException catch (e) {
      final lower = e.message.toLowerCase();
      if (lower.contains('invalid login credentials') ||
          lower.contains('invalid_credentials')) {
        throw const AuthException('Invalid phone number/email or password.');
      }
      rethrow;
    }
  }

  Future<void> signUp({
    required String displayName,
    required String phone,
    required String email,
    required String password,
  }) async {
    final trimmedName = displayName.trim();
    final normalizedPhone = AuthIdentifier.normalizePhone(phone);
    final normalizedEmail = AuthIdentifier.normalizeEmail(email);

    try {
      final response = await _client.auth.signUp(
        email: normalizedEmail,
        password: password,
        data: {
          'display_name': trimmedName,
          'phone': normalizedPhone,
        },
      );

      final user = response.user;
      if (user != null && response.session != null) {
        await _client.from('profiles').upsert({
          'id': user.id,
          'display_name': trimmedName,
          'phone': normalizedPhone,
          'email': normalizedEmail,
        });
      }
    } on AuthException catch (e) {
      final lower = e.message.toLowerCase();
      if (lower.contains('already registered') ||
          lower.contains('user_already_exists')) {
        throw const AuthException('This email is already registered.');
      }
      if (lower.contains('idx_profiles_phone_unique') ||
          lower.contains('duplicate key')) {
        throw const AuthException('This phone number is already registered.');
      }
      rethrow;
    } on PostgrestException catch (e) {
      if (e.code == '23505') {
        throw const AuthException('This phone number is already registered.');
      }
      rethrow;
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
    String? avatarPresetUrl,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw StateError('You must be signed in to update your profile.');
    }

    final trimmedName = displayName.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('Display name cannot be empty.');
    }

    String? avatarUrl = avatarPresetUrl;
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
