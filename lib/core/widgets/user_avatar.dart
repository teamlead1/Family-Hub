import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// Displays a user's profile photo when [avatarUrl] is present,
/// falling back to a deterministic, color-coded Material 3 initials badge.
class UserAvatar extends StatelessWidget {
  const UserAvatar({
    super.key,
    required this.displayName,
    this.avatarUrl,
    this.seed,
    this.radius = 20,
  });

  final String displayName;
  final String? avatarUrl;
  final String? seed;
  final double radius;

  static const List<Color> _lightPalette = [
    Color(0xFF0F766E), // Teal
    Color(0xFF1D4ED8), // Cobalt
    Color(0xFF7C3AED), // Violet
    Color(0xFFBE185D), // Rose
    Color(0xFFB45309), // Amber
    Color(0xFF047857), // Emerald
    Color(0xFF0369A1), // Sky
    Color(0xFF9333EA), // Purple
  ];

  static const List<Color> _darkPalette = [
    Color(0xFF5EEAD4), // Teal
    Color(0xFF93C5FD), // Cobalt
    Color(0xFFC4B5FD), // Violet
    Color(0xFFF9A8D4), // Rose
    Color(0xFFFCD34D), // Amber
    Color(0xFF6EE7B7), // Emerald
    Color(0xFF7DD3FC), // Sky
    Color(0xFFD8B4FE), // Purple
  ];

  /// Returns a deterministic, harmonious accent color for a member.
  static Color accentColorFor(String key, Brightness brightness) {
    final normalized = key.trim();
    var hash = 0;
    for (final unit in normalized.codeUnits) {
      hash = (hash * 31 + unit) & 0x7FFFFFFF;
    }
    final palette =
        brightness == Brightness.dark ? _darkPalette : _lightPalette;
    return palette[hash % palette.length];
  }

  String get _initial {
    final trimmed = displayName.trim();
    if (trimmed.isEmpty) return '?';
    return trimmed.characters.first.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final url = avatarUrl?.trim() ?? '';
    final theme = Theme.of(context);
    final accent = accentColorFor(
      (seed != null && seed!.trim().isNotEmpty) ? seed! : displayName,
      theme.brightness,
    );
    final bgColor = accent.withValues(
      alpha: theme.brightness == Brightness.dark ? 0.22 : 0.16,
    );

    if (url.isEmpty) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: bgColor,
        foregroundColor: accent,
        child: Text(
          _initial,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: radius * 0.85,
          ),
        ),
      );
    }

    return CircleAvatar(
      radius: radius,
      backgroundColor: bgColor,
      child: ClipOval(
        child: CachedNetworkImage(
          imageUrl: url,
          width: radius * 2,
          height: radius * 2,
          fit: BoxFit.cover,
          placeholder: (_, _) => Center(
            child: Text(
              _initial,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: radius * 0.85,
                color: accent,
              ),
            ),
          ),
          errorWidget: (_, _, _) => Center(
            child: Text(
              _initial,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: radius * 0.85,
                color: accent,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
