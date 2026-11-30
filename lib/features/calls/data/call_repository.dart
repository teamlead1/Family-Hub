import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/call_session.dart';

/// Manages WebRTC call signaling via Supabase PostgreSQL & Realtime.
class CallRepository {
  CallRepository(this._client);

  final SupabaseClient _client;

  Future<CallSession> createCall({
    required String circleId,
    required String calleeId,
    required String callType,
    required Map<String, dynamic> offer,
  }) async {
    final callerId = _client.auth.currentUser?.id;
    if (callerId == null) {
      throw StateError('You must be signed in to start a call.');
    }

    final row = await _client
        .from('call_sessions')
        .insert({
          'circle_id': circleId,
          'caller_id': callerId,
          'callee_id': calleeId,
          'call_type': callType,
          'status': 'ringing',
          'offer': offer,
        })
        .select()
        .single();

    return CallSession.fromMap(row);
  }

  /// Atomically transitions a `ringing` call to `connected` with [answer].
  /// Returns `false` if the caller already cancelled/ended the session.
  Future<bool> answerCall({
    required String callId,
    required Map<String, dynamic> answer,
  }) async {
    final row = await _client
        .from('call_sessions')
        .update({
          'status': 'connected',
          'answer': answer,
        })
        .eq('id', callId)
        .eq('status', 'ringing')
        .select('id')
        .maybeSingle();
    return row != null;
  }

  Future<void> updateCallStatus({
    required String callId,
    required String status,
  }) async {
    final isTerminal =
        status == 'ended' || status == 'declined' || status == 'missed';
    await _client.from('call_sessions').update({
      'status': status,
      if (isTerminal) 'ended_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', callId);
  }

  Future<void> addIceCandidate({
    required String callId,
    required Map<String, dynamic> candidate,
  }) async {
    final senderId = _client.auth.currentUser?.id;
    if (senderId == null) return;

    await _client.from('call_ice_candidates').insert({
      'call_id': callId,
      'sender_id': senderId,
      'candidate': candidate,
    });
  }

  Future<CallSession?> getCallById(String callId) async {
    final row = await _client
        .from('call_sessions')
        .select()
        .eq('id', callId)
        .maybeSingle();
    if (row == null) return null;
    return CallSession.fromMap(row);
  }

  RealtimeChannel subscribeToCallUpdates(
    String callId,
    void Function(Map<String, dynamic> newRecord) onUpdate,
  ) {
    final channel = _client.channel('call_session_updates_$callId');
    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'call_sessions',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'id',
            value: callId,
          ),
          callback: (payload) {
            onUpdate(Map<String, dynamic>.from(payload.newRecord));
          },
        )
        .subscribe();
    return channel;
  }

  Future<void> removeChannel(RealtimeChannel channel) async {
    await _client.removeChannel(channel);
  }

  Stream<CallSession?> watchCall(String callId) {
    return _client
        .from('call_sessions')
        .stream(primaryKey: ['id'])
        .eq('id', callId)
        .map((rows) => rows.isEmpty ? null : CallSession.fromMap(rows.first));
  }

  Stream<List<CallIceCandidate>> watchIceCandidates(String callId) {
    return _client
        .from('call_ice_candidates')
        .stream(primaryKey: ['id'])
        .eq('call_id', callId)
        .order('created_at', ascending: true)
        .map((rows) => rows.map(CallIceCandidate.fromMap).toList());
  }

  Stream<CallSession?> watchIncomingCalls(String userId) {
    return _client
        .from('call_sessions')
        .stream(primaryKey: ['id'])
        .eq('callee_id', userId)
        .order('created_at', ascending: false)
        .map((rows) {
          final now = DateTime.now();
          for (final row in rows) {
            final session = CallSession.fromMap(row);
            final age = now.difference(session.createdAt);
            if (session.isRinging && age <= const Duration(seconds: 60)) {
              return session;
            }
          }
          return null;
        });
  }
}
