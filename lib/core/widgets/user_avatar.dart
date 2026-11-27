import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// Displays a user's profile photo when [avatarUrl] is present,
/// falling back to a Material 3 initials avatar.
class UserAvatar extends StatelessWidget {
  const UserAvatar({
    super.key,
    required this.displayName,
    this.avatarUrl,
    this.radius = 20,
  });

  final String displayName;
  final String? avatarUrl;
  final double radius;

  String get _initial {
    final trimmed = displayName.trim();
    if (trimmed.isEmpty) return '?';
    return trimmed.characters.first.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final url = avatarUrl?.trim() ?? '';
    final theme = Theme.of(context);

    if (url.isEmpty) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: theme.colorScheme.primaryContainer,
        foregroundColor: theme.colorScheme.onPrimaryContainer,
        child: Text(
          _initial,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: radius * 0.85,
          ),
        ),
      );
    }

    return CircleAvatar(
      radius: radius,
      backgroundColor: theme.colorScheme.primaryContainer,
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
                fontWeight: FontWeight.w600,
                fontSize: radius * 0.85,
                color: theme.colorScheme.onPrimaryContainer,
              ),
            ),
          ),
          errorWidget: (_, _, _) => Center(
            child: Text(
              _initial,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: radius * 0.85,
                color: theme.colorScheme.onPrimaryContainer,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
