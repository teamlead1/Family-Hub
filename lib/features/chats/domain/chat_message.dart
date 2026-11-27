/// Chat message model matching `public.messages`.
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.circleId,
    required this.senderId,
    this.receiverId,
    required this.content,
    this.imageUrl,
    required this.isRead,
    required this.createdAt,
  });

  final String id;
  final String circleId;
  final String senderId;
  final String? receiverId;
  final String content;
  final String? imageUrl;
  final bool isRead;
  final DateTime createdAt;

  bool get isFamilyRoom => receiverId == null;

  factory ChatMessage.fromMap(Map<String, dynamic> map) {
    return ChatMessage(
      id: map['id'] as String,
      circleId: map['circle_id'] as String,
      senderId: map['sender_id'] as String,
      receiverId: map['receiver_id'] as String?,
      content: (map['content'] as String?) ?? '',
      imageUrl: map['image_url'] as String?,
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
      'is_read': isRead,
      'created_at': createdAt.toUtc().toIso8601String(),
    };
  }
}
