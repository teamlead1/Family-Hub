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
  final bool isRead;
  final DateTime createdAt;

  bool get isFamilyRoom => receiverId == null;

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

    return ChatMessage(
      id: map['id'] as String,
      circleId: map['circle_id'] as String,
      senderId: map['sender_id'] as String,
      receiverId: map['receiver_id'] as String?,
      content: (map['content'] as String?) ?? '',
      imageUrl: imageUrl,
      attachmentType: resolvedType,
      attachmentMeta: meta,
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
      'is_read': isRead,
      'created_at': createdAt.toUtc().toIso8601String(),
    };
  }
}
