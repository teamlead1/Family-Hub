/// Emoji reaction model matching `public.message_reactions`.
class MessageReaction {
  const MessageReaction({
    required this.id,
    required this.messageId,
    required this.circleId,
    required this.userId,
    required this.emoji,
    required this.createdAt,
  });

  final String id;
  final String messageId;
  final String circleId;
  final String userId;
  final String emoji;
  final DateTime createdAt;

  factory MessageReaction.fromMap(Map<String, dynamic> map) {
    return MessageReaction(
      id: map['id'] as String,
      messageId: map['message_id'] as String,
      circleId: map['circle_id'] as String,
      userId: map['user_id'] as String,
      emoji: map['emoji'] as String,
      createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
    );
  }

  factory MessageReaction.fromJson(Map<String, dynamic> json) =>
      MessageReaction.fromMap(json);

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'message_id': messageId,
      'circle_id': circleId,
      'user_id': userId,
      'emoji': emoji,
      'created_at': createdAt.toUtc().toIso8601String(),
    };
  }
}
