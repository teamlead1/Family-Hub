import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/network/connectivity_providers.dart';
import '../../../core/security/e2ee_service.dart';

import '../domain/chat_message.dart';
import '../domain/message_reaction.dart';
import 'offline_outbox_service.dart';

class _CachedSignedUrl {
  const _CachedSignedUrl({required this.url, required this.expiresAt});

  final String url;
  final DateTime expiresAt;

  bool get isValid => DateTime.now().isBefore(expiresAt);
}

/// Handles real-time messaging, reactions, rich media uploads, signed URLs,
/// read receipts, and 5-minute message deletion.
class ChatRepository {
  ChatRepository(this._client, [this._e2ee, this._outbox]);

  static const String _bucketName = 'chat-media';
  static const int _signedUrlTtlSeconds = 3600;
  static const int maxAttachmentBytes = 52428800; // 50 MB

  final SupabaseClient _client;
  final E2eeService? _e2ee;
  final OfflineOutboxService? _outbox;
  final Map<String, _CachedSignedUrl> _signedUrlCache = {};
  final Map<String, Future<String>> _inFlightSignedUrls = {};
  final Set<String> _acknowledgedMessageIds = {};
  final _random = Random.secure();

  Stream<List<ChatMessage>> watchCircleMessages(String circleId) {
    return _client
        .from('messages')
        .stream(primaryKey: ['id'])
        .eq('circle_id', circleId)
        .order('created_at', ascending: true)
        .map((rows) => rows.map(ChatMessage.fromMap).toList());
  }

  Stream<List<MessageReaction>> watchCircleReactions(String circleId) {
    return _client
        .from('message_reactions')
        .stream(primaryKey: ['id'])
        .eq('circle_id', circleId)
        .order('created_at', ascending: true)
        .map((rows) => rows.map(MessageReaction.fromMap).toList());
  }

  Future<void> toggleReaction({
    required String messageId,
    required String circleId,
    required String emoji,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw StateError('You must be signed in to react.');
    }

    final existing = await _client
        .from('message_reactions')
        .select('id, emoji')
        .eq('message_id', messageId)
        .eq('user_id', userId)
        .maybeSingle();

    if (existing != null && existing['emoji'] == emoji) {
      await _client
          .from('message_reactions')
          .delete()
          .eq('id', existing['id'] as String);
      return;
    }

    await _client.from('message_reactions').upsert(
      {
        'message_id': messageId,
        'circle_id': circleId,
        'user_id': userId,
        'emoji': emoji,
      },
      onConflict: 'message_id,user_id',
    );
  }

  /// Sends a message or queues plain text into [OfflineOutboxService] when
  /// offline/disconnected. Returns `true` if uploaded immediately or `false` if
  /// queued for automatic background delivery.
  Future<bool> sendMessage({
    required String circleId,
    required String content,
    String? receiverId,
    String? imageUrl,
    String attachmentType = 'text',
    Map<String, dynamic>? attachmentMeta,
    String? replyToId,
    bool enqueueIfOffline = true,
    DateTime? createdAt,
  }) async {
    final senderId = _client.auth.currentUser?.id;
    if (senderId == null) {
      throw StateError('You must be signed in to send messages.');
    }

    final trimmed = content.trim();
    if (trimmed.isEmpty &&
        (imageUrl == null || imageUrl.isEmpty) &&
        attachmentType == 'text') {
      return true;
    }

    final canEnqueueText = enqueueIfOffline &&
        _outbox != null &&
        attachmentType == 'text' &&
        (imageUrl == null || imageUrl.isEmpty);

    if (canEnqueueText) {
      final connectivity = await Connectivity().checkConnectivity();
      if (!hasNetworkConnection(connectivity)) {
        await _outbox.enqueue(
          circleId: circleId,
          senderId: senderId,
          dmPeerId: receiverId,
          text: trimmed,
          replyToId: replyToId,
          createdAt: createdAt,
        );
        return false;
      }
    }

    try {
      var outgoingContent = trimmed;
      var isEncrypted = false;
      String? encryptionNonce;
      var keyVersion = 1;

      if (_e2ee != null && trimmed.isNotEmpty) {
        final encrypted = await _e2ee.encryptOutgoingText(
          circleId: circleId,
          plaintext: trimmed,
          receiverId: receiverId,
        );
        if (encrypted != null) {
          outgoingContent = encrypted.ciphertextBase64;
          isEncrypted = true;
          encryptionNonce = encrypted.nonceBase64;
          keyVersion = encrypted.keyVersion;
        }
      }

      await _client.from('messages').insert({
        'circle_id': circleId,
        'sender_id': senderId,
        'receiver_id': receiverId,
        'content': outgoingContent,
        'image_url': imageUrl,
        'attachment_type': attachmentType,
        'attachment_meta': attachmentMeta,
        'is_read': false,
        'is_encrypted': isEncrypted,
        'encryption_nonce': ?encryptionNonce,
        'key_version': keyVersion,
      }).timeout(const Duration(seconds: 15));
      return true;
    } catch (e) {
      if (canEnqueueText && isOfflineError(e)) {
        await _outbox.enqueue(
          circleId: circleId,
          senderId: senderId,
          dmPeerId: receiverId,
          text: trimmed,
          replyToId: replyToId,
          createdAt: createdAt,
        );
        return false;
      }
      rethrow;
    }
  }

