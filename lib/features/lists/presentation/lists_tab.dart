import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/connectivity_providers.dart';
import '../../circle/domain/circle.dart';
import '../domain/list_item.dart';
import 'lists_providers.dart';

/// Real-time shared checklists tab (Groceries, To-Dos, and custom lists).
class ListsTab extends ConsumerStatefulWidget {
  const ListsTab({super.key, required this.circle});

  final Circle circle;

  @override
  ConsumerState<ListsTab> createState() => _ListsTabState();
}

class _ListsTabState extends ConsumerState<ListsTab> {
  static const _defaultLists = ['Groceries', 'To-Dos'];

  final _itemController = TextEditingController();
  String _selectedList = 'Groceries';
  bool _isAdding = false;

  @override
  void dispose() {
    _itemController.dispose();
    super.dispose();
  }

  Future<void> _addItem() async {
    final label = _itemController.text.trim();
    if (label.isEmpty || _isAdding) return;

    setState(() => _isAdding = true);
    _itemController.clear();
    try {
      await ref.read(listsRepositoryProvider).addItem(
            circleId: widget.circle.id,
            listName: _selectedList,
            label: label,
          );
    } catch (e) {
      if (!mounted) return;
      _itemController.text = label;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Failed to add item',
      );
    } finally {
      if (mounted) setState(() => _isAdding = false);
    }
  }

  Future<void> _promptNewList() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New List'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'List Name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Select'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (name != null && name.isNotEmpty) {
      setState(() => _selectedList = name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final itemsAsync = ref.watch(circleListItemsStreamProvider(widget.circle.id));

    return itemsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, _) => Center(
        child: Text('Error loading lists: $error'),
      ),
      data: (allItems) {
        final listNames = <String>{
          ..._defaultLists,
          ...allItems.map((i) => i.listName),
          _selectedList,
        }.toList();

        final visibleItems = allItems
            .where((item) => item.listName == _selectedList)
            .toList()
          ..sort((a, b) {
            if (a.isChecked != b.isChecked) {
              return a.isChecked ? 1 : -1;
            }
            return a.createdAt.compareTo(b.createdAt);
          });

        return Column(
          children: [
            SizedBox(
              height: 56,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                children: [
                  ...listNames.map(
                    (name) => Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(name),
                        selected: name == _selectedList,
                        onSelected: (_) =>
                            setState(() => _selectedList = name),
                      ),
                    ),
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.add, size: 18),
                    label: const Text('New List'),
                    onPressed: _promptNewList,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _itemController,
                      textCapitalization: TextCapitalization.sentences,
                      onSubmitted: (_) => _addItem(),
                      decoration: InputDecoration(
                        hintText: 'Add to $_selectedList...',
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _isAdding ? null : _addItem,
                    icon: const Icon(Icons.add_rounded),
                  ),
                ],
              ),
            ),
            Expanded(
              child: visibleItems.isEmpty
                  ? Center(
                      child: Text(
                        'No items in $_selectedList yet.',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 16),
                      itemCount: visibleItems.length,
                      itemBuilder: (context, index) {
                        final item = visibleItems[index];
                        return _ChecklistRow(
                          item: item,
                          onToggle: (checked) async {
                            try {
                              await ref
                                  .read(listsRepositoryProvider)
                                  .toggleItem(
                                    itemId: item.id,
                                    isChecked: checked,
                                  );
                            } catch (e) {
                              if (!context.mounted) return;
                              showActionErrorSnackBar(
                                context,
                                e,
                                isOnline:
                                    ref.read(isOnlineProvider).valueOrNull ??
                                        true,
                                fallbackPrefix: 'Failed to update item',
                              );
                            }
                          },
                          onDelete: () async {
                            try {
                              await ref
                                  .read(listsRepositoryProvider)
                                  .deleteItem(item.id);
                            } catch (e) {
                              if (!context.mounted) return;
                              showActionErrorSnackBar(
                                context,
                                e,
                                isOnline:
                                    ref.read(isOnlineProvider).valueOrNull ??
                                        true,
                                fallbackPrefix: 'Failed to delete item',
                              );
                            }
                          },
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _ChecklistRow extends StatelessWidget {
  const _ChecklistRow({
    required this.item,
    required this.onToggle,
    required this.onDelete,
  });

  final ListItem item;
  final ValueChanged<bool> onToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Checkbox(
        value: item.isChecked,
        onChanged: (value) => onToggle(value ?? false),
      ),
      title: Text(
        item.label,
        style: TextStyle(
          decoration: item.isChecked ? TextDecoration.lineThrough : null,
          color: item.isChecked
              ? Theme.of(context).colorScheme.onSurfaceVariant
              : null,
        ),
      ),
      trailing: IconButton(
        tooltip: 'Delete item',
        icon: const Icon(Icons.delete_outline_rounded),
        onPressed: onDelete,
      ),
      onTap: () => onToggle(!item.isChecked),
    );
  }
}
