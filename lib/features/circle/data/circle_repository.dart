import 'dart:io';
import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/security/e2ee_service.dart';
import '../domain/circle.dart';

/// Manages family circles, 6-character invite codes, and memberships.
class CircleRepository {
  CircleRepository(this._client, [this._e2ee]);

  final SupabaseClient _client;
  final E2eeService? _e2ee;
  static const _inviteAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  final _random = Random.secure();

  String generateInviteCode() {
    return List.generate(
      6,
      (_) => _inviteAlphabet[_random.nextInt(_inviteAlphabet.length)],
    ).join();
  }

  Future<List<Circle>> fetchMyCircles() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return const [];

    final rows = await _client
        .from('circle_members')
        .select('circles(*)')
        .eq('user_id', userId)
        .order('joined_at', ascending: true);

    return (rows as List)
        .map((row) => row['circles'])
        .whereType<Map<String, dynamic>>()
        .map(Circle.fromMap)
        .toList();
  }

  Future<Circle> createCircle(String name) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw StateError('You must be signed in to create a circle.');
    }

    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('Circle name cannot be empty.');
    }

    // Retry on rare 6-char invite code collision.
    for (var attempt = 0; attempt < 5; attempt++) {
      final code = generateInviteCode();
      try {
        final inserted = await _client
            .from('circles')
            .insert({
              'name': trimmedName,
              'invite_code': code,
              'created_by': userId,
            })
            .select()
            .single();

        final circle = Circle.fromMap(inserted);

        await _client.from('circle_members').insert({
          'circle_id': circle.id,
          'user_id': userId,
          'role': 'admin',
        });

        try {
          await _e2ee?.ensureCircleKeyForSend(circle.id);
        } catch (_) {
          // Key sync retries when HomeShell or members load.
        }

        return circle;
      } on PostgrestException catch (e) {
        if (e.code == '23505' && attempt < 4) {
          continue;
        }
        rethrow;
      }
    }

    throw StateError('Could not generate a unique invite code. Please retry.');
  }

  Future<Circle> joinCircleByCode(String inviteCode) async {
    final normalized = inviteCode.trim().toUpperCase();
    if (normalized.length != 6) {
      throw ArgumentError('Invite code must be 6 characters.');
    }

    final circleId = await _client.rpc(
      'join_circle_by_code',
      params: {'p_invite_code': normalized},
    ) as String;

    final data = await _client
        .from('circles')
        .select()
        .eq('id', circleId)
        .single();

    return Circle.fromMap(data);
  }

  Future<List<CircleMember>> fetchCircleMembers(String circleId) async {
    final rows = await _client
        .from('circle_members')
        .select('circle_id, user_id, role, joined_at, profiles(*)')
        .eq('circle_id', circleId)
        .order('joined_at', ascending: true);

    return (rows as List)
        .cast<Map<String, dynamic>>()
        .map(CircleMember.fromMap)
        .toList();
  }

  Future<void> removeMember({
    required String circleId,
    required String userId,
  }) async {
    await _client
        .from('circle_members')
        .delete()
        .eq('circle_id', circleId)
        .eq('user_id', userId);
  }

  Future<void> leaveCircle(String circleId) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw StateError('You must be signed in to leave a circle.');
    }
    await removeMember(circleId: circleId, userId: userId);
  }

  Future<List<RegisteredPhoneUser>> findRegisteredPhones(
    List<String> normalizedPhones,
  ) async {
    if (normalizedPhones.isEmpty) return const [];
    final rows = await _client.rpc(
      'find_registered_phones',
      params: {'p_phones': normalizedPhones},
    );

    return (rows as List)
        .cast<Map<String, dynamic>>()
        .map(RegisteredPhoneUser.fromMap)
        .toList();
  }

  Future<void> addMemberByPhone({
    required String circleId,
    required String normalizedPhone,
  }) async {
    await _client.rpc(
      'add_circle_member_by_phone',
      params: {
        'p_circle_id': circleId,
        'p_phone': normalizedPhone,
      },
    );
  }

  /// Uploads or replaces a circle's group avatar in `avatars/circles/<id>/avatar.jpg`.
  Future<String> uploadCircleAvatar({
    required String circleId,
    required File imageFile,
  }) async {
    final path = 'circles/$circleId/avatar.jpg';
    await _client.storage.from('avatars').upload(
          path,
          imageFile,
          fileOptions: const FileOptions(
            contentType: 'image/jpeg',
            upsert: true,
          ),
        );
    final publicUrl = _client.storage.from('avatars').getPublicUrl(path);
    return '$publicUrl?v=${DateTime.now().millisecondsSinceEpoch}';
  }

  /// Updates circle metadata (`name`, `description`, `avatar_url`) as an admin.
  Future<Circle> updateCircleInfo({
    required String circleId,
    String? name,
    String? description,
    String? avatarUrl,
  }) async {
    final updates = <String, dynamic>{};
    if (name != null) {
      final trimmedName = name.trim();
      if (trimmedName.isEmpty) {
        throw ArgumentError('Group name cannot be empty.');
      }
      updates['name'] = trimmedName;
    }
    if (description != null) {
      final trimmedDesc = description.trim();
      updates['description'] = trimmedDesc.isEmpty ? null : trimmedDesc;
    }
    if (avatarUrl != null) {
      final trimmedUrl = avatarUrl.trim();
      updates['avatar_url'] = trimmedUrl.isEmpty ? null : trimmedUrl;
    }

    if (updates.isEmpty) {
      final existing = await _client
          .from('circles')
          .select()
          .eq('id', circleId)
          .single();
      return Circle.fromMap(existing);
    }

    final updated = await _client
        .from('circles')
        .update(updates)
        .eq('id', circleId)
        .select()
        .single();
    return Circle.fromMap(updated);
  }

  /// Promotes or demotes a circle member's role (`'admin'` or `'member'`).
  Future<void> updateMemberRole({
    required String circleId,
    required String userId,
    required String role,
  }) async {
    if (role != 'admin' && role != 'member') {
      throw ArgumentError('Invalid member role: $role');
    }
    await _client
        .from('circle_members')
        .update({'role': role})
        .eq('circle_id', circleId)
        .eq('user_id', userId);
  }
}

/// Registered Family Hub user matched from a phone contact.
class RegisteredPhoneUser {
  const RegisteredPhoneUser({
    required this.id,
    required this.displayName,
    required this.phone,
    this.avatarUrl,
  });

  final String id;
  final String displayName;
  final String phone;
  final String? avatarUrl;

  factory RegisteredPhoneUser.fromMap(Map<String, dynamic> map) {
    return RegisteredPhoneUser(
      id: map['id'] as String,
      displayName: (map['display_name'] as String?) ?? '',
      phone: (map['phone'] as String?) ?? '',
      avatarUrl: map['avatar_url'] as String?,
    );
  }

  factory RegisteredPhoneUser.fromJson(Map<String, dynamic> json) =>
      RegisteredPhoneUser.fromMap(json);

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'display_name': displayName,
      'phone': phone,
      'avatar_url': avatarUrl,
    };
  }
}
