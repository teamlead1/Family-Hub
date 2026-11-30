import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// Displays a circle's uploaded group photo (`http/https`) or a teal Material 3
/// fallback badge with a group icon.
class GroupAvatar extends StatelessWidget {
  const GroupAvatar({
    super.key,
    this.avatarUrl,
    this.radius = 22,
    this.borderRadius,
  });

  final String? avatarUrl;
  final double radius;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final url = avatarUrl?.trim() ?? '';
    final hasImage = url.startsWith('http://') || url.startsWith('https://');
    final size = radius * 2;
    final effectiveRadius = borderRadius ?? BorderRadius.circular(radius);

    Widget fallback() {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: scheme.primary,
          borderRadius: effectiveRadius,
        ),
        child: Icon(
          Icons.groups_rounded,
          color: scheme.onPrimary,
          size: radius * 1.08,
        ),
      );
    }

    if (!hasImage) {
      return fallback();
    }

    final cachePx = (size * 3).round();
    return ClipRRect(
      borderRadius: effectiveRadius,
      child: CachedNetworkImage(
        imageUrl: url,
        width: size,
        height: size,
        memCacheWidth: cachePx,
        memCacheHeight: cachePx,
        fit: BoxFit.cover,
        placeholder: (_, _) => fallback(),
        errorWidget: (_, _, _) => fallback(),
      ),
    );
  }
}
