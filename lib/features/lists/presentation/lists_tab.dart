import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/connectivity_providers.dart';
import '../../../core/widgets/empty_state_view.dart';
import '../../../core/widgets/pressable_scale.dart';
import '../../../core/widgets/realtime_error_view.dart';
import '../../../core/widgets/shimmer_box.dart';
import '../../ai/presentation/smart_list_sheet.dart';
import '../../circle/domain/circle.dart';
import '../domain/list_item.dart';
import 'lists_providers.dart';

/// Real-time shared checklists tab with optimistic toggles.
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

    HapticFeedback.lightImpact();
    setState(() => _isAdding = true);
    _itemController.clear();
    try {
      await ref
          .read(listsRepositoryProvider)
          .addItem(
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

  Future<void> _toggleOptimistic(ListItem item, bool nextChecked) async {
    HapticFeedback.lightImpact();
    final notifier = ref.read(
      optimisticListTogglesProvider(widget.circle.id).notifier,
    );
    notifier.setToggle(item.id, nextChecked);

    try {
      await ref
          .read(listsRepositoryProvider)
          .toggleItem(itemId: item.id, isChecked: nextChecked);
    } catch (e) {
      notifier.clear(item.id);
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Failed to update item',
      );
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
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final itemsAsync = ref.watch(
      circleListItemsStreamProvider(widget.circle.id),
    );
    final optimisticToggles = ref.watch(
      optimisticListTogglesProvider(widget.circle.id),
    );

    return itemsAsync.when(
      loading: () => const ListsSkeletonView(),
      error: (error, _) => RealtimeErrorView(
        error: error,
        fallbackTitle: 'Could not load lists',
        onReconnect: () async {
          ref.invalidate(circleListItemsStreamProvider(widget.circle.id));
        },
      ),
      data: (allItems) {
        final listNames = <String>{
          ..._defaultLists,
          ...allItems.map((i) => i.listName),
          _selectedList,
        }.toList();

        final visibleItems =
            allItems.where((item) => item.listName == _selectedList).map((
              item,
            ) {
              final override = optimisticToggles[item.id];
              if (override == null || override == item.isChecked) return item;
              return ListItem(
                id: item.id,
                circleId: item.circleId,
                listName: item.listName,
                label: item.label,
                isChecked: override,
                updatedBy: item.updatedBy,
                createdAt: item.createdAt,
              );
            }).toList()..sort((a, b) {
              if (a.isChecked != b.isChecked) {
                return a.isChecked ? 1 : -1;
              }
              return a.createdAt.compareTo(b.createdAt);
            });

        final completedCount = visibleItems.where((i) => i.isChecked).length;
        final totalCount = visibleItems.length;
        final progress = totalCount == 0 ? 0.0 : completedCount / totalCount;

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Row(
                children: [
                  Text(
                    'Shared lists',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '$completedCount / $totalCount',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 56,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                children: [
                  ...listNames.map(
                    (name) => Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(name),
                        selected: name == _selectedList,
                        onSelected: (_) => setState(() => _selectedList = name),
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
            if (totalCount > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '$completedCount of $totalCount completed',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          '${(progress * 100).round()}%',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: progress),
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOutCubic,
                        builder: (context, value, _) => LinearProgressIndicator(
                          value: value,
                          minHeight: 6,
                          backgroundColor: scheme.surfaceContainerHighest,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _itemController,
                      textCapitalization: TextCapitalization.sentences,
                      onSubmitted: (_) => _addItem(),
                      decoration: InputDecoration(
                        hintText: 'Add an item to $_selectedList',
                        prefixIcon: Icon(
                          Icons.add_task_rounded,
                          color: scheme.primary,
                        ),
                        filled: true,
                        fillColor: scheme.surfaceContainerHigh,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide(
                            color: scheme.primary,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Smart Add with Gemini',
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(52),
                    ),
                    onPressed: () {
                      HapticFeedback.lightImpact();
                      showSmartListSheet(
                        context,
                        circleId: widget.circle.id,
                        selectedList: _selectedList,
                        existingItems: visibleItems
                            .map((i) => i.label)
                            .toList(growable: false),
                      );
                    },
                    icon: const Icon(Icons.auto_awesome_rounded),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    tooltip: 'Add item',
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(52),
                    ),
                    onPressed: _isAdding ? null : _addItem,
                    icon: const Icon(Icons.add_rounded),
                  ),
                ],
              ),
            ),
            Expanded(
              child: visibleItems.isEmpty
                  ? EmptyStateView(
                      icon: Icons.checklist_rounded,
                      title: '$_selectedList is empty',
                      subtitle: 'Add items above to share a live checklist with your circle.',
                    )
                  : ListView.separated(
                      // ignore: deprecated_member_use
                      cacheExtent: 600,
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                      itemCount: visibleItems.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final item = visibleItems[index];
                        return StaggeredFadeSlide(
                          index: index,
                          child: RepaintBoundary(
                            child: _ChecklistRow(
                              key: ValueKey(item.id),
                              item: item,
                              onToggle: (checked) =>
                                  _toggleOptimistic(item, checked),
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
                                        ref
                                            .read(isOnlineProvider)
                                            .valueOrNull ??
                                        true,
                                    fallbackPrefix: 'Failed to delete item',
                                  );
                                }
                              },
                            ),
                          ),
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
    super.key,
    required this.item,
    required this.onToggle,
    required this.onDelete,
  });

  final ListItem item;
  final ValueChanged<bool> onToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Dismissible(
      key: ValueKey('dismiss_${item.id}'),
      direction: DismissDirection.endToStart,
      onDismissed: (_) => onDelete(),
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Icon(
          Icons.delete_outline_rounded,
          color: scheme.onErrorContainer,
        ),
      ),
      child: Card(
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 2,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          leading: AnimatedScale(
            scale: item.isChecked ? 1.05 : 1.0,
            duration: const Duration(milliseconds: 160),
            child: Checkbox(
              value: item.isChecked,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(7),
              ),
              side: BorderSide(
                color: item.isChecked ? scheme.primary : scheme.outline,
                width: 2,
              ),
              visualDensity: VisualDensity.comfortable,
              onChanged: (value) => onToggle(value ?? false),
            ),
          ),
          title: AnimatedOpacity(
            opacity: item.isChecked ? 0.6 : 1.0,
            duration: const Duration(milliseconds: 200),
            child: AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 200),
              style: (theme.textTheme.bodyLarge ?? const TextStyle()).copyWith(
                decoration: item.isChecked ? TextDecoration.lineThrough : null,
                color: item.isChecked
                    ? scheme.onSurfaceVariant
                    : scheme.onSurface,
              ),
              child: Text(item.label),
            ),
          ),
          trailing: IconButton(
            tooltip: 'Delete item',
            icon: Icon(
              Icons.delete_outline_rounded,
              color: scheme.onSurfaceVariant,
            ),
            onPressed: onDelete,
          ),
          onTap: () => onToggle(!item.isChecked),
        ),
      ),
    );
  }
}
