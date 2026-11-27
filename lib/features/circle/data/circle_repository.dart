import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/circle.dart';

/// Manages family circles, 6-character invite codes, and memberships.
class CircleRepository {
  CircleRepository(this._client);

  final SupabaseClient _client;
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
}
