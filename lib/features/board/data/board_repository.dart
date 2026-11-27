import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/pinned_note.dart';

/// Manages pinned info cards (`public.pinned_notes`) for a Circle.
class BoardRepository {
  BoardRepository(this._client);

  final SupabaseClient _client;

  Future<List<PinnedNote>> fetchNotes(String circleId) async {
    final rows = await _client
        .from('pinned_notes')
        .select()
        .eq('circle_id', circleId)
        .order('updated_at', ascending: false);

    return (rows as List)
        .cast<Map<String, dynamic>>()
        .map(PinnedNote.fromMap)
        .toList();
  }

  Future<void> createNote({
    required String circleId,
    required String title,
    required String body,
    required String category,
  }) async {
    await _client.from('pinned_notes').insert({
      'circle_id': circleId,
      'title': title.trim(),
      'body': body.trim(),
      'category': category.trim().isEmpty ? 'General' : category.trim(),
    });
  }

  Future<void> updateNote({
    required String noteId,
    required String title,
    required String body,
    required String category,
  }) async {
    await _client.from('pinned_notes').update({
      'title': title.trim(),
      'body': body.trim(),
      'category': category.trim().isEmpty ? 'General' : category.trim(),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', noteId);
  }

  Future<void> deleteNote(String noteId) async {
    await _client.from('pinned_notes').delete().eq('id', noteId);
  }
}