  Future<String> sendMediaMessage({
    required String circleId,
    required File file,
    required String attachmentType,
    required String fileName,
    String? mimeType,
    String? receiverId,
    String caption = '',
    Map<String, dynamic>? extraMeta,
  }) async {
    final senderId = _client.auth.currentUser?.id;
    if (senderId == null) {
      throw StateError('You must be signed in to send attachments.');
    }

    final fileSize = await file.length();
    if (fileSize > maxAttachmentBytes) {
      throw ArgumentError('File exceeds the 50 MB limit.');
    }

    final ext = _extractExtension(fileName, attachmentType);
    final uniqueId =
        '${DateTime.now().microsecondsSinceEpoch}_${_random.nextInt(999999)}';
    final storagePath = '$circleId/$senderId/$uniqueId.$ext';

    await _client.storage.from(_bucketName).upload(
          storagePath,
          file,
          fileOptions: FileOptions(
            contentType: mimeType ?? _defaultMimeType(attachmentType, ext),
            upsert: false,
          ),
        );

    await sendMessage(
      circleId: circleId,
      content: caption,
      receiverId: receiverId,
      imageUrl: storagePath,
      attachmentType: attachmentType,
      attachmentMeta: {
        'file_name': fileName,
        'file_size': fileSize,
        'mime_type': ?mimeType,
        ...?extraMeta,
      },
    );

    return storagePath;
  }

  /// Uploads a compressed AAC/M4A voice note to private storage and inserts
  /// an `audio` message with duration and waveform amplitude metadata.
  Future<String> sendVoiceNote({
    required String circleId,
    required File file,
    required int durationMs,
    required List<double> amplitudes,
    String? receiverId,
    Map<String, dynamic>? extraMeta,
  }) {
    return sendMediaMessage(
      circleId: circleId,
      file: file,
      attachmentType: 'audio',
      fileName: 'voice_note_${DateTime.now().millisecondsSinceEpoch}.m4a',
      mimeType: 'audio/mp4',
      receiverId: receiverId,
      extraMeta: {
        'voice_note': true,
        'duration_ms': durationMs,
        'amplitudes': amplitudes,
        ...?extraMeta,
      },
    );
  }

  Future<void> uploadAndSendImage({
    required String circleId,
    required File file,
    String? receiverId,
    String caption = '',
  }) async {
    await sendMediaMessage(
      circleId: circleId,
      file: file,
      attachmentType: 'image',
      fileName: 'photo.jpg',
      mimeType: 'image/jpeg',
      receiverId: receiverId,
      caption: caption,
    );
  }

  Future<void> sendLocationMessage({
    required String circleId,
    required double lat,
    required double lng,
    String? receiverId,
  }) {
    return sendMessage(
      circleId: circleId,
      content: '',
      receiverId: receiverId,
      attachmentType: 'location',
      attachmentMeta: {
        'lat': lat,
        'lng': lng,
      },
    );
  }

