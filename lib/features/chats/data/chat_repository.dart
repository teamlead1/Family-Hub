import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/chat_message.dart';

/// Handles real-time messaging and read receipts for a Circle.
class ChatRepository {
  ChatRepository(this._client);

  final SupabaseClient _client;

  Stream<List<ChatMessage>> watchCircleMessages(String circleId) {
    return _client
        .from('messages')
        .stream(primaryKey: ['id'])
        .eq('circle_id', circleId)
        .order('created_at', ascending: true)
        .map((rows) => rows.map(ChatMessage.fromMap).toList());
  }

  Future<void> sendMessage({
    required String circleId,
    required String content,
    String? receiverId,
  }) async {
    final senderId = _client.auth.currentUser?.id;
    if (senderId == null) {
      throw StateError('You must be signed in to send messages.');
    }

    final trimmed = content.trim();
    if (trimmed.isEmpty) return;

    await _client.from('messages').insert({
      'circle_id': circleId,
      'sender_id': senderId,
      'receiver_id': receiverId,
      'content': trimmed,
      'is_read': false,
    });
  }

  Future<void> markMessagesAsRead(List<String> messageIds) async {
    if (messageIds.isEmpty) return;
    await _client
        .from('messages')
        .update({'is_read': true})
        .inFilter('id', messageIds);
  }
}
