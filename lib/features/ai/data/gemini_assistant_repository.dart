import 'dart:async';
import 'dart:convert';

import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/network/connectivity_providers.dart';
import '../../../core/supabase/realtime_session_sync.dart';
import '../../chats/domain/chat_message.dart';
import '../../circle/domain/circle.dart';

/// Lightweight transcript item sent to the `gemini-assistant` Edge Function
/// after client-side E2EE decryption.
class TranscriptEntry {
  const TranscriptEntry({
    required this.sender,
    required this.timestamp,
    required this.text,
  });

  final String sender;
  final String timestamp;
  final String text;

  Map<String, dynamic> toJson() => {
        'sender': sender,
        'timestamp': timestamp,
        'text': text,
      };
}

/// Suggested checklist item extracted from chat by Gemini.
class SuggestedListItem {
  const SuggestedListItem({
    required this.label,
    required this.listName,
  });

  final String label;
  final String listName;

  factory SuggestedListItem.fromMap(Map<String, dynamic> map) {
    return SuggestedListItem(
      label: (map['label'] as String? ?? '').trim(),
      listName: (map['list_name'] as String? ?? 'To-Dos').trim().isEmpty
          ? 'To-Dos'
          : (map['list_name'] as String).trim(),
    );
  }
}

/// Optional durable reference note suggested by Gemini for the Board tab.
class SuggestedPinNote {
  const SuggestedPinNote({
    required this.title,
    required this.category,
    required this.body,
  });

  final String title;
  final String category;
  final String body;

  static const Set<String> allowedCategories = {
    'Wi-Fi',
    'Bills',
    'Emergency',
    'General',
  };

  static SuggestedPinNote? fromMap(Map<String, dynamic>? map) {
    if (map == null || map['should_pin'] != true) return null;
    final title = (map['title'] as String? ?? '').trim();
    final body = (map['body'] as String? ?? '').trim();
    if (title.isEmpty || body.isEmpty) return null;
    final rawCategory = (map['category'] as String? ?? 'General').trim();
    final category =
        allowedCategories.contains(rawCategory) ? rawCategory : 'General';
    return SuggestedPinNote(
      title: title,
      category: category,
      body: body,
    );
  }
}

/// Structured result of summarizing recent decrypted chat messages.
class ChatCatchUpResult {
  const ChatCatchUpResult({
    required this.summary,
    required this.highlights,
    required this.suggestedListItems,
    this.suggestedPin,
    this.model = 'gemini-4-hydrogen',
  });

  final String summary;
  final List<String> highlights;
  final List<SuggestedListItem> suggestedListItems;
  final SuggestedPinNote? suggestedPin;
  final String model;

  factory ChatCatchUpResult.fromMap(
    Map<String, dynamic> data, {
    String model = 'gemini-4-hydrogen',
  }) {
    final rawHighlights = data['highlights'];
    final highlights = rawHighlights is List
        ? rawHighlights
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList(growable: false)
        : const <String>[];

    final rawItems = data['suggested_list_items'];
    final listItems = rawItems is List
        ? rawItems
            .whereType<Map>()
            .map((m) => SuggestedListItem.fromMap(Map<String, dynamic>.from(m)))
            .where((item) => item.label.isNotEmpty)
            .toList(growable: false)
        : const <SuggestedListItem>[];

    final rawPin = data['suggested_pin'];
    final pin = rawPin is Map
        ? SuggestedPinNote.fromMap(Map<String, dynamic>.from(rawPin))
        : null;

    return ChatCatchUpResult(
      summary: (data['summary'] as String? ?? '').trim(),
      highlights: highlights,
      suggestedListItems: listItems,
      suggestedPin: pin,
      model: model,
    );
  }
}

/// Structured result of generating checklist items from a natural-language prompt.
class SmartListResult {
  const SmartListResult({
    required this.listTitle,
    required this.items,
    this.model = 'gemini-4-hydrogen',
  });

  final String listTitle;
  final List<String> items;
  final String model;

  factory SmartListResult.fromMap(
    Map<String, dynamic> data, {
    String model = 'gemini-4-hydrogen',
  }) {
    final rawItems = data['items'];
    final items = rawItems is List
        ? rawItems
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList(growable: false)
        : const <String>[];

    return SmartListResult(
      listTitle: (data['list_title'] as String? ?? '').trim(),
      items: items,
      model: model,
    );
  }
}

/// Structured result of asking Gemini a question about the chat.
class AskChatResult {
  const AskChatResult({
    required this.answer,
    required this.suggestedReply,
    this.model = 'gemini-4-hydrogen',
  });

  final String answer;
  final String suggestedReply;
  final String model;

  factory AskChatResult.fromMap(
    Map<String, dynamic> data, {
    String model = 'gemini-4-hydrogen',
  }) {
    return AskChatResult(
      answer: (data['answer'] as String? ?? '').trim(),
      suggestedReply: (data['suggested_reply'] as String? ?? '').trim(),
      model: model,
    );
  }
}