  Future<void> sendContactMessage({
    required String circleId,
    required String name,
    required String phone,
    String? receiverId,
  }) {
    return sendMessage(
      circleId: circleId,
      content: '',
      receiverId: receiverId,
      attachmentType: 'contact',
      attachmentMeta: {
        'contact_name': name.trim(),
        'contact_phone': phone.trim(),
      },
    );
  }

  Future<String> getSignedImageUrl(String storagePath) async {
    final trimmed = storagePath.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }

    final normalizedPath =
        trimmed.startsWith('/') ? trimmed.substring(1) : trimmed;
    final cached = _signedUrlCache[normalizedPath];
    if (cached != null && cached.isValid) {
      return cached.url;
    }

    final existingFuture = _inFlightSignedUrls[normalizedPath];
    if (existingFuture != null) {
      return existingFuture;
    }

    final future = () async {
      final signedUrl = await _client.storage
          .from(_bucketName)
          .createSignedUrl(normalizedPath, _signedUrlTtlSeconds);

      _signedUrlCache[normalizedPath] = _CachedSignedUrl(
        url: signedUrl,
        expiresAt: DateTime.now().add(const Duration(minutes: 50)),
      );
      return signedUrl;
    }();

    _inFlightSignedUrls[normalizedPath] = future;
    try {
      return await future;
    } finally {
      _inFlightSignedUrls.remove(normalizedPath);
    }
  }

  Future<void> markMessagesAsRead(List<String> messageIds) async {
    if (messageIds.isEmpty) return;
    await _client
        .from('messages')
        .update({'is_read': true})
        .inFilter('id', messageIds);
  }

  /// Acknowledges local download of a video attachment and removes the temporary
  /// cloud object from `chat-media` once all intended recipients have saved it.
  Future<bool> acknowledgeAndCleanupMedia(ChatMessage message) async {
    final userId = _client.auth.currentUser?.id;
    final path = message.imageUrl?.trim() ?? '';
    if (userId == null ||
        message.attachmentType != 'video' ||
        path.isEmpty ||
        path.startsWith('http://') ||
        path.startsWith('https://') ||
        message.senderId == userId ||
        message.mediaPurgedAt != null) {
      return false;
    }

    if (_acknowledgedMessageIds.contains(message.id) &&
        message.mediaDownloadedBy.contains(userId)) {
      return false;
    }

    try {
      final res = await _client.rpc(
        'acknowledge_media_download',
        params: {'p_message_id': message.id},
      );
      _acknowledgedMessageIds.add(message.id);

      final rows = (res as List?) ?? const [];
      if (rows.isEmpty) return false;
      final row = Map<String, dynamic>.from(rows.first as Map);
      final shouldPurge = row['should_purge'] == true;
      final storagePath = (row['storage_path'] as String?)?.trim() ?? path;
      if (!shouldPurge || storagePath.isEmpty) return false;

      await _client.storage.from(_bucketName).remove([storagePath]);
      _signedUrlCache.remove(storagePath);
      await _client.rpc(
        'mark_media_purged',
        params: {'p_message_id': message.id},
      );
      return true;
    } catch (_) {
      // Fail gracefully if offline or before `whatsapp_media_relay.sql` is applied.
      return false;
    }
  }

  /// Deletes a message within the 5-minute RLS window and removes any
  /// associated media/file from the `chat-media` bucket.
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

  String _extractExtension(String fileName, String attachmentType) {
    final dot = fileName.lastIndexOf('.');
    if (dot != -1 && dot < fileName.length - 1) {
      return fileName.substring(dot + 1).toLowerCase();
    }
    switch (attachmentType) {
      case 'image':
        return 'jpg';
      case 'video':
        return 'mp4';
      case 'audio':
        return 'mp3';
      default:
        return 'bin';
    }
  }

  String _defaultMimeType(String attachmentType, String ext) {
    switch (attachmentType) {
      case 'image':
        return ext == 'png' ? 'image/png' : 'image/jpeg';
      case 'video':
        return 'video/mp4';
      case 'audio':
        return ext == 'm4a' ? 'audio/mp4' : 'audio/mpeg';
      default:
        return ext == 'pdf' ? 'application/pdf' : 'application/octet-stream';
    }
  }
}
