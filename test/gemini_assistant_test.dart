import 'package:flutter_test/flutter_test.dart';

import 'package:family_hub/features/ai/data/gemini_assistant_repository.dart';
import 'package:family_hub/features/auth/domain/profile.dart';
import 'package:family_hub/features/chats/domain/chat_message.dart';
import 'package:family_hub/features/circle/domain/circle.dart';

void main() {
  group('GeminiAssistantRepository.buildTranscript', () {
    final memberMap = {
      'u1': CircleMember(
        circleId: 'c1',
        userId: 'u1',
        role: 'admin',
        joinedAt: DateTime(2026, 1, 1),
        profile: const Profile(
          id: 'u1',
          displayName: 'Alex',
        ),
      ),
      'u2': CircleMember(
        circleId: 'c1',
        userId: 'u2',
        role: 'member',
        joinedAt: DateTime(2026, 1, 1),
        profile: const Profile(
          id: 'u2',
          displayName: 'Sam',
        ),
      ),
    };

    test('filters undecrypted placeholders and labels attachments', () {
      final messages = [
        ChatMessage(
          id: 'm1',
          circleId: 'c1',
          senderId: 'u1',
          content: '🔒 Encrypted message',
          isRead: true,
          createdAt: DateTime(2026, 12, 1, 10, 0),
        ),
        ChatMessage(
          id: 'm2',
          circleId: 'c1',
          senderId: 'u2',
          content: 'Please pick up milk and eggs',
          isRead: true,
          createdAt: DateTime(2026, 12, 1, 10, 5),
        ),
        ChatMessage(
          id: 'm3',
          circleId: 'c1',
          senderId: 'u1',
          content: '',
          attachmentType: 'image',
          isRead: true,
          createdAt: DateTime(2026, 12, 1, 10, 6),
        ),
        ChatMessage(
          id: 'm4',
          circleId: 'c1',
          senderId: 'u2',
          content: '',
          attachmentType: 'file',
          attachmentMeta: const {'file_name': 'electric_bill.pdf'},
          isRead: true,
          createdAt: DateTime(2026, 12, 1, 10, 7),
        ),
      ];

      final transcript = GeminiAssistantRepository.buildTranscript(
        messages,
        memberMap: memberMap,
        currentUserId: 'u1',
      );

      expect(transcript, hasLength(3));
      expect(transcript[0].sender, 'Sam');
      expect(transcript[0].text, 'Please pick up milk and eggs');
      expect(transcript[1].sender, 'Alex (Me)');
      expect(transcript[1].text, '[Shared a photo]');
      expect(transcript[2].text, '[Shared file: electric_bill.pdf]');
    });

    test('caps transcript at maxTranscriptMessages', () {
      final many = List.generate(
        80,
        (i) => ChatMessage(
          id: 'm$i',
          circleId: 'c1',
          senderId: 'u1',
          content: 'Message $i',
          isRead: true,
          createdAt: DateTime(2026, 12, 1, 10, 0).add(Duration(minutes: i)),
        ),
      );

      final transcript = GeminiAssistantRepository.buildTranscript(
        many,
        memberMap: memberMap,
        currentUserId: 'u1',
      );

      expect(
        transcript.length,
        GeminiAssistantRepository.maxTranscriptMessages,
      );
      expect(transcript.first.text, 'Message 20');
      expect(transcript.last.text, 'Message 79');
    });
  });

  group('Gemini response models', () {
    test('ChatCatchUpResult parses summary, items, and valid pin', () {
      final result = ChatCatchUpResult.fromMap({
        'summary': 'Family planned dinner and shared Wi-Fi details.',
        'highlights': ['Tacos at 7 PM', 'Guest Wi-Fi updated'],
        'suggested_list_items': [
          {'label': 'Tortillas', 'list_name': 'Groceries'},
          {'label': '  ', 'list_name': 'To-Dos'},
        ],
        'suggested_pin': {
          'should_pin': true,
          'title': 'Guest Wi-Fi',
          'category': 'Wi-Fi',
          'body': 'Network: HomeGuest / Pass: 123456',
        },
      });

      expect(result.summary, 'Family planned dinner and shared Wi-Fi details.');
      expect(result.highlights, ['Tacos at 7 PM', 'Guest Wi-Fi updated']);
      expect(result.suggestedListItems, hasLength(1));
      expect(result.suggestedListItems.first.label, 'Tortillas');
      expect(result.suggestedListItems.first.listName, 'Groceries');
      expect(result.suggestedPin, isNotNull);
      expect(result.suggestedPin!.category, 'Wi-Fi');
    });

    test('SuggestedPinNote normalizes unknown category and ignores should_pin=false', () {
      expect(
        SuggestedPinNote.fromMap({
          'should_pin': false,
          'title': 'Test',
          'category': 'General',
          'body': 'Body',
        }),
        isNull,
      );

      final normalized = SuggestedPinNote.fromMap({
        'should_pin': true,
        'title': 'Dentist',
        'category': 'Health',
        'body': 'Friday at 3 PM',
      });
      expect(normalized, isNotNull);
      expect(normalized!.category, 'General');
    });

    test('SmartListResult and AskChatResult parse cleanly', () {
      final listResult = SmartListResult.fromMap({
        'list_title': 'Taco Night',
        'items': ['Corn tortillas', 'Avocados', ''],
      });
      expect(listResult.listTitle, 'Taco Night');
      expect(listResult.items, ['Corn tortillas', 'Avocados']);

      final askResult = AskChatResult.fromMap({
        'answer': 'Dinner is at 7 PM.',
        'suggested_reply': 'Sounds great, see everyone at 7!',
      });
      expect(askResult.answer, 'Dinner is at 7 PM.');
      expect(askResult.suggestedReply, 'Sounds great, see everyone at 7!');
    });
  });

  group('GeminiAssistantRepository helpers', () {
    test('normalizeListName matches existing lists case-insensitively', () {
      expect(
        GeminiAssistantRepository.normalizeListName(
          'groceries',
          availableLists: ['Groceries', 'To-Dos', 'Road Trip'],
        ),
        'Groceries',
      );
      expect(
        GeminiAssistantRepository.normalizeListName(
          'to-do',
          availableLists: ['Groceries', 'To-Dos'],
        ),
        'To-Dos',
      );
      expect(
        GeminiAssistantRepository.normalizeListName(
          'road trip',
          availableLists: ['Groceries', 'To-Dos', 'Road Trip'],
        ),
        'Road Trip',
      );
      expect(
        GeminiAssistantRepository.normalizeListName(
          'Pharmacy',
          availableLists: ['Groceries', 'To-Dos'],
        ),
        'Pharmacy',
      );
      expect(
        GeminiAssistantRepository.normalizeListName(
          '  ',
          availableLists: ['Groceries', 'To-Dos'],
        ),
        'To-Dos',
      );
    });

    test('parseErrorDetails parses Map and JSON string error payloads', () {
      final fromMap = GeminiAssistantRepository.parseErrorDetails({
        'code': 'GEMINI_NOT_CONFIGURED',
        'error': 'Missing API key',
      });
      expect(fromMap.code, 'GEMINI_NOT_CONFIGURED');
      expect(fromMap.error, 'Missing API key');

      final fromJsonString = GeminiAssistantRepository.parseErrorDetails(
        '{"code":"UNAUTHORIZED","message":"Invalid JWT"}',
      );
      expect(fromJsonString.code, 'UNAUTHORIZED');
      expect(fromJsonString.error, 'Invalid JWT');

      final fromPlainText =
          GeminiAssistantRepository.parseErrorDetails('not json');
      expect(fromPlainText.error, isNull);
      expect(fromPlainText.code, isNull);
    });
  });
}
