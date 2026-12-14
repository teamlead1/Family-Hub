import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lists/presentation/lists_providers.dart';
import '../data/gemini_assistant_repository.dart';
import 'ai_providers.dart';

/// Opens a Gemini-powered sheet to generate checklist items from a prompt
/// or pasted text and batch-add them to [selectedList].
Future<void> showSmartListSheet(
  BuildContext context, {
  required String circleId,
  required String selectedList,
  List<String> existingItems = const [],
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _SmartListSheet(
      circleId: circleId,
      selectedList: selectedList,
      existingItems: existingItems,
    ),
  );
}

class _SmartListSheet extends ConsumerStatefulWidget {
  const _SmartListSheet({
    required this.circleId,
    required this.selectedList,
    this.existingItems = const [],
  });

  final String circleId;
  final String selectedList;
  final List<String> existingItems;

  @override
  ConsumerState<_SmartListSheet> createState() => _SmartListSheetState();
}

class _SmartListSheetState extends ConsumerState<_SmartListSheet> {
  static const _examplePrompts = [
    'Taco night dinner for 4 people',
    'Weekend family road trip packing',
    'Sunday kitchen & home reset chores',
  ];

  final _promptController = TextEditingController();

  bool _isGenerating = false;
  bool _isSaving = false;
  String? _error;
  bool _needsSetup = false;
  SmartListResult? _result;
  final Set<int> _selectedIndices = {};

  @override
  void dispose() {
    _promptController.dispose();
    super.dispose();
  }

  Future<void> _generate([String? preset]) async {
    final prompt = (preset ?? _promptController.text).trim();
    if (prompt.isEmpty || _isGenerating) return;
    if (preset != null) {
      _promptController.text = preset;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _isGenerating = true;
      _error = null;
      _needsSetup = false;
    });

    try {
      final result =
          await ref.read(geminiAssistantRepositoryProvider).generateList(
                circleId: widget.circleId,
                selectedList: widget.selectedList,
                prompt: prompt,
                existingItems: widget.existingItems,
              );
      if (!mounted) return;
      setState(() {
        _result = result;
        _selectedIndices
          ..clear()
          ..addAll(List.generate(result.items.length, (i) => i));
        _isGenerating = false;
      });
    } on GeminiAssistantException catch (e) {
      if (!mounted) return;
      setState(() {
        _isGenerating = false;
        _error = e.message;
        _needsSetup = e.isNotConfigured;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isGenerating = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _saveSelected() async {
    final result = _result;
    if (result == null || _selectedIndices.isEmpty || _isSaving) return;

    HapticFeedback.lightImpact();
    setState(() => _isSaving = true);
    final repo = ref.read(listsRepositoryProvider);

    try {
      final chosen = [
        for (var i = 0; i < result.items.length; i++)
          if (_selectedIndices.contains(i)) result.items[i],
      ];
      await repo.addItems(
        circleId: widget.circleId,
        listName: widget.selectedList,
        labels: chosen,
      );
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Added ${chosen.length} item${chosen.length == 1 ? '' : 's'} to ${widget.selectedList}',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to add items: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.68,
        minChildSize: 0.45,
        maxChildSize: 0.9,
        builder: (context, scrollController) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(
                      Icons.auto_awesome_rounded,
                      color: scheme.onPrimaryContainer,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Smart Add to ${widget.selectedList}',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'Describe a meal, trip, or paste a recipe/note',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                controller: scrollController,
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _examplePrompts
                        .map(
                          (example) => ActionChip(
                            label: Text(example),
                            onPressed:
                                _isGenerating ? null : () => _generate(example),
                          ),
                        )
                        .toList(),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _promptController,
                    minLines: 2,
                    maxLines: 4,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      hintText:
                          'e.g. "Pasta dinner with garlic bread" or paste a list...',
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _isGenerating ? null : () => _generate(),
                      icon: _isGenerating
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: scheme.onPrimary,
                              ),
                            )
                          : const Icon(Icons.auto_awesome_rounded),
                      label: Text(
                        _isGenerating ? 'Generating...' : 'Generate Checklist',
                      ),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_needsSetup) ...[
                              Row(
                                children: [
                                  Icon(
                                    Icons.settings_suggest_outlined,
                                    color: scheme.error,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    'Gemini Setup Required',
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                            ],
                            Text(
                              _error!,
                              style: _needsSetup
                                  ? null
                                  : TextStyle(color: scheme.error),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (_result != null) ...[
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _result!.listTitle.isNotEmpty
                                ? _result!.listTitle
                                : 'Suggested Items',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            setState(() {
                              if (_selectedIndices.length ==
                                  _result!.items.length) {
                                _selectedIndices.clear();
                              } else {
                                _selectedIndices
                                  ..clear()
                                  ..addAll(
                                    List.generate(
                                        _result!.items.length, (i) => i),
                                  );
                              }
                            });
                          },
                          child: Text(
                            _selectedIndices.length == _result!.items.length
                                ? 'Deselect All'
                                : 'Select All',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ..._result!.items.asMap().entries.map((entry) {
                      final idx = entry.key;
                      final item = entry.value;
                      final checked = _selectedIndices.contains(idx);
                      return CheckboxListTile(
                        value: checked,
                        dense: true,
                        controlAffinity: ListTileControlAffinity.leading,
                        contentPadding: EdgeInsets.zero,
                        title: Text(item),
                        onChanged: _isSaving
                            ? null
                            : (val) {
                                setState(() {
                                  if (val == true) {
                                    _selectedIndices.add(idx);
                                  } else {
                                    _selectedIndices.remove(idx);
                                  }
                                });
                              },
                      );
                    }),
                  ],
                ],
              ),
            ),
            if (_result != null && _result!.items.isNotEmpty)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _selectedIndices.isEmpty || _isSaving
                          ? null
                          : _saveSelected,
                      icon: _isSaving
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: scheme.onPrimary,
                              ),
                            )
                          : const Icon(Icons.playlist_add_check_rounded),
                      label: Text(
                        'Add ${_selectedIndices.length} Item${_selectedIndices.length == 1 ? '' : 's'} to ${widget.selectedList}',
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
