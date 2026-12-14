import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../board/presentation/board_providers.dart';
import '../../chats/domain/chat_message.dart';
import '../../circle/domain/circle.dart';
import '../../lists/presentation/lists_providers.dart';
import '../data/gemini_assistant_repository.dart';
import 'ai_providers.dart';

/// Opens the Gemini Family Assistant modal sheet for a chat room.
Future<void> showChatAiAssistantSheet(
  BuildContext context, {
  required Circle circle,
  required String roomTitle,
  required List<ChatMessage> messages,
  required Map<String, CircleMember> memberMap,
  required String? currentUserId,
  required ValueChanged<String> onUseReply,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _ChatAiAssistantSheet(
      circle: circle,
      roomTitle: roomTitle,
      messages: messages,
      memberMap: memberMap,
      currentUserId: currentUserId,
      onUseReply: onUseReply,
    ),
  );
}

enum _AssistantTab { catchUp, ask }

class _ChatAiAssistantSheet extends ConsumerStatefulWidget {
  const _ChatAiAssistantSheet({
    required this.circle,
    required this.roomTitle,
    required this.messages,
    required this.memberMap,
    required this.currentUserId,
    required this.onUseReply,
  });

  final Circle circle;
  final String roomTitle;
  final List<ChatMessage> messages;
  final Map<String, CircleMember> memberMap;
  final String? currentUserId;
  final ValueChanged<String> onUseReply;

  @override
  ConsumerState<_ChatAiAssistantSheet> createState() =>
      _ChatAiAssistantSheetState();
}

class _ChatAiAssistantSheetState extends ConsumerState<_ChatAiAssistantSheet> {
  static const _quickPrompts = [
    'Any action items or errands for me?',
    'What decisions were made recently?',
    'Draft a warm reply to the latest message',
  ];

  final _questionController = TextEditingController();
  _AssistantTab _activeTab = _AssistantTab.catchUp;

  late final List<TranscriptEntry> _transcript;

  bool _isLoadingSummary = false;
  ChatCatchUpResult? _catchUpResult;
  String? _summaryError;
  bool _summaryNeedsSetup = false;
  List<String> _availableLists = const ['Groceries', 'To-Dos'];

  final Set<int> _addedItemIndices = {};
  final Set<int> _addingItemIndices = {};
  bool _isAddingAll = false;
  bool _isPinning = false;
  bool _hasPinned = false;

  bool _isAsking = false;
  AskChatResult? _askResult;
  String? _askError;
  bool _askNeedsSetup = false;

