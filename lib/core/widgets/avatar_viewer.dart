import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import 'funny_avatars.dart';

/// Opens a full-screen profile picture or funny avatar viewer.
Future<void> showAvatarViewer(
  BuildContext context, {
  required String displayName,
  String? avatarUrl,
  String? seed,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => AvatarViewerDialog(
        displayName: displayName,
        avatarUrl: avatarUrl,
        seed: seed,
      ),
    ),
  );
}

/// Full-screen viewer for uploaded profile photos (`InteractiveViewer`) or
/// funny avatar presets.
class AvatarViewerDialog extends StatelessWidget {
  const AvatarViewerDialog({
    super.key,
    required this.displayName,
    this.avatarUrl,
    this.seed,
  });

  final String displayName;
  final String? avatarUrl;
  final String? seed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final url = avatarUrl?.trim() ?? '';
    final seedKey =
        (seed != null && seed!.trim().isNotEmpty) ? seed! : displayName;
    final isNetworkUrl =
        url.startsWith('http://') || url.startsWith('https://');
    final preset = FunnyAvatars.fromStorageValue(url) ??
        FunnyAvatars.forUser(seedKey);
    final heroTag = 'avatar_viewer_${seedKey}_$url';

    return Scaffold(
      backgroundColor: scheme.scrim,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: scheme.scrim.withValues(alpha: 0.55),
        foregroundColor: scheme.surface,
        title: Text(
          displayName.trim().isNotEmpty ? displayName : 'Member',
          style: theme.textTheme.titleMedium?.copyWith(
            color: scheme.surface,
            fontWeight: FontWeight.w700,
          ),
        ),
        leading: IconButton(
          tooltip: 'Close',
          icon: const Icon(Icons.close_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: Center(
        child: isNetworkUrl
            ? InteractiveViewer(
                minScale: 0.6,
                maxScale: 4.0,
                child: Hero(
                  tag: heroTag,
                  child: CachedNetworkImage(
                    imageUrl: url,
                    fit: BoxFit.contain,
                    placeholder: (_, _) => _LargeFunnyBadge(
                      preset: preset,
                      brightness: theme.brightness,
                    ),
                    errorWidget: (_, _, _) => _LargeFunnyBadge(
                      preset: preset,
                      brightness: theme.brightness,
                    ),
                  ),
                ),
              )
            : Hero(
                tag: heroTag,
                child: _LargeFunnyBadge(
                  preset: preset,
                  brightness: theme.brightness,
                ),
              ),
      ),
    );
  }
}

class _LargeFunnyBadge extends StatelessWidget {
  const _LargeFunnyBadge({
    required this.preset,
    required this.brightness,
  });

  final FunnyAvatarPreset preset;
  final Brightness brightness;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 220,
      height: 220,
      decoration: BoxDecoration(
        color: preset.backgroundFor(brightness),
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(
        preset.emoji,
        style: const TextStyle(fontSize: 112, height: 1.0),
      ),
    );
  }
}
