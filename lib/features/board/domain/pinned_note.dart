/// Pinned info card model matching `public.pinned_notes`.
class PinnedNote {
  const PinnedNote({
    required this.id,
    required this.circleId,
    required this.title,
    required this.body,
    required this.category,
    required this.updatedAt,
  });

  final String id;
  final String circleId;
  final String title;
  final String body;
  final String category;
  final DateTime updatedAt;

  factory PinnedNote.fromMap(Map<String, dynamic> map) {
    return PinnedNote(
      id: map['id'] as String,
      circleId: map['circle_id'] as String,
      title: map['title'] as String,
      body: map['body'] as String,
      category: (map['category'] as String?) ?? 'General',
      updatedAt: DateTime.parse(map['updated_at'] as String).toLocal(),
    );
  }

  factory PinnedNote.fromJson(Map<String, dynamic> json) =>
      PinnedNote.fromMap(json);

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'circle_id': circleId,
      'title': title,
      'body': body,
      'category': category,
      'updated_at': updatedAt.toUtc().toIso8601String(),
    };
  }
}