  @override
  void initState() {
    super.initState();
    _transcript = GeminiAssistantRepository.buildTranscript(
      widget.messages,
      memberMap: widget.memberMap,
      currentUserId: widget.currentUserId,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _runCatchUp();
    });
  }

  @override
  void dispose() {
    _questionController.dispose();
    super.dispose();
  }

  Future<void> _runCatchUp() async {
    if (_transcript.isEmpty) {
      setState(() {
        _isLoadingSummary = false;
        _summaryError = 'Send a few messages first so Gemini can summarize them.';
        _summaryNeedsSetup = false;
      });
      return;
    }

    setState(() {
      _isLoadingSummary = true;
      _summaryError = null;
      _summaryNeedsSetup = false;
      _addedItemIndices.clear();
      _addingItemIndices.clear();
      _isAddingAll = false;
      _hasPinned = false;
    });

    try {
      final existingItems =
          ref.read(circleListItemsStreamProvider(widget.circle.id)).valueOrNull;
      final availableLists = <String>{
        'Groceries',
        'To-Dos',
        if (existingItems != null) ...existingItems.map((i) => i.listName),
      }.toList(growable: false);
      _availableLists = availableLists;

      final result = await ref
          .read(geminiAssistantRepositoryProvider)
          .summarizeChat(
            circleId: widget.circle.id,
            circleName: widget.circle.name,
            roomTitle: widget.roomTitle,
            messages: _transcript,
            availableLists: availableLists,
          );
      if (!mounted) return;
      setState(() {
        _catchUpResult = result;
        _isLoadingSummary = false;
      });
    } on GeminiAssistantException catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoadingSummary = false;
        _summaryError = e.message;
        _summaryNeedsSetup = e.isNotConfigured;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoadingSummary = false;
        _summaryError = e.toString();
      });
    }
  }

  String _resolvedListName(SuggestedListItem item) {
    return GeminiAssistantRepository.normalizeListName(
      item.listName,
      availableLists: _availableLists,
    );
  }

  Future<void> _addSuggestedItem(int index, SuggestedListItem item) async {
    if (_isAddingAll ||
        _addingItemIndices.contains(index) ||
        _addedItemIndices.contains(index)) {
      return;
    }
    HapticFeedback.lightImpact();
    setState(() => _addingItemIndices.add(index));
    try {
      await ref.read(listsRepositoryProvider).addItem(
            circleId: widget.circle.id,
            listName: _resolvedListName(item),
            label: item.label,
          );
      if (!mounted) return;
      setState(() {
        _addingItemIndices.remove(index);
        _addedItemIndices.add(index);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _addingItemIndices.remove(index));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not add item: $e')),
      );
    }
  }

  Future<void> _addAllSuggestedItems(List<SuggestedListItem> items) async {
    if (_isAddingAll) return;
    final pendingIndices = <int>[
      for (var i = 0; i < items.length; i++)
        if (!_addedItemIndices.contains(i) && !_addingItemIndices.contains(i))
          i,
    ];
    if (pendingIndices.isEmpty) return;

    HapticFeedback.lightImpact();
    setState(() {
      _isAddingAll = true;
      _addingItemIndices.addAll(pendingIndices);
    });

    try {
      final byList = <String, List<String>>{};
      for (final idx in pendingIndices) {
        final item = items[idx];
        byList.putIfAbsent(_resolvedListName(item), () => []).add(item.label);
      }

      final repo = ref.read(listsRepositoryProvider);
      for (final entry in byList.entries) {
        await repo.addItems(
          circleId: widget.circle.id,
          listName: entry.key,
          labels: entry.value,
        );
      }
      if (!mounted) return;
      setState(() {
        _isAddingAll = false;
        _addingItemIndices.removeAll(pendingIndices);
        _addedItemIndices.addAll(pendingIndices);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Added ${pendingIndices.length} item${pendingIndices.length == 1 ? '' : 's'} to Shared Lists',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isAddingAll = false;
        _addingItemIndices.removeAll(pendingIndices);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not add items: $e')),
      );
    }
  }

  Future<void> _pinSuggestedNote(SuggestedPinNote note) async {
    if (_isPinning || _hasPinned) return;
    HapticFeedback.lightImpact();
    setState(() => _isPinning = true);
    try {
      await ref.read(boardRepositoryProvider).createNote(
            circleId: widget.circle.id,
            title: note.title,
            body: note.body,
            category: note.category,
          );
      ref.invalidate(pinnedNotesProvider(widget.circle.id));
      if (!mounted) return;
      setState(() {
        _isPinning = false;
        _hasPinned = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Pinned "${note.title}" to Board')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isPinning = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not pin note: $e')),
      );
    }
  }

  Future<void> _askQuestion([String? overridePrompt]) async {
    final prompt = (overridePrompt ?? _questionController.text).trim();
    if (prompt.isEmpty || _isAsking) return;
    if (overridePrompt != null) {
      _questionController.text = overridePrompt;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _isAsking = true;
      _askError = null;
      _askNeedsSetup = false;
    });

    try {
      final result = await ref.read(geminiAssistantRepositoryProvider).askChat(
            circleId: widget.circle.id,
            roomTitle: widget.roomTitle,
            prompt: prompt,
            messages: _transcript,
          );
      if (!mounted) return;
      setState(() {
        _askResult = result;
        _isAsking = false;
      });
    } on GeminiAssistantException catch (e) {
      if (!mounted) return;
      setState(() {
        _isAsking = false;
        _askError = e.message;
        _askNeedsSetup = e.isNotConfigured;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isAsking = false;
        _askError = e.toString();
      });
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
        initialChildSize: 0.72,
        minChildSize: 0.45,
        maxChildSize: 0.92,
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
                          'Gemini Family Assistant',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'Using ${_transcript.length} recent messages in ${widget.roomTitle}',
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
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: SizedBox(
                width: double.infinity,
                child: SegmentedButton<_AssistantTab>(
                  segments: const [
                    ButtonSegment(
                      value: _AssistantTab.catchUp,
                      icon: Icon(Icons.summarize_outlined),
                      label: Text('Catch Up'),
                    ),
                    ButtonSegment(
                      value: _AssistantTab.ask,
                      icon: Icon(Icons.chat_outlined),
                      label: Text('Ask & Draft'),
                    ),
                  ],
                  selected: {_activeTab},
                  onSelectionChanged: (selection) {
                    setState(() => _activeTab = selection.first);
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
            const Divider(height: 1),
            Expanded(
              child: _activeTab == _AssistantTab.catchUp
                  ? _buildCatchUpView(scrollController, theme, scheme)
                  : _buildAskView(scrollController, theme, scheme),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCatchUpView(
    ScrollController scrollController,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    if (_isLoadingSummary) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                'Summarizing conversation with Gemini...',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_summaryError != null) {
      return ListView(
        controller: scrollController,
        padding: const EdgeInsets.all(20),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        _summaryNeedsSetup
                            ? Icons.settings_suggest_outlined
                            : Icons.error_outline_rounded,
                        color: scheme.error,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _summaryNeedsSetup
                              ? 'Gemini Setup Required'
                              : 'Could not summarize chat',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(_summaryError!),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _runCatchUp,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Try Again'),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    final result = _catchUpResult;
    if (result == null) return const SizedBox.shrink();

    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.auto_awesome_rounded,
                        size: 18, color: scheme.primary),
                    const SizedBox(width: 6),
                    Text(
                      'Summary',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Refresh summary',
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      onPressed: _runCatchUp,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  result.summary,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
                ),
              ],
            ),
          ),
        ),
        if (result.highlights.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            'Key Highlights',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < result.highlights.length; i++) ...[
                    if (i > 0) const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '• ',
                          style: TextStyle(
                            color: scheme.primary,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            result.highlights[i],
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
        if (result.suggestedListItems.isNotEmpty) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Add to Shared Lists',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (result.suggestedListItems.length - _addedItemIndices.length >
                  1)
                TextButton.icon(
                  onPressed: _isAddingAll
                      ? null
                      : () =>
                          _addAllSuggestedItems(result.suggestedListItems),
                  icon: _isAddingAll
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.playlist_add_check_rounded, size: 18),
                  label: const Text('Add All'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          ...result.suggestedListItems.asMap().entries.map((entry) {
            final idx = entry.key;
            final item = entry.value;
            final targetList = _resolvedListName(item);
            final added = _addedItemIndices.contains(idx);
            final adding = _addingItemIndices.contains(idx);
            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                dense: true,
                title: Text(
                  item.label,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text('List: $targetList'),
                trailing: added
                    ? FilledButton.tonalIcon(
                        onPressed: null,
                        icon: const Icon(Icons.check_rounded, size: 18),
                        label: const Text('Added'),
                      )
                    : FilledButton.tonal(
                        onPressed:
                            adding ? null : () => _addSuggestedItem(idx, item),
                        child: adding
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Text('Add'),
                      ),
              ),
            );
          }),
        ],
        if (result.suggestedPin != null) ...[
          const SizedBox(height: 16),
          Text(
            'Suggested Board Pin',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            color: scheme.primaryContainer.withValues(alpha: 0.45),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Chip(
                        label: Text(result.suggestedPin!.category),
                        visualDensity: VisualDensity.compact,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          result.suggestedPin!.title,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(result.suggestedPin!.body),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.icon(
                      onPressed: _isPinning || _hasPinned
                          ? null
                          : () => _pinSuggestedNote(result.suggestedPin!),
                      icon: Icon(
                        _hasPinned
                            ? Icons.check_rounded
                            : Icons.push_pin_outlined,
                        size: 18,
                      ),
                      label: Text(_hasPinned ? 'Pinned to Board' : 'Pin Info'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildAskView(
    ScrollController scrollController,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _quickPrompts
              .map(
                (q) => ActionChip(
                  label: Text(q),
                  onPressed: _isAsking ? null : () => _askQuestion(q),
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: _questionController,
                minLines: 1,
                maxLines: 3,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _askQuestion(),
                decoration: const InputDecoration(
                  hintText: 'Ask about this chat or draft a reply...',
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              tooltip: 'Ask Gemini',
              onPressed: _isAsking ? null : () => _askQuestion(),
              icon: _isAsking
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: scheme.onPrimary,
                      ),
                    )
                  : const Icon(Icons.send_rounded),
            ),
          ],
        ),
        if (_askError != null) ...[
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_askNeedsSetup) ...[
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
                    _askError!,
                    style: _askNeedsSetup
                        ? null
                        : TextStyle(color: scheme.error),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (_askResult != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Answer',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    _askResult!.answer,
                    style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
                  ),
                ],
              ),
            ),
          ),
          if (_askResult!.suggestedReply.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              color: scheme.primaryContainer.withValues(alpha: 0.45),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Suggested Reply',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(_askResult!.suggestedReply),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton.icon(
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: _askResult!.suggestedReply),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Copied reply draft'),
                              ),
                            );
                          },
                          icon: const Icon(Icons.copy_rounded, size: 18),
                          label: const Text('Copy'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          onPressed: () {
                            final draft = _askResult!.suggestedReply;
                            Navigator.of(context).pop();
                            widget.onUseReply(draft);
                          },
                          icon: const Icon(Icons.edit_note_rounded, size: 18),
                          label: const Text('Use in Reply'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }
}
