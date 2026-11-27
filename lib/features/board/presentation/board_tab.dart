import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/network/connectivity_providers.dart';
import '../../circle/domain/circle.dart';
import '../domain/pinned_note.dart';
import 'board_providers.dart';

/// Pinned info cards tab for permanent family details (Wi-Fi, bills, emergency).
class BoardTab extends ConsumerStatefulWidget {
  const BoardTab({super.key, required this.circle});

  final Circle circle;

  @override
  ConsumerState<BoardTab> createState() => _BoardTabState();
}

class _BoardTabState extends ConsumerState<BoardTab> {
  static const _categories = ['All', 'Wi-Fi', 'Bills', 'Emergency', 'General'];
  String _selectedCategory = 'All';

  Future<void> _showNoteDialog({PinnedNote? existing}) async {
    final titleController = TextEditingController(text: existing?.title ?? '');
    final bodyController = TextEditingController(text: existing?.body ?? '');
    var category = existing?.category ?? 'General';
    if (!_categories.contains(category)) {
      category = 'General';
    }

    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(existing == null ? 'New Pinned Card' : 'Edit Card'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: titleController,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Title (e.g., Home Wi-Fi)',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: category,
                  decoration: const InputDecoration(labelText: 'Category'),
                  items: _categories
                      .where((c) => c != 'All')
                      .map(
                        (c) => DropdownMenuItem(value: c, child: Text(c)),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => category = value);
                    }
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: bodyController,
                  minLines: 3,
                  maxLines: 6,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Details',
                    alignLabelWithHint: true,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(existing == null ? 'Pin Card' : 'Save'),
            ),
          ],
        ),
      ),
    );

    final title = titleController.text.trim();
    final body = bodyController.text.trim();
    titleController.dispose();
    bodyController.dispose();

    if (saved != true || title.isEmpty || body.isEmpty) return;

    try {
      final repo = ref.read(boardRepositoryProvider);
      if (existing == null) {
        await repo.createNote(
          circleId: widget.circle.id,
          title: title,
          body: body,
          category: category,
        );
      } else {
        await repo.updateNote(
          noteId: existing.id,
          title: title,
          body: body,
          category: category,
        );
      }
      ref.invalidate(pinnedNotesProvider(widget.circle.id));
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Failed to save card',
      );
    }
  }

  Future<void> _deleteNote(PinnedNote note) async {
    try {
      await ref.read(boardRepositoryProvider).deleteNote(note.id);
      ref.invalidate(pinnedNotesProvider(widget.circle.id));
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Failed to delete card',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final notesAsync = ref.watch(pinnedNotesProvider(widget.circle.id));

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showNoteDialog(),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Pin Info'),
      ),
      body: Column(
        children: [
          SizedBox(
            height: 56,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              children: _categories
                  .map(
                    (cat) => Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        label: Text(cat),
                        selected: cat == _selectedCategory,
                        onSelected: (_) =>
                            setState(() => _selectedCategory = cat),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
          Expanded(
            child: notesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Failed to load board: $error'),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () =>
                          ref.invalidate(pinnedNotesProvider(widget.circle.id)),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
              data: (notes) {
                final filtered = _selectedCategory == 'All'
                    ? notes
                    : notes
                        .where((n) => n.category == _selectedCategory)
                        .toList();

                if (filtered.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'No pinned cards yet.\nTap "Pin Info" to save Wi-Fi passwords, bills, or emergency contacts.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                      ),
                    ),
                  );
                }

                return RefreshIndicator(
                  onRefresh: () async {
                    ref.invalidate(pinnedNotesProvider(widget.circle.id));
                  },
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 88),
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      final note = filtered[index];
                      return _PinnedNoteCard(
                        note: note,
                        onEdit: () => _showNoteDialog(existing: note),
                        onDelete: () => _deleteNote(note),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _PinnedNoteCard extends StatelessWidget {
  const _PinnedNoteCard({
    required this.note,
    required this.onEdit,
    required this.onDelete,
  });

  final PinnedNote note;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final updatedLabel = DateFormat.MMMd().add_jm().format(note.updatedAt);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Chip(
                  label: Text(note.category),
                  visualDensity: VisualDensity.compact,
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Edit',
                  icon: const Icon(Icons.edit_outlined, size: 20),
                  onPressed: onEdit,
                ),
                IconButton(
                  tooltip: 'Delete',
                  icon: const Icon(Icons.delete_outline_rounded, size: 20),
                  onPressed: onDelete,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              note.title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            SelectableText(
              note.body,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 10),
            Text(
              'Updated $updatedLabel',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
