import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../features/board/domain/pinned_note.dart';
import '../../features/chats/domain/chat_message.dart';
import '../../features/chats/domain/message_reaction.dart';
import '../../features/circle/data/circle_repository.dart';
import '../../features/circle/domain/circle.dart';
import '../../features/lists/domain/list_item.dart';

final localCacheServiceProvider = Provider<LocalCacheService>((ref) {
  return LocalCacheService(Hive.box<dynamic>(LocalCacheService.boxName));
});

/// Lightweight JSON-based local cache backed by Hive for offline-first reads.
class LocalCacheService {
  LocalCacheService(this._box);

  static const String boxName = 'family_hub_cache';
  static const int maxCachedMessagesPerCircle = 200;
  static const String _activeCircleKey = 'active_circle_id';
  static const String _themeModeKey = 'theme_mode';
  static const String _registeredPhonesKey = 'registered_phones';
  static const String _appLockEnabledKey = 'security_app_lock_enabled';
  static const String _screenPrivacyEnabledKey =
      'security_screen_privacy_enabled';

  final Box<dynamic> _box;

  ThemeMode getThemeMode() {
    final raw = _box.get(_themeModeKey);
    switch (raw) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    await _box.put(_themeModeKey, mode.name);
  }

  bool getAppLockEnabled() => _box.get(_appLockEnabledKey) == true;

  Future<void> setAppLockEnabled(bool enabled) async {
    await _box.put(_appLockEnabledKey, enabled);
  }

  bool getScreenPrivacyEnabled() =>
      _box.get(_screenPrivacyEnabledKey) == true;

  Future<void> setScreenPrivacyEnabled(bool enabled) async {
    await _box.put(_screenPrivacyEnabledKey, enabled);
  }

  String? getActiveCircleId() {
    final value = _box.get(_activeCircleKey);
    return value is String && value.isNotEmpty ? value : null;
  }

  Future<void> setActiveCircleId(String? circleId) async {
    if (circleId == null || circleId.isEmpty) {
      await _box.delete(_activeCircleKey);
    } else {
      await _box.put(_activeCircleKey, circleId);
    }
  }

  String _messagesKey(String circleId) => 'messages_$circleId';
  String _reactionsKey(String circleId) => 'reactions_$circleId';
  String _listItemsKey(String circleId) => 'list_items_$circleId';
  String _pinnedNotesKey(String circleId) => 'pinned_notes_$circleId';
  String _membersKey(String circleId) => 'circle_members_$circleId';

  List<MessageReaction> getReactions(String circleId) {
    return _readList(_reactionsKey(circleId), MessageReaction.fromJson);
  }

  Future<void> saveReactions(
    String circleId,
    List<MessageReaction> reactions,
  ) async {
    await _writeList(
      _reactionsKey(circleId),
      reactions.map((r) => r.toJson()).toList(),
    );
  }

  List<ChatMessage> getMessages(String circleId) {
    return _readList(_messagesKey(circleId), ChatMessage.fromJson);
  }

  Future<void> saveMessages(
    String circleId,
    List<ChatMessage> messages,
  ) async {
    final trimmed = messages.length > maxCachedMessagesPerCircle
        ? messages.sublist(messages.length - maxCachedMessagesPerCircle)
        : messages;
    await _writeList(
      _messagesKey(circleId),
      trimmed.map((m) => m.toJson()).toList(),
    );
  }

  List<ListItem> getListItems(String circleId) {
    return _readList(_listItemsKey(circleId), ListItem.fromJson);
  }

  Future<void> saveListItems(String circleId, List<ListItem> items) async {
    await _writeList(
      _listItemsKey(circleId),
      items.map((i) => i.toJson()).toList(),
    );
  }

  List<PinnedNote> getPinnedNotes(String circleId) {
    return _readList(_pinnedNotesKey(circleId), PinnedNote.fromJson);
  }

  Future<void> savePinnedNotes(String circleId, List<PinnedNote> notes) async {
    await _writeList(
      _pinnedNotesKey(circleId),
      notes.map((n) => n.toJson()).toList(),
    );
  }

  List<CircleMember> getCircleMembers(String circleId) {
    return _readList(_membersKey(circleId), CircleMember.fromJson);
  }

  Future<void> saveCircleMembers(
    String circleId,
    List<CircleMember> members,
  ) async {
    await _writeList(
      _membersKey(circleId),
      members.map((m) => m.toJson()).toList(),
    );
  }

  List<RegisteredPhoneUser> getRegisteredPhones() {
    return _readList(_registeredPhonesKey, RegisteredPhoneUser.fromJson);
  }

  Future<void> saveRegisteredPhones(List<RegisteredPhoneUser> users) async {
    await _writeList(
      _registeredPhonesKey,
      users.map((u) => u.toJson()).toList(),
    );
  }

  Future<void> clearAll() async {
    final savedTheme = _box.get(_themeModeKey);
    final savedAppLock = _box.get(_appLockEnabledKey);
    final savedScreenPrivacy = _box.get(_screenPrivacyEnabledKey);
    await _box.clear();
    if (savedTheme != null) {
      await _box.put(_themeModeKey, savedTheme);
    }
    if (savedAppLock != null) {
      await _box.put(_appLockEnabledKey, savedAppLock);
    }
    if (savedScreenPrivacy != null) {
      await _box.put(_screenPrivacyEnabledKey, savedScreenPrivacy);
    }
  }

  List<T> _readList<T>(
    String key,
    T Function(Map<String, dynamic> json) fromJson,
  ) {
    final raw = _box.get(key);
    if (raw is! String || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(fromJson)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _writeList(
    String key,
    List<Map<String, dynamic>> items,
  ) async {
    await _box.put(key, jsonEncode(items));
  }
}
