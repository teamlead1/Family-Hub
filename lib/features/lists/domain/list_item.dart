/// Shared checklist item matching `public.list_items`.
class ListItem {
  const ListItem({
    required this.id,
    required this.circleId,
    required this.listName,
    required this.label,
    required this.isChecked,
    this.updatedBy,
    required this.createdAt,
  });

  final String id;
  final String circleId;
  final String listName;
  final String label;
  final bool isChecked;
  final String? updatedBy;
  final DateTime createdAt;

  factory ListItem.fromMap(Map<String, dynamic> map) {
    return ListItem(
      id: map['id'] as String,
      circleId: map['circle_id'] as String,
      listName: (map['list_name'] as String?) ?? 'Groceries',
      label: map['label'] as String,
      isChecked: (map['is_checked'] as bool?) ?? false,
      updatedBy: map['updated_by'] as String?,
      createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
    );
  }

  factory ListItem.fromJson(Map<String, dynamic> json) =>
      ListItem.fromMap(json);

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'circle_id': circleId,
      'list_name': listName,
      'label': label,
      'is_checked': isChecked,
      'updated_by': updatedBy,
      'created_at': createdAt.toUtc().toIso8601String(),
    };
  }
}
