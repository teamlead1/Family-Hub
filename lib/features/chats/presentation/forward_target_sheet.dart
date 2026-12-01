import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/user_avatar.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../circle/domain/circle.dart';
import '../../circle/presentation/circle_providers.dart';
import '../../circle/presentation/widgets/group_avatar.dart';
import '../domain/chat_message.dart';
import 'chat_providers.dart';

/// Opens a bottom sheet to forward [message] (text, link, photo, video, voice
/// note, or file) to the Family Room or any 1-on-1 DM in [circle].
Future<void> showForwardTargetSheet(
  BuildContext context, {
  required Circle circle,
  required ChatMessage message,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _ForwardTargetSheet(circle: circle, message: message),
  );
}

class _ForwardTargetSheet extends ConsumerStatefulWidget {
  const _ForwardTargetSheet({
    required this.circle,
    required this.message,
  });

  final Circle circle;
  final ChatMessage message;

  @override
  ConsumerState<_ForwardTargetSheet> createState() =>
      _ForwardTargetSheetState();
}

class _ForwardTargetSheetState extends ConsumerState<_ForwardTargetSheet> {
  bool _isForwarding = false;

  Future<void> _forwardTo({
    required String targetTitle,
    String? receiverId,
  }) async {
    if (_isForwarding) return;
    HapticFeedback.selectionClick();
    setState(() => _isForwarding = true);

    try {
      final cleanedMeta = <String, dynamic>{
        if (widget.message.attachmentMeta != null)
          ...widget.message.attachmentMeta!,
      }
        ..remove('reply_to_id')
        ..remove('reply_to_sender')
        ..remove('reply_to_preview')
        ..['is_forwarded'] = true;

      await ref.read(chatRepositoryProvider).sendMessage(
            circleId: widget.circle.id,
            content: widget.message.content,
            receiverId: receiverId,
            imageUrl: widget.message.imageUrl,
            attachmentType: widget.message.attachmentType,
            attachmentMeta: cleanedMeta,
          );

      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Forwarded to $targetTitle')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isForwarding = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not forward message: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final currentUserId = ref.watch(currentUserProvider)?.id;
    final membersAsync = ref.watch(circleMembersProvider(widget.circle.id));

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.65,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Forward to...',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (_isForwarding) const LinearProgressIndicator(minHeight: 2),
            Flexible(
              child: membersAsync.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (e, _) => Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text('Could not load circle members: $e'),
                ),
                data: (members) {
                  final others = members
                      .where((m) => m.userId != currentUserId)
                      .toList(growable: false);

                  return ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 16),
                    children: [
                      ListTile(
                        enabled: !_isForwarding,
                        leading: GroupAvatar(
                          avatarUrl: widget.circle.avatarUrl,
                          radius: 20,
                        ),
                        title: const Text('Family Room'),
                        subtitle: Text(
                          'Everyone in ${widget.circle.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Icon(
                          Icons.send_rounded,
                          size: 18,
                          color: scheme.primary,
                        ),
                        onTap: () => _forwardTo(targetTitle: 'Family Room'),
                      ),
                      if (others.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                          child: Text(
                            'Direct Messages',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        ...others.map((member) {
                          final raw = member.profile.displayName.trim();
                          final name =
                              raw.isNotEmpty ? raw : 'Family Member';
                          return ListTile(
                            enabled: !_isForwarding,
                            leading: UserAvatar(
                              displayName: name,
                              avatarUrl: member.profile.avatarUrl,
                              seed: member.userId,
                              radius: 20,
                              enableViewer: false,
                            ),
                            title: Text(name),
                            trailing: Icon(
                              Icons.send_rounded,
                              size: 18,
                              color: scheme.primary,
                            ),
                            onTap: () => _forwardTo(
                              targetTitle: name,
                              receiverId: member.userId,
                            ),
                          );
                        }),
                      ],
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
