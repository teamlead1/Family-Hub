/// Chat message model matching `public.messages`.
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.circleId,
    required this.senderId,
    this.receiverId,
    required this.content,
    this.imageUrl,
    this.attachmentType = 'text',
    this.attachmentMeta,
    this.mediaDownloadedBy = const [],
    this.mediaPurgedAt,
    this.isEncrypted = false,
    this.encryptionNonce,
    this.keyVersion = 1,
    required this.isRead,
    required this.createdAt,
  });

  final String id;
  final String circleId;
  final String senderId;
  final String? receiverId;
  final String content;
  final String? imageUrl;
  final String attachmentType;
  final Map<String, dynamic>? attachmentMeta;
  final List<String> mediaDownloadedBy;
  final DateTime? mediaPurgedAt;
  final bool isEncrypted;
  final String? encryptionNonce;
  final int keyVersion;
  final bool isRead;
  final DateTime createdAt;

  bool get isFamilyRoom => receiverId == null;

  String? get replyToId => attachmentMeta?['reply_to_id'] as String?;
  String? get replyToSender => attachmentMeta?['reply_to_sender'] as String?;
  String? get replyToPreview => attachmentMeta?['reply_to_preview'] as String?;
  bool get isForwarded => attachmentMeta?['is_forwarded'] == true;

  ChatMessage copyWith({
    String? content,
    bool? isRead,
  }) {
    return ChatMessage(
      id: id,
      circleId: circleId,
      senderId: senderId,
      receiverId: receiverId,
      content: content ?? this.content,
      imageUrl: imageUrl,
      attachmentType: attachmentType,
      attachmentMeta: attachmentMeta,
      mediaDownloadedBy: mediaDownloadedBy,
      mediaPurgedAt: mediaPurgedAt,
      isEncrypted: isEncrypted,
      encryptionNonce: encryptionNonce,
      keyVersion: keyVersion,
      isRead: isRead ?? this.isRead,
      createdAt: createdAt,
    );
  }

  factory ChatMessage.fromMap(Map<String, dynamic> map) {
    final imageUrl = map['image_url'] as String?;
    final rawType = (map['attachment_type'] as String?)?.trim();
    final resolvedType = (rawType != null && rawType.isNotEmpty)
        ? rawType
        : ((imageUrl != null && imageUrl.trim().isNotEmpty) ? 'image' : 'text');

    final rawMeta = map['attachment_meta'];
    final meta = rawMeta is Map
        ? Map<String, dynamic>.from(rawMeta)
        : null;

    final rawDownloaded = map['media_downloaded_by'];
    final downloadedBy = rawDownloaded is List
        ? rawDownloaded.whereType<String>().toList(growable: false)
        : const <String>[];

    final rawPurged = map['media_purged_at'] as String?;
    final purgedAt = rawPurged != null && rawPurged.isNotEmpty
        ? DateTime.parse(rawPurged).toLocal()
        : null;

    return ChatMessage(
      id: map['id'] as String,
      circleId: map['circle_id'] as String,
      senderId: map['sender_id'] as String,
      receiverId: map['receiver_id'] as String?,
      content: (map['content'] as String?) ?? '',
      imageUrl: imageUrl,
      attachmentType: resolvedType,
      attachmentMeta: meta,
      mediaDownloadedBy: downloadedBy,
      mediaPurgedAt: purgedAt,
      isEncrypted: (map['is_encrypted'] as bool?) ?? false,
      encryptionNonce: map['encryption_nonce'] as String?,
      keyVersion: (map['key_version'] as num?)?.toInt() ?? 1,
      isRead: (map['is_read'] as bool?) ?? false,
      createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
    );
  }

  factory ChatMessage.fromJson(Map<String, dynamic> json) =>
      ChatMessage.fromMap(json);

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'circle_id': circleId,
      'sender_id': senderId,
      'receiver_id': receiverId,
      'content': content,
      'image_url': imageUrl,
      'attachment_type': attachmentType,
      'attachment_meta': attachmentMeta,
      'media_downloaded_by': mediaDownloadedBy,
      'media_purged_at': mediaPurgedAt?.toUtc().toIso8601String(),
      'is_encrypted': isEncrypted,
      'encryption_nonce': encryptionNonce,
      'key_version': keyVersion,
      'is_read': isRead,
      'created_at': createdAt.toUtc().toIso8601String(),
    };
  }
}
