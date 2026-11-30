import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/navigation/app_page_route.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/presentation/auth_providers.dart';
import '../domain/circle.dart';
import 'add_from_contacts_screen.dart';
import 'circle_providers.dart';
import 'member_profile_screen.dart';

/// Displays active circle info, invite code, member list, and admin/leave actions.
class CircleMembersScreen extends ConsumerStatefulWidget {
  const CircleMembersScreen({super.key, required this.circle});

  final Circle circle;

  @override
  ConsumerState<CircleMembersScreen> createState() =>
      _CircleMembersScreenState();
}

class _CircleMembersScreenState extends ConsumerState<CircleMembersScreen> {
  bool _isMutating = false;

  Future<void> _copyCode() async {
    await Clipboard.setData(ClipboardData(text: widget.circle.inviteCode));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Invite code ${widget.circle.inviteCode} copied'),
      ),
    );
  }

  Future<void> _confirmRemoveMember(CircleMember member) async {
    final name = member.profile.displayName.isNotEmpty
        ? member.profile.displayName
        : 'this member';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove Member'),
        content: Text('Remove $name from ${widget.circle.name}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isMutating = true);
    try {
      await ref.read(circleRepositoryProvider).removeMember(
            circleId: widget.circle.id,
            userId: member.userId,
          );
      ref.invalidate(circleMembersProvider(widget.circle.id));
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Failed to remove member',
      );
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }

  Future<void> _confirmLeaveCircle() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Leave Circle'),
        content: Text(
          'Are you sure you want to leave ${widget.circle.name}? You can rejoin later with an invite code.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Leave'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isMutating = true);
    try {
      await ref.read(circleRepositoryProvider).leaveCircle(widget.circle.id);
      await ref.read(activeCircleIdProvider.notifier).setCircleId(null);
      ref.invalidate(userCirclesProvider);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Failed to leave circle',
      );
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentUserId = ref.watch(currentUserProvider)?.id;
    final membersAsync = ref.watch(circleMembersProvider(widget.circle.id));

    return Scaffold(
      appBar: AppBar(title: const Text('Circle Info & Members')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => Navigator.of(context).push(
          AppPageRoute<void>(
            builder: (_) => AddFromContactsScreen(circle: widget.circle),
          ),
        ),
        icon: const Icon(Icons.person_add_alt_1_rounded),
        label: const Text('Add from Contacts'),
      ),
      body: membersAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Text('Failed to load members: $error'),
        ),
        data: (members) {
          final isCurrentAdmin = members.any(
            (m) => m.userId == currentUserId && m.role == 'admin',
          );

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 92),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.circle.name,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Text(
                            'Invite Code: ${widget.circle.inviteCode}',
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                              letterSpacing: 1.2,
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            tooltip: 'Copy Invite Code',
                            icon: const Icon(Icons.copy_rounded, size: 20),
                            onPressed: _copyCode,
                          ),
                          const Spacer(),
                          Chip(
                            label: Text('${members.length} / 15'),
                            visualDensity: VisualDensity.compact,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Members',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              ...members.map((member) {
                final isMe = member.userId == currentUserId;
                final name = member.profile.displayName.isNotEmpty
                    ? member.profile.displayName
                    : 'Family Member';
                final isAdmin = member.role == 'admin';

                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: UserAvatar(
                    displayName: name,
                    avatarUrl: member.profile.avatarUrl,
                    seed: member.userId,
                    enableViewer: false,
                  ),
                  onTap: () => Navigator.of(context).push(
                    AppPageRoute<void>(
                      builder: (_) => MemberProfileScreen(
                        circle: widget.circle,
                        userId: member.userId,
                        initialMember: member,
                      ),
                    ),
                  ),
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (isMe) ...[
                        const SizedBox(width: 6),
                        Text(
                          '(You)',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                  subtitle: Text(isAdmin ? 'Admin' : 'Member'),
                  trailing: (isCurrentAdmin && !isMe && !isAdmin)
                      ? IconButton(
                          tooltip: 'Remove member',
                          icon: const Icon(Icons.person_remove_outlined),
                          onPressed: _isMutating
                              ? null
                              : () => _confirmRemoveMember(member),
                        )
                      : null,
                );
              }),
              const SizedBox(height: 24),
              OutlinedButton.icon(
                onPressed: _isMutating ? null : _confirmLeaveCircle,
                icon: Icon(
                  Icons.exit_to_app_rounded,
                  color: theme.colorScheme.error,
                ),
                label: Text(
                  'Leave Circle',
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
