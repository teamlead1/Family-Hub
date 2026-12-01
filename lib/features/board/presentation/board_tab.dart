import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/network/connectivity_providers.dart';
import '../../../core/widgets/empty_state_view.dart';
import '../../../core/widgets/pressable_scale.dart';
import '../../../core/widgets/realtime_error_view.dart';
import '../../../core/widgets/shimmer_box.dart';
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
                      .map((c) => DropdownMenuItem(value: c, child: Text(c)))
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
        icon: const Icon(Icons.push_pin_outlined),
        label: const Text('Pin Info'),
      ),
      body: Column(
        children: [
          SizedBox(
            height: 56,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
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
              loading: () => const BoardSkeletonView(),
              error: (error, _) => RealtimeErrorView(
                error: error,
                fallbackTitle: 'Could not load board',
                onReconnect: () async {
                  ref.invalidate(pinnedNotesProvider(widget.circle.id));
                },
              ),
              data: (notes) {
                final filtered = _selectedCategory == 'All'
                    ? notes
                    : notes
                          .where((n) => n.category == _selectedCategory)
                          .toList();

                if (filtered.isEmpty) {
                  return const EmptyStateView(
                    icon: Icons.push_pin_outlined,
                    title: 'No pinned cards yet',
                    subtitle: 'Tap "Pin Info" to save Wi-Fi passwords, bills, or emergency contacts.',
                  );
                }

                final featured = filtered.first;
                final older = filtered.skip(1).toList();

                return RefreshIndicator(
                  onRefresh: () async {
                    ref.invalidate(pinnedNotesProvider(widget.circle.id));
                  },
                  child: ListView.separated(
                    // ignore: deprecated_member_use
                    cacheExtent: 600,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 92),
                    itemCount: older.length + 1,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      final note = index == 0 ? featured : older[index - 1];
                      return StaggeredFadeSlide(
                        index: index,
                        child: PressableScale(
                          child: RepaintBoundary(
                            child: _PinnedNoteCard(
                              note: note,
                              featured: index == 0,
                              onEdit: () => _showNoteDialog(existing: note),
                              onDelete: () => _deleteNote(note),
                            ),
                          ),
                        ),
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
    this.featured = false,
  });

  final PinnedNote note;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final bool featured;

  IconData _categoryIcon(String category) {
    switch (category) {
      case 'Wi-Fi':
        return Icons.wifi_rounded;
      case 'Bills':
        return Icons.receipt_long_rounded;
      case 'Emergency':
        return Icons.emergency_outlined;
      default:
        return Icons.push_pin_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final updatedLabel = DateFormat.MMMd().add_jm().format(note.updatedAt);

    return Card(
      color: featured ? scheme.primaryContainer.withValues(alpha: 0.65) : null,
      elevation: featured ? 1 : 0,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (featured) ...[
                  Icon(Icons.star_rounded, color: scheme.primary, size: 20),
                  const SizedBox(width: 6),
                  Text(
                    'CURRENT',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.1,
                    ),
                  ),
                  const Spacer(),
                ],
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _categoryIcon(note.category),
                        size: 14,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        note.category,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Edit',
                  icon: Icon(
                    Icons.edit_outlined,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                  onPressed: onEdit,
                ),
                IconButton(
                  tooltip: 'Delete',
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                  onPressed: onDelete,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              note.title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            SelectableText(
              note.body,
              style: theme.textTheme.bodyMedium?.copyWith(
                height: 1.45,
                color: scheme.onSurface.withValues(alpha: 0.9),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Updated $updatedLabel',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