/// Domain exception thrown when calling the Gemini Edge Function fails.
class GeminiAssistantException implements Exception {
  const GeminiAssistantException(
    this.message, {
    this.isNotConfigured = false,
  });

  final String message;
  final bool isNotConfigured;

  @override
  String toString() => message;
}

/// Client for the `gemini-assistant` Supabase Edge Function powered by Gemini.
class GeminiAssistantRepository {
  GeminiAssistantRepository(this._client);

  static const String _functionName = 'gemini-assistant';
  static const String _lockedFallbackText = '🔒 Encrypted message';
  static const int maxTranscriptMessages = 60;
  static const Duration _requestTimeout = Duration(seconds: 45);

  final SupabaseClient _client;

  /// Matches a Gemini-suggested [rawListName] case-insensitively against
  /// [availableLists] (including common `Groceries` / `To-Dos` variants) so
  /// tapping Add does not create near-duplicate checklist tabs.
  static String normalizeListName(
    String rawListName, {
    Iterable<String> availableLists = const ['Groceries', 'To-Dos'],
  }) {
    final trimmed = rawListName.trim();
    if (trimmed.isEmpty) return 'To-Dos';

    final lower = trimmed.toLowerCase();
    for (final existing in availableLists) {
      if (existing.trim().toLowerCase() == lower) {
        return existing.trim();
      }
    }

    final compact = lower.replaceAll(RegExp(r'[\s_-]+'), '');
    for (final existing in availableLists) {
      final existingCompact =
          existing.trim().toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');
      if (existingCompact == compact) {
        return existing.trim();
      }
      if ((compact == 'todo' || compact == 'todos') &&
          existingCompact == 'todos') {
        return existing.trim();
      }
      if ((compact == 'grocery' || compact == 'groceries') &&
          existingCompact == 'groceries') {
        return existing.trim();
      }
    }

    return trimmed;
  }

  /// Parses an error payload from [details] (which may be a Map or JSON String).
  static ({String? error, String? code}) parseErrorDetails(Object? details) {
    Map<String, dynamic>? map;
    if (details is Map<String, dynamic>) {
      map = details;
    } else if (details is Map) {
      map = Map<String, dynamic>.from(details);
    } else if (details is String && details.trim().startsWith('{')) {
      try {
        final decoded = jsonDecode(details);
        if (decoded is Map) {
          map = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    if (map == null) return (error: null, code: null);
    final err = map['error']?.toString().trim();
    final msg = map['message']?.toString().trim();
    return (
      error: (err != null && err.isNotEmpty)
          ? err
          : ((msg != null && msg.isNotEmpty) ? msg : null),
      code: map['code']?.toString().trim(),
    );
  }

  /// Converts decrypted [ChatMessage]s into concise [TranscriptEntry] items,
  /// filtering out undecryptable placeholders and empty payloads.
  static List<TranscriptEntry> buildTranscript(
    List<ChatMessage> messages, {
    required Map<String, CircleMember> memberMap,
    String? currentUserId,
  }) {
    final formatter = DateFormat('MMM d, h:mm a');
    final entries = <TranscriptEntry>[];

    final recent = messages.length > maxTranscriptMessages
        ? messages.sublist(messages.length - maxTranscriptMessages)
        : messages;

    for (final msg in recent) {
      final rawText = msg.content.trim();
      if (rawText == _lockedFallbackText) continue;

      String text = rawText;
      if (text.isEmpty) {
        switch (msg.attachmentType) {
          case 'image':
            text = '[Shared a photo]';
            break;
          case 'video':
            text = '[Shared a video]';
            break;
          case 'audio':
            text = '[Sent a voice note]';
            break;
          case 'file':
            final fileName =
                (msg.attachmentMeta?['file_name'] as String?)?.trim();
            text = fileName != null && fileName.isNotEmpty
                ? '[Shared file: $fileName]'
                : '[Shared a file]';
            break;
          case 'location':
            text = '[Shared a location]';
            break;
          case 'contact':
            text = '[Shared a contact]';
            break;
          default:
            continue;
        }
      }

      final member = memberMap[msg.senderId];
      final memberName = member?.profile.displayName.trim() ?? '';
      final sender = msg.senderId == currentUserId
          ? (memberName.isNotEmpty ? '$memberName (Me)' : 'Me')
          : (memberName.isNotEmpty ? memberName : 'Family Member');

      entries.add(
        TranscriptEntry(
          sender: sender,
          timestamp: formatter.format(msg.createdAt),
          text: text,
        ),
      );
    }

    return entries;
  }

  Future<ChatCatchUpResult> summarizeChat({
    required String circleId,
    required String circleName,
    required String roomTitle,
    required List<TranscriptEntry> messages,
    List<String> availableLists = const ['Groceries', 'To-Dos'],
  }) async {
    if (messages.isEmpty) {
      throw const GeminiAssistantException(
        'No readable messages available to summarize yet.',
      );
    }

    final envelope = await _invoke({
      'action': 'summarize_chat',
      'circleId': circleId,
      'circleName': circleName,
      'roomTitle': roomTitle,
      'availableLists': availableLists,
      'messages': messages.map((m) => m.toJson()).toList(growable: false),
    });

    final data = _extractDataMap(envelope);
    final model = envelope['model'] as String? ?? 'gemini-4-hydrogen';
    return ChatCatchUpResult.fromMap(data, model: model);
  }

  Future<SmartListResult> generateList({
    required String circleId,
    required String selectedList,
    required String prompt,
    List<String> existingItems = const [],
  }) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) {
      throw const GeminiAssistantException('Enter a request or paste text first.');
    }

    final cleanedExisting = existingItems
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .take(50)
        .toList(growable: false);

    final envelope = await _invoke({
      'action': 'generate_list',
      'circleId': circleId,
      'selectedList': selectedList,
      'prompt': trimmed,
      if (cleanedExisting.isNotEmpty) 'existingItems': cleanedExisting,
    });

    final data = _extractDataMap(envelope);
    final model = envelope['model'] as String? ?? 'gemini-4-hydrogen';
    return SmartListResult.fromMap(data, model: model);
  }

  Future<AskChatResult> askChat({
    required String circleId,
    required String roomTitle,
    required String prompt,
    required List<TranscriptEntry> messages,
  }) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) {
      throw const GeminiAssistantException('Enter a question first.');
    }

