import 'package:flutter/material.dart';

/// Preset funny avatar definition for members without an uploaded photo.
class FunnyAvatarPreset {
  const FunnyAvatarPreset({
    required this.id,
    required this.emoji,
    required this.label,
    required this.lightBg,
    required this.darkBg,
  });

  final String id;
  final String emoji;
  final String label;
  final Color lightBg;
  final Color darkBg;

  String get storageValue => 'preset:$id';

  Color backgroundFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkBg : lightBg;
}

/// Catalog of 16 playful, family-friendly avatar presets.
class FunnyAvatars {
  const FunnyAvatars._();

  static const String prefix = 'preset:';

  static const List<FunnyAvatarPreset> all = [
    FunnyAvatarPreset(
      id: 'cool',
      emoji: '😎',
      label: 'Cool',
      lightBg: Color(0xFFCCFBF1),
      darkBg: Color(0xFF134E4A),
    ),
    FunnyAvatarPreset(
      id: 'fox',
      emoji: '🦊',
      label: 'Fox',
      lightBg: Color(0xFFFFEDD5),
      darkBg: Color(0xFF7C2D12),
    ),
    FunnyAvatarPreset(
      id: 'panda',
      emoji: '🐼',
      label: 'Panda',
      lightBg: Color(0xFFE2E8F0),
      darkBg: Color(0xFF334155),
    ),
    FunnyAvatarPreset(
      id: 'robot',
      emoji: '🤖',
      label: 'Bot',
      lightBg: Color(0xFFDBEAFE),
      darkBg: Color(0xFF1E3A8A),
    ),
    FunnyAvatarPreset(
      id: 'alien',
      emoji: '👽',
      label: 'Alien',
      lightBg: Color(0xFFDCFCE7),
      darkBg: Color(0xFF14532D),
    ),
    FunnyAvatarPreset(
      id: 'lion',
      emoji: '🦁',
      label: 'Lion',
      lightBg: Color(0xFFFEF3C7),
      darkBg: Color(0xFF78350F),
    ),
    FunnyAvatarPreset(
      id: 'frog',
      emoji: '🐸',
      label: 'Frog',
      lightBg: Color(0xFFD1FAE5),
      darkBg: Color(0xFF065F46),
    ),
    FunnyAvatarPreset(
      id: 'unicorn',
      emoji: '🦄',
      label: 'Unicorn',
      lightBg: Color(0xFFF3E8FF),
      darkBg: Color(0xFF581C87),
    ),
    FunnyAvatarPreset(
      id: 'octopus',
      emoji: '🐙',
      label: 'Octo',
      lightBg: Color(0xFFFCE7F3),
      darkBg: Color(0xFF831843),
    ),
    FunnyAvatarPreset(
      id: 'cowboy',
      emoji: '🤠',
      label: 'Cowboy',
      lightBg: Color(0xFFFEF9C3),
      darkBg: Color(0xFF713F12),
    ),
    FunnyAvatarPreset(
      id: 'disguise',
      emoji: '🥸',
      label: 'Incognito',
      lightBg: Color(0xFFE0E7FF),
      darkBg: Color(0xFF312E81),
    ),
    FunnyAvatarPreset(
      id: 'penguin',
      emoji: '🐧',
      label: 'Penguin',
      lightBg: Color(0xFFE0F2FE),
      darkBg: Color(0xFF0C4A6E),
    ),
    FunnyAvatarPreset(
      id: 'cat',
      emoji: '🐱',
      label: 'Cat',
      lightBg: Color(0xFFFFE4E6),
      darkBg: Color(0xFF881337),
    ),
    FunnyAvatarPreset(
      id: 'dog',
      emoji: '🐶',
      label: 'Dog',
      lightBg: Color(0xFFF5F5F4),
      darkBg: Color(0xFF44403C),
    ),
    FunnyAvatarPreset(
      id: 'dino',
      emoji: '🦖',
      label: 'Dino',
      lightBg: Color(0xFFECFCCB),
      darkBg: Color(0xFF365314),
    ),
    FunnyAvatarPreset(
      id: 'wizard',
      emoji: '🧙‍♂️',
      label: 'Wizard',
      lightBg: Color(0xFFEDE9FE),
      darkBg: Color(0xFF4C1D95),
    ),
  ];

  /// Deterministically picks a funny avatar preset for [userId].
  static FunnyAvatarPreset forUser(String userId) {
    final normalized = userId.trim();
    if (normalized.isEmpty) return all.first;
    var hash = 0;
    for (final unit in normalized.codeUnits) {
      hash = (hash * 31 + unit) & 0x7FFFFFFF;
    }
    return all[hash % all.length];
  }

  /// Parses a `preset:<id>` string from `profiles.avatar_url`.
  static FunnyAvatarPreset? fromStorageValue(String? avatarUrl) {
    final trimmed = avatarUrl?.trim() ?? '';
    if (!trimmed.startsWith(prefix)) return null;
    final id = trimmed.substring(prefix.length);
    for (final preset in all) {
      if (preset.id == id) return preset;
    }
    return null;
  }
}
