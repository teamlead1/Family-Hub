import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/chat_message.dart';

class _CachedSignedUrl {
  const _CachedSignedUrl({required this.url, required this.expiresAt});

  final String url;
  final DateTime expiresAt;

  bool get isValid => DateTime.now().isBefore(expiresAt);
}

/// Handles real-time messaging, image uploads, signed URLs, and read receipts.
class ChatRepository {
  ChatRepository(this._client);

  static const String _bucketName = 'chat-media';
  static const int _signedUrlTtlSeconds = 3600;

  final SupabaseClient _client;
  final Map<String, _CachedSignedUrl> _signedUrlCache = {};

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
    String? imageUrl,
  }) async {
    final senderId = _client.auth.currentUser?.id;
    if (senderId == null) {
      throw StateError('You must be signed in to send messages.');
    }

    final trimmed = content.trim();
    if (trimmed.isEmpty && (imageUrl == null || imageUrl.isEmpty)) return;

    await _client.from('messages').insert({
      'circle_id': circleId,
      'sender_id': senderId,
      'receiver_id': receiverId,
      'content': trimmed,
      'image_url': imageUrl,
      'is_read': false,
    });
  }

  Future<void> uploadAndSendImage({
    required String circleId,
    required File file,
    String? receiverId,
    String caption = '',
  }) async {
    final senderId = _client.auth.currentUser?.id;
    if (senderId == null) {
      throw StateError('You must be signed in to send images.');
    }

    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final storagePath = '$circleId/$senderId/$timestamp.jpg';

    await _client.storage.from(_bucketName).upload(
          storagePath,
          file,
          fileOptions: const FileOptions(
            contentType: 'image/jpeg',
            upsert: false,
          ),
        );

    await sendMessage(
      circleId: circleId,
      content: caption,
      receiverId: receiverId,
      imageUrl: storagePath,
    );
  }

  Future<String> getSignedImageUrl(String storagePath) async {
    if (storagePath.startsWith('http://') ||
        storagePath.startsWith('https://')) {
      return storagePath;
    }

    final cached = _signedUrlCache[storagePath];
    if (cached != null && cached.isValid) {
      return cached.url;
    }

    final signedUrl = await _client.storage
        .from(_bucketName)
        .createSignedUrl(storagePath, _signedUrlTtlSeconds);

    _signedUrlCache[storagePath] = _CachedSignedUrl(
      url: signedUrl,
      expiresAt: DateTime.now().add(const Duration(minutes: 50)),
    );
    return signedUrl;
  }

  Future<void> markMessagesAsRead(List<String> messageIds) async {
    if (messageIds.isEmpty) return;
    await _client
        .from('messages')
        .update({'is_read': true})
        .inFilter('id', messageIds);
  }

  /// Deletes a message within the 5-minute RLS window and removes any
  /// associated image from the `chat-media` bucket.
  Future<void> deleteMessage(ChatMessage message) async {
    await _client.from('messages').delete().eq('id', message.id);

    final path = message.imageUrl?.trim() ?? '';
    if (path.isNotEmpty &&
        !path.startsWith('http://') &&
        !path.startsWith('https://')) {
      try {
        await _client.storage.from(_bucketName).remove([path]);
      } catch (_) {
        // Storage cleanup is best-effort after the message row is deleted.
      }
    }
  }
}