    final envelope = await _invoke({
      'action': 'ask_chat',
      'circleId': circleId,
      'roomTitle': roomTitle,
      'prompt': trimmed,
      'messages': messages.map((m) => m.toJson()).toList(growable: false),
    });

    final data = _extractDataMap(envelope);
    final model = envelope['model'] as String? ?? 'gemini-4-hydrogen';
    return AskChatResult.fromMap(data, model: model);
  }

  Future<Map<String, dynamic>> _invoke(Map<String, dynamic> body) async {
    final session = _client.auth.currentSession;
    if (session != null && isSessionExpiringSoon(session)) {
      await RealtimeSessionSync.refreshSessionAndSyncRealtime();
    }

    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final response = await _client.functions
            .invoke(
              _functionName,
              body: body,
            )
            .timeout(_requestTimeout);

        final raw = response.data;
        if (raw is Map<String, dynamic>) {
          if (raw['error'] != null) {
            throw GeminiAssistantException(
              raw['error'].toString(),
              isNotConfigured: raw['code'] == 'GEMINI_NOT_CONFIGURED',
            );
          }
          return raw;
        }
        if (raw is Map) {
          final mapped = Map<String, dynamic>.from(raw);
          if (mapped['error'] != null) {
            throw GeminiAssistantException(
              mapped['error'].toString(),
              isNotConfigured: mapped['code'] == 'GEMINI_NOT_CONFIGURED',
            );
          }
          return mapped;
        }
        if (raw is String && raw.trim().startsWith('{')) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            final mapped = Map<String, dynamic>.from(decoded);
            if (mapped['error'] != null) {
              throw GeminiAssistantException(
                mapped['error'].toString(),
                isNotConfigured: mapped['code'] == 'GEMINI_NOT_CONFIGURED',
              );
            }
            return mapped;
          }
        }

        throw const GeminiAssistantException(
          'Unexpected response format from Gemini assistant.',
        );
      } on FunctionException catch (e) {
        if (attempt == 0 && e.status == 401) {
          await RealtimeSessionSync.refreshSessionAndSyncRealtime(force: true);
          continue;
        }

        if (e is FunctionsFetchException ||
            isOfflineError(e.details ?? e)) {
          throw const GeminiAssistantException(
            "You're offline. Try again when connected.",
          );
        }

        final parsed = parseErrorDetails(e.details);
        if (parsed.error != null && parsed.error!.isNotEmpty) {
          throw GeminiAssistantException(
            parsed.error!,
            isNotConfigured:
                parsed.code == 'GEMINI_NOT_CONFIGURED' || e.status == 503,
          );
        }
        if (e.status == 404) {
          throw const GeminiAssistantException(
            'The gemini-assistant Edge Function is not deployed yet. See docs/GEMINI_SETUP.md.',
            isNotConfigured: true,
          );
        }
        if (e.status == 401) {
          throw const GeminiAssistantException(
            'Session expired. Please sign in again to use Gemini Assistant.',
          );
        }
        throw GeminiAssistantException(
          e.reasonPhrase ?? 'Gemini request failed (HTTP ${e.status}).',
          isNotConfigured: e.status == 503,
        );
      } on TimeoutException {
        throw const GeminiAssistantException(
          'Gemini took too long to respond. Please try again.',
        );
      } catch (e) {
        if (e is GeminiAssistantException) rethrow;
        if (isOfflineError(e)) {
          throw const GeminiAssistantException(
            "You're offline. Try again when connected.",
          );
        }
        rethrow;
      }
    }

    throw const GeminiAssistantException(
      'Session expired. Please sign in again to use Gemini Assistant.',
    );
  }

  Map<String, dynamic> _extractDataMap(Map<String, dynamic> envelope) {
    final data = envelope['data'];
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    throw const GeminiAssistantException(
      'Gemini assistant returned an empty payload.',
    );
  }
}
