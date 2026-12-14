import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/list_item.dart';

/// Manages real-time shared checklists (`public.list_items`).
class ListsRepository {
  ListsRepository(this._client);

  final SupabaseClient _client;

  Stream<List<ListItem>> watchListItems(String circleId) {
    return _client
        .from('list_items')
        .stream(primaryKey: ['id'])
        .eq('circle_id', circleId)
        .order('created_at', ascending: true)
        .map((rows) => rows.map(ListItem.fromMap).toList());
  }

  Future<void> addItem({
    required String circleId,
    required String listName,
    required String label,
  }) async {
    await addItems(
      circleId: circleId,
      listName: listName,
      labels: [label],
    );
  }

  /// Inserts multiple checklist [labels] into [listName] in a single batch.
  Future<void> addItems({
    required String circleId,
    required String listName,
    required Iterable<String> labels,
  }) async {
    final userId = _client.auth.currentUser?.id;
    final normalizedList =
        listName.trim().isEmpty ? 'Groceries' : listName.trim();
    final rows = [
      for (final raw in labels)
        if (raw.trim().isNotEmpty)
          {
            'circle_id': circleId,
            'list_name': normalizedList,
            'label': raw.trim(),
            'is_checked': false,
            'updated_by': userId,
          },
    ];
    if (rows.isEmpty) return;

    await _client.from('list_items').insert(rows);
  }

  Future<void> toggleItem({
    required String itemId,
    required bool isChecked,
  }) async {
    final userId = _client.auth.currentUser?.id;
    await _client.from('list_items').update({
      'is_checked': isChecked,
      'updated_by': userId,
    }).eq('id', itemId);
  }

  Future<void> deleteItem(String itemId) async {
    await _client.from('list_items').delete().eq('id', itemId);
  }
}
