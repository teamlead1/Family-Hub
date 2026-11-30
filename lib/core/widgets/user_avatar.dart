import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import 'avatar_viewer.dart';
import 'funny_avatars.dart';

/// Displays a user's uploaded profile photo (`http/https`), a chosen funny
/// avatar (`preset:<id>`), or a deterministic funny avatar fallback.
class UserAvatar extends StatelessWidget {
  const UserAvatar({
    super.key,
    required this.displayName,
    this.avatarUrl,
    this.seed,
    this.radius = 20,
    this.enableViewer = true,
    this.showOnlineIndicator = false,
    this.isOnline = false,
    this.onTap,
  });

  final String displayName;
  final String? avatarUrl;
  final String? seed;
  final double radius;
  final bool enableViewer;
  final bool showOnlineIndicator;
  final bool isOnline;
  final VoidCallback? onTap;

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

  /// Returns a deterministic, harmonious accent color for a member's name.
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

  @override
  Widget build(BuildContext context) {
    final url = avatarUrl?.trim() ?? '';
    final theme = Theme.of(context);
    final seedKey =
        (seed != null && seed!.trim().isNotEmpty) ? seed! : displayName;

    final preset = FunnyAvatars.fromStorageValue(url);
    final fallbackPreset = FunnyAvatars.forUser(seedKey);
    final isNetworkUrl =
        url.startsWith('http://') || url.startsWith('https://');

    Widget avatar;
    if (preset != null) {
      avatar = _buildFunnyBadge(preset, theme.brightness);
    } else if (!isNetworkUrl) {
      avatar = _buildFunnyBadge(fallbackPreset, theme.brightness);
    } else {
      final cachePx = (radius * 2 * 3).round();
      avatar = CircleAvatar(
        radius: radius,
        backgroundColor: fallbackPreset.backgroundFor(theme.brightness),
        child: ClipOval(
          child: CachedNetworkImage(
            imageUrl: url,
            width: radius * 2,
            height: radius * 2,
            memCacheWidth: cachePx,
            memCacheHeight: cachePx,
            fit: BoxFit.cover,
            placeholder: (_, _) => _buildEmojiText(fallbackPreset),
            errorWidget: (_, _, _) => _buildEmojiText(fallbackPreset),
          ),
        ),
      );
    }

    Widget badgedAvatar = avatar;
    if (showOnlineIndicator && isOnline) {
      final dotSize = (radius * 0.56).clamp(9.0, 14.0);
      badgedAvatar = Stack(
        clipBehavior: Clip.none,
        children: [
          avatar,
          Positioned(
            right: -1,
            bottom: -1,
            child: Container(
              width: dotSize,
              height: dotSize,
              decoration: BoxDecoration(
                color: const Color(0xFF22C55E),
                shape: BoxShape.circle,
                border: Border.all(
                  color: theme.colorScheme.surface,
                  width: 2,
                ),
              ),
            ),
          ),
        ],
      );
    }

    if (onTap != null) {
      return GestureDetector(onTap: onTap, child: badgedAvatar);
    }

    if (!enableViewer) {
      return badgedAvatar;
    }

    return GestureDetector(
      onTap: () => showAvatarViewer(
        context,
        displayName: displayName,
        avatarUrl: avatarUrl,
        seed: seed,
      ),
      child: badgedAvatar,
    );
  }

  Widget _buildFunnyBadge(FunnyAvatarPreset preset, Brightness brightness) {
    return CircleAvatar(
      radius: radius,
      backgroundColor: preset.backgroundFor(brightness),
      child: _buildEmojiText(preset),
    );
  }

  Widget _buildEmojiText(FunnyAvatarPreset preset) {
    return Center(
      child: Text(
        preset.emoji,
        style: TextStyle(fontSize: radius * 1.08, height: 1.0),
      ),
    );
  }
}
