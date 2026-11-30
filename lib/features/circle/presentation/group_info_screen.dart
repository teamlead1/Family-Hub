import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/navigation/app_page_route.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/widgets/avatar_viewer.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../chats/data/presence_service.dart';
import '../../chats/presentation/chat_room_screen.dart';
import '../domain/circle.dart';
import 'add_from_contacts_screen.dart';
import 'circle_providers.dart';
import 'member_profile_screen.dart';
import 'widgets/group_avatar.dart';

/// Displays Family Room group details, editable photo/name/description for
/// admins, member directory with online dots and admin badges, and admin
/// role management.
class GroupInfoScreen extends ConsumerStatefulWidget {
  const GroupInfoScreen({super.key, required this.circle});

  final Circle circle;

  @override
  ConsumerState<GroupInfoScreen> createState() => _GroupInfoScreenState();
}

class _GroupInfoScreenState extends ConsumerState<GroupInfoScreen> {
  final _imagePicker = ImagePicker();
  bool _isUploadingAvatar = false;
  bool _isMutating = false;

  Future<void> _copyInviteCode(Circle circle) async {
    await Clipboard.setData(ClipboardData(text: circle.inviteCode));
    if (!mounted) return;
    HapticFeedback.selectionClick();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Invite code ${circle.inviteCode} copied')),
    );
  }

  Future<void> _pickAndUploadAvatar(Circle circle) async {
    if (_isUploadingAvatar || _isMutating) return;

    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from Gallery'),
              onTap: () => Navigator.pop(sheetCtx, ImageSource.gallery),
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Take Photo'),
              onTap: () => Navigator.pop(sheetCtx, ImageSource.camera),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    final picked = await _imagePicker.pickImage(
      source: source,
      maxWidth: 1024,
      maxHeight: 1024,
      imageQuality: 85,
    );
    if (picked == null || !mounted) return;

    HapticFeedback.lightImpact();
    setState(() => _isUploadingAvatar = true);
    try {
      final repo = ref.read(circleRepositoryProvider);
      final url = await repo.uploadCircleAvatar(
        circleId: circle.id,
        imageFile: File(picked.path),
      );
      await repo.updateCircleInfo(
        circleId: circle.id,
        avatarUrl: url,
      );
      ref.invalidate(userCirclesProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Group photo updated.')),
      );
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Could not update group photo',
      );
    } finally {
      if (mounted) setState(() => _isUploadingAvatar = false);
    }
  }

  void _openFullScreenPhoto(Circle circle) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _GroupPhotoViewerDialog(circle: circle),
      ),
    );
  }

  Future<void> _showEditGroupInfoDialog(Circle circle) async {
    final nameCtrl = TextEditingController(text: circle.name);
    final descCtrl = TextEditingController(text: circle.description ?? '');
    String? errorText;
    var saving = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Edit Group Info'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  enabled: !saving,
                  textCapitalization: TextCapitalization.words,
                  maxLength: 50,
                  decoration: const InputDecoration(
                    labelText: 'Group Name',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: descCtrl,
                  enabled: !saving,
                  textCapitalization: TextCapitalization.sentences,
                  minLines: 2,
                  maxLines: 4,
                  maxLength: 300,
                  decoration: const InputDecoration(
                    labelText: 'Group Description',
                    hintText: 'Add a note about your family circle...',
                    alignLabelWithHint: true,
                  ),
                ),
                if (errorText != null) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      errorText!,
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                            color: Theme.of(ctx).colorScheme.error,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      final trimmedName = nameCtrl.text.trim();
                      if (trimmedName.isEmpty) {
                        setDialogState(
                          () => errorText = 'Group name cannot be empty.',
                        );
                        return;
                      }
                      setDialogState(() {
                        saving = true;
                        errorText = null;
                      });
                      try {
                        await ref.read(circleRepositoryProvider).updateCircleInfo(
                              circleId: circle.id,
                              name: trimmedName,
                              description: descCtrl.text.trim(),
                            );
                        ref.invalidate(userCirclesProvider);
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        if (ctx.mounted) {
                          setDialogState(() {
                            saving = false;
                            errorText = '$e';
                          });
                        }
                      }
                    },
              child: saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save'),
            ),
          ],
        ),
      ),
    );

    nameCtrl.dispose();
    descCtrl.dispose();

    if (saved == true && mounted) {
      HapticFeedback.lightImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Group info updated.')),
      );
    }
  }

  Future<void> _setMemberAdminRole(
    Circle circle,
    CircleMember member, {
    required bool makeAdmin,
  }) async {
    final name = _memberName(member);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(makeAdmin ? 'Make Group Admin?' : 'Remove Admin Rights?'),
        content: Text(
          makeAdmin
              ? '$name will be able to edit group photo, name, description, manage members, and make other members admins.'
              : '$name will remain a member of ${circle.name} without admin rights.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(makeAdmin ? 'Make Admin' : 'Remove Admin'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    HapticFeedback.lightImpact();
    setState(() => _isMutating = true);
    try {
      await ref.read(circleRepositoryProvider).updateMemberRole(
            circleId: circle.id,
            userId: member.userId,
            role: makeAdmin ? 'admin' : 'member',
          );
      ref.invalidate(circleMembersProvider(circle.id));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            makeAdmin
                ? '$name is now a group admin.'
                : 'Removed admin rights from $name.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Could not update role',
      );
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }

  Future<void> _confirmRemoveMember(Circle circle, CircleMember member) async {
    final name = _memberName(member);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Member'),
        content: Text('Remove $name from ${circle.name}?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isMutating = true);
    try {
      await ref.read(circleRepositoryProvider).removeMember(
            circleId: circle.id,
            userId: member.userId,
          );
      ref.invalidate(circleMembersProvider(circle.id));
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

  Future<void> _confirmLeaveCircle(Circle circle) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Leave Circle'),
        content: Text(
          'Are you sure you want to leave ${circle.name}? You can rejoin later with an invite code.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Leave'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isMutating = true);
    try {
      await ref.read(circleRepositoryProvider).leaveCircle(circle.id);
      await ref.read(activeCircleIdProvider.notifier).setCircleId(null);
      ref.invalidate(userCirclesProvider);
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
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

  void _openMemberSheet(
    Circle circle,
    CircleMember member, {
    required bool isMe,
    required bool isViewerAdmin,
    required bool canDemote,
  }) {
    final name = _memberName(member);
    if (isMe) {
      showAvatarViewer(
        context,
        displayName: name,
        avatarUrl: member.profile.avatarUrl,
        seed: member.userId,
      );
      return;
    }

    final isTargetAdmin = member.role == 'admin';
    final canRemove = isViewerAdmin && member.userId != circle.createdBy;

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) {
        final scheme = Theme.of(sheetCtx).colorScheme;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: UserAvatar(
                  displayName: name,
                  avatarUrl: member.profile.avatarUrl,
                  seed: member.userId,
                  enableViewer: false,
                ),
                title: Text(
                  name,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(isTargetAdmin ? 'Group Admin' : 'Member'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.person_outline_rounded),
                title: const Text('View Profile'),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  Navigator.of(context).push(
                    AppPageRoute<void>(
                      builder: (_) => MemberProfileScreen(
                        circle: circle,
                        userId: member.userId,
                        initialMember: member,
                      ),
                    ),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.chat_bubble_outline_rounded),
                title: Text('Message $name'),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  Navigator.of(context).push(
                    AppPageRoute<void>(
                      builder: (_) => ChatRoomScreen(
                        circle: circle,
                        title: name,
                        peerUserId: member.userId,
                      ),
                    ),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.account_circle_outlined),
                title: const Text('View Profile Photo'),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  showAvatarViewer(
                    context,
                    displayName: name,
                    avatarUrl: member.profile.avatarUrl,
                    seed: member.userId,
                  );
                },
              ),
              if (isViewerAdmin && !isTargetAdmin)
                ListTile(
                  leading: Icon(
                    Icons.admin_panel_settings_outlined,
                    color: scheme.primary,
                  ),
                  title: Text(
                    'Make Admin',
                    style: TextStyle(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    unawaited(
                      _setMemberAdminRole(circle, member, makeAdmin: true),
                    );
                  },
                ),
              if (isViewerAdmin && isTargetAdmin && canDemote)
                ListTile(
                  leading: const Icon(Icons.remove_moderator_outlined),
                  title: const Text('Remove Admin Rights'),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    unawaited(
                      _setMemberAdminRole(circle, member, makeAdmin: false),
                    );
                  },
                ),
              if (canRemove)
                ListTile(
                  leading: Icon(
                    Icons.person_remove_outlined,
                    color: scheme.error,
                  ),
                  title: Text(
                    'Remove from Group',
                    style: TextStyle(
                      color: scheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    unawaited(_confirmRemoveMember(circle, member));
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  String _memberName(CircleMember member) {
    final trimmed = member.profile.displayName.trim();
    return trimmed.isNotEmpty ? trimmed : 'Family Member';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final circle = ref.watch(circleByIdProvider(widget.circle.id)) ?? widget.circle;
    final membersAsync = ref.watch(circleMembersProvider(circle.id));
    final isAdmin = ref.watch(circleIsAdminProvider(circle.id));
    final currentUserId = ref.watch(currentUserProvider)?.id;
    final presence = ref.watch(circlePresenceProvider(circle.id));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Group Info'),
        actions: [
          if (isAdmin)
            IconButton(
              tooltip: 'Edit Group Info',
              icon: const Icon(Icons.edit_outlined),
              onPressed: (_isMutating || _isUploadingAvatar)
                  ? null
                  : () => _showEditGroupInfoDialog(circle),
            ),
        ],
      ),
      body: membersAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Failed to load group info: $error'),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () =>
                      ref.invalidate(circleMembersProvider(circle.id)),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        data: (rawMembers) {
          final members = [...rawMembers]..sort((a, b) {
              if (a.role == 'admin' && b.role != 'admin') return -1;
              if (a.role != 'admin' && b.role == 'admin') return 1;
              return a.joinedAt.compareTo(b.joinedAt);
            });
          final adminCount = members.where((m) => m.role == 'admin').length;
          final desc = (circle.description ?? '').trim();

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
            children: [
              Card(
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
                  child: Column(
                    children: [
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          GestureDetector(
                            onTap: () => _openFullScreenPhoto(circle),
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                GroupAvatar(
                                  avatarUrl: circle.avatarUrl,
                                  radius: 54,
                                ),
                                if (_isUploadingAvatar)
                                  Container(
                                    width: 108,
                                    height: 108,
                                    decoration: BoxDecoration(
                                      color: scheme.scrim.withValues(alpha: 0.45),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Center(
                                      child: CircularProgressIndicator(
                                        color: scheme.onPrimary,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (isAdmin)
                            Positioned(
                              right: -2,
                              bottom: -2,
                              child: Material(
                                color: scheme.primary,
                                shape: CircleBorder(
                                  side: BorderSide(
                                    color: scheme.surface,
                                    width: 2.5,
                                  ),
                                ),
                                elevation: 2,
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: _isUploadingAvatar
                                      ? null
                                      : () => _pickAndUploadAvatar(circle),
                                  child: Padding(
                                    padding: const EdgeInsets.all(9),
                                    child: Icon(
                                      Icons.camera_alt_rounded,
                                      size: 18,
                                      color: scheme.onPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        circle.name,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${members.length} ${members.length == 1 ? 'member' : 'members'} · $adminCount ${adminCount == 1 ? 'admin' : 'admins'}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 12),
                      ActionChip(
                        avatar: const Icon(Icons.copy_rounded, size: 16),
                        label: Text(
                          'Invite Code: ${circle.inviteCode}',
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.8,
                          ),
                        ),
                        onPressed: () => _copyInviteCode(circle),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: isAdmin ? () => _showEditGroupInfoDialog(circle) : null,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 14, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.description_outlined,
                              size: 18,
                              color: scheme.primary,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Description',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const Spacer(),
                            if (isAdmin)
                              TextButton.icon(
                                onPressed: _isMutating
                                    ? null
                                    : () => _showEditGroupInfoDialog(circle),
                                icon: const Icon(Icons.edit_outlined, size: 16),
                                label: const Text('Edit'),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          desc.isNotEmpty
                              ? desc
                              : (isAdmin
                                  ? 'Add a group description...'
                                  : 'No group description yet'),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: desc.isNotEmpty
                                ? scheme.onSurface
                                : scheme.onSurfaceVariant,
                            fontStyle: desc.isEmpty ? FontStyle.italic : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 14, 10, 6),
                      child: Row(
                        children: [
                          Icon(
                            Icons.group_outlined,
                            size: 18,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Members (${members.length})',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () => Navigator.of(context).push(
                              AppPageRoute<void>(
                                builder: (_) =>
                                    AddFromContactsScreen(circle: circle),
                              ),
                            ),
                            icon: const Icon(
                              Icons.person_add_alt_1_rounded,
                              size: 18,
                            ),
                            label: const Text('Add'),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    ...List.generate(members.length, (idx) {
                      final member = members[idx];
                      final isMe = member.userId == currentUserId;
                      final name = _memberName(member);
                      final isMemberAdmin = member.role == 'admin';
                      final isMemberOnline =
                          presence.isUserOnline(member.userId);
                      final canDemote = isAdmin &&
                          !isMe &&
                          isMemberAdmin &&
                          member.userId != circle.createdBy &&
                          adminCount > 1;
                      final canRemove =
                          isAdmin && !isMe && member.userId != circle.createdBy;

                      return Column(
                        children: [
                          ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 4,
                            ),
                            leading: UserAvatar(
                              displayName: name,
                              avatarUrl: member.profile.avatarUrl,
                              seed: member.userId,
                              radius: 22,
                              showOnlineIndicator: true,
                              isOnline: isMemberOnline,
                              enableViewer: false,
                              onTap: () => Navigator.of(context).push(
                                AppPageRoute<void>(
                                  builder: (_) => MemberProfileScreen(
                                    circle: circle,
                                    userId: member.userId,
                                    initialMember: member,
                                  ),
                                ),
                              ),
                            ),
                            title: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    name,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (isMe) ...[
                                  const SizedBox(width: 6),
                                  Text(
                                    '(You)',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.primary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                                if (isMemberAdmin) ...[
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: scheme.primaryContainer,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: scheme.primary
                                            .withValues(alpha: 0.35),
                                      ),
                                    ),
                                    child: Text(
                                      'Admin',
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                        color: scheme.onPrimaryContainer,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            subtitle: Text(
                              isMemberOnline
                                  ? 'Online'
                                  : (member.userId == circle.createdBy
                                      ? 'Group creator'
                                      : (isMemberAdmin
                                          ? 'Group admin'
                                          : 'Member')),
                              style: TextStyle(
                                color: isMemberOnline
                                    ? const Color(0xFF16A34A)
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                            trailing: (isAdmin && !isMe)
                                ? PopupMenuButton<String>(
                                    tooltip: 'Member options',
                                    enabled: !_isMutating,
                                    onSelected: (action) {
                                      switch (action) {
                                        case 'dm':
                                          Navigator.of(context).push(
                                            AppPageRoute<void>(
                                              builder: (_) => ChatRoomScreen(
                                                circle: circle,
                                                title: name,
                                                peerUserId: member.userId,
                                              ),
                                            ),
                                          );
                                          break;
                                        case 'make_admin':
                                          unawaited(
                                            _setMemberAdminRole(
                                              circle,
                                              member,
                                              makeAdmin: true,
                                            ),
                                          );
                                          break;
                                        case 'remove_admin':
                                          unawaited(
                                            _setMemberAdminRole(
                                              circle,
                                              member,
                                              makeAdmin: false,
                                            ),
                                          );
                                          break;
                                        case 'remove':
                                          unawaited(
                                            _confirmRemoveMember(
                                              circle,
                                              member,
                                            ),
                                          );
                                          break;
                                      }
                                    },
                                    itemBuilder: (_) => [
                                      PopupMenuItem<String>(
                                        value: 'dm',
                                        child: Text('Message $name'),
                                      ),
                                      if (!isMemberAdmin)
                                        const PopupMenuItem<String>(
                                          value: 'make_admin',
                                          child: Text('Make Admin'),
                                        ),
                                      if (canDemote)
                                        const PopupMenuItem<String>(
                                          value: 'remove_admin',
                                          child: Text('Remove Admin Rights'),
                                        ),
                                      if (canRemove)
                                        PopupMenuItem<String>(
                                          value: 'remove',
                                          child: Text(
                                            'Remove from Group',
                                            style:
                                                TextStyle(color: scheme.error),
                                          ),
                                        ),
                                    ],
                                  )
                                : null,
                            onTap: () => _openMemberSheet(
                              circle,
                              member,
                              isMe: isMe,
                              isViewerAdmin: isAdmin,
                              canDemote: canDemote,
                            ),
                          ),
                          if (idx < members.length - 1)
                            const Divider(height: 1, indent: 72, endIndent: 16),
                        ],
                      );
                    }),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              OutlinedButton.icon(
                onPressed:
                    _isMutating ? null : () => _confirmLeaveCircle(circle),
                icon: Icon(Icons.exit_to_app_rounded, color: scheme.error),
                label: Text(
                  'Leave Circle',
                  style: TextStyle(
                    color: scheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: scheme.error.withValues(alpha: 0.45)),
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _GroupPhotoViewerDialog extends StatelessWidget {
  const _GroupPhotoViewerDialog({required this.circle});

  final Circle circle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final url = circle.avatarUrl?.trim() ?? '';
    final hasImage = url.startsWith('http://') || url.startsWith('https://');

    return Scaffold(
      backgroundColor: scheme.scrim,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: scheme.scrim.withValues(alpha: 0.55),
        foregroundColor: scheme.surface,
        title: Text(
          circle.name,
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
        child: hasImage
            ? InteractiveViewer(
                minScale: 0.6,
                maxScale: 4.0,
                child: CachedNetworkImage(
                  imageUrl: url,
                  fit: BoxFit.contain,
                  placeholder: (_, _) => GroupAvatar(
                    avatarUrl: null,
                    radius: 110,
                  ),
                  errorWidget: (_, _, _) => GroupAvatar(
                    avatarUrl: null,
                    radius: 110,
                  ),
                ),
              )
            : GroupAvatar(
                avatarUrl: null,
                radius: 110,
              ),
      ),
    );
  }
}
