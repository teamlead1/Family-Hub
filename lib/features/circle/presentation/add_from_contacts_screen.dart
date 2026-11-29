import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/cache/local_cache_service.dart';
import '../../../core/config/env.dart';
import '../../../core/network/connectivity_providers.dart';
import '../../../core/widgets/empty_state_view.dart';
import '../../../core/widgets/pressable_scale.dart';
import '../../../core/widgets/shimmer_box.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../auth/domain/auth_identifier.dart';
import '../data/circle_repository.dart';
import '../domain/circle.dart';
import 'circle_providers.dart';

class _PhoneContactEntry {
  const _PhoneContactEntry({
    required this.contactName,
    required this.normalizedPhone,
  });

  final String contactName;
  final String normalizedPhone;
}

class _RegisteredContactMatch {
  const _RegisteredContactMatch({
    required this.contactName,
    required this.user,
  });

  final String contactName;
  final RegisteredPhoneUser user;
}

/// Lets circle members add registered contacts directly by phone or invite
/// unregistered contacts with the APK download link + circle invite code.
class AddFromContactsScreen extends ConsumerStatefulWidget {
  const AddFromContactsScreen({super.key, required this.circle});

  final Circle circle;

  @override
  ConsumerState<AddFromContactsScreen> createState() =>
      _AddFromContactsScreenState();
}

class _AddFromContactsScreenState extends ConsumerState<AddFromContactsScreen> {
  final _searchController = TextEditingController();

  bool _isLoading = true;
  bool _permissionDenied = false;
  bool _syncFailed = false;
  String? _error;
  String _query = '';
  final Set<String> _addingUserIds = {};

  List<_RegisteredContactMatch> _registered = const [];
  List<_PhoneContactEntry> _unregistered = const [];

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() {
      setState(() => _query = _searchController.text.trim().toLowerCase());
    });
    _loadContacts();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadContacts() async {
    setState(() {
      _isLoading = true;
      _permissionDenied = false;
      _syncFailed = false;
      _error = null;
    });

    try {
      final granted = await FlutterContacts.requestPermission(readonly: true);
      if (!granted) {
        if (!mounted) return;
        setState(() {
          _isLoading = false;
          _permissionDenied = true;
        });
        return;
      }

      final contacts = await FlutterContacts.getContacts(withProperties: true);
      final uniqueByPhone = <String, _PhoneContactEntry>{};

      for (final contact in contacts) {
        final name = contact.displayName.trim().isNotEmpty
            ? contact.displayName.trim()
            : 'Contact';
        for (final phone in contact.phones) {
          try {
            final normalized = AuthIdentifier.normalizePhone(phone.number);
            uniqueByPhone.putIfAbsent(
              normalized,
              () => _PhoneContactEntry(
                contactName: name,
                normalizedPhone: normalized,
              ),
            );
          } on ArgumentError {
            // Skip non-10-digit numbers (landlines, short codes, foreign).
          }
        }
      }

      final allEntries = uniqueByPhone.values.toList()
        ..sort(
          (a, b) => a.contactName
              .toLowerCase()
              .compareTo(b.contactName.toLowerCase()),
        );

      final cache = ref.read(localCacheServiceProvider);
      List<RegisteredPhoneUser> matches = cache.getRegisteredPhones();
      var syncFailed = false;

      try {
        final phones = allEntries.map((e) => e.normalizedPhone).toList();
        final freshMatches = <RegisteredPhoneUser>[];
        const chunkSize = 500;
        for (var i = 0; i < phones.length; i += chunkSize) {
          final end =
              (i + chunkSize < phones.length) ? i + chunkSize : phones.length;
          final batch = await ref
              .read(circleRepositoryProvider)
              .findRegisteredPhones(phones.sublist(i, end));
          freshMatches.addAll(batch);
        }
        matches = freshMatches;
        await cache.saveRegisteredPhones(freshMatches);
      } catch (_) {
        // Keep local contacts usable offline or during transient DNS errors.
        syncFailed = true;
      }

      final matchByPhone = {for (final m in matches) m.phone: m};

      final registered = <_RegisteredContactMatch>[];
      final unregistered = <_PhoneContactEntry>[];

      for (final entry in allEntries) {
        final matched = matchByPhone[entry.normalizedPhone];
        if (matched != null) {
          registered.add(
            _RegisteredContactMatch(contactName: entry.contactName, user: matched),
          );
        } else {
          unregistered.add(entry);
        }
      }

      if (!mounted) return;
      setState(() {
        _registered = registered;
        _unregistered = unregistered;
        _syncFailed = syncFailed;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _addMember(_RegisteredContactMatch item) async {
    HapticFeedback.lightImpact();
    setState(() => _addingUserIds.add(item.user.id));
    try {
      await ref.read(circleRepositoryProvider).addMemberByPhone(
            circleId: widget.circle.id,
            normalizedPhone: item.user.phone,
          );
      ref.invalidate(circleMembersProvider(widget.circle.id));
      if (!mounted) return;
      final name = item.user.displayName.isNotEmpty
          ? item.user.displayName
          : item.contactName;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Added $name to ${widget.circle.name}')),
      );
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Could not add member',
      );
    } finally {
      if (mounted) {
        setState(() => _addingUserIds.remove(item.user.id));
      }
    }
  }

  String _buildInviteMessage(String contactName) {
    return "Hey $contactName! Join our family circle '${widget.circle.name}' on Family Hub.\n\n"
        '1. Download the app: ${Env.appDownloadUrl}\n'
        '2. Sign up & enter invite code: ${widget.circle.inviteCode}';
  }

  Future<void> _shareInvite(_PhoneContactEntry entry) async {
    HapticFeedback.lightImpact();
    await SharePlus.instance.share(
      ShareParams(text: _buildInviteMessage(entry.contactName)),
    );
  }

  Future<void> _inviteViaWhatsApp(_PhoneContactEntry entry) async {
    HapticFeedback.lightImpact();
    final digits = entry.normalizedPhone.replaceAll('+', '');
    final text = Uri.encodeComponent(_buildInviteMessage(entry.contactName));
    final uri = Uri.parse('https://wa.me/$digits?text=$text');
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      await _shareInvite(entry);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final members =
        ref.watch(circleMembersProvider(widget.circle.id)).valueOrNull ??
            const <CircleMember>[];
    final memberIds = members.map((m) => m.userId).toSet();

    final filteredRegistered = _query.isEmpty
        ? _registered
        : _registered.where((item) {
            return item.contactName.toLowerCase().contains(_query) ||
                item.user.displayName.toLowerCase().contains(_query) ||
                item.user.phone.contains(_query);
          }).toList();

    final filteredUnregistered = _query.isEmpty
        ? _unregistered
        : _unregistered.where((item) {
            return item.contactName.toLowerCase().contains(_query) ||
                item.normalizedPhone.contains(_query);
          }).toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Add from Contacts')),
      body: Column(
        children: [
          if (_syncFailed)
            Material(
              color: scheme.surfaceContainerHighest,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Row(
                  children: [
                    Icon(
                      Icons.cloud_off_rounded,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        "Couldn't check registered users (check internet).",
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _loadContacts,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Search contacts by name or phone...',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => _searchController.clear(),
                      )
                    : null,
              ),
            ),
          ),
          Expanded(
            child: _isLoading
                ? const ChatsSkeletonView()
                : _permissionDenied
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const EmptyStateView(
                              icon: Icons.contacts_outlined,
                              title: 'Contacts permission needed',
                              subtitle:
                                  'Allow access to your contacts to find family members on Family Hub or invite them.',
                            ),
                            FilledButton(
                              onPressed: _loadContacts,
                              child: const Text('Grant Permission'),
                            ),
                          ],
                        ),
                      )
                    : _error != null
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Could not load contacts:\n$_error',
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 12),
                                  FilledButton(
                                    onPressed: _loadContacts,
                                    child: const Text('Retry'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : (filteredRegistered.isEmpty &&
                                filteredUnregistered.isEmpty)
                            ? const EmptyStateView(
                                icon: Icons.person_search_outlined,
                                title: 'No matching contacts',
                                subtitle:
                                    'Try a different name or 10-digit mobile number.',
                              )
                            : RefreshIndicator(
                                onRefresh: _loadContacts,
                                child: ListView(
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 0, 16, 24),
                                  children: [
                                    if (filteredRegistered.isNotEmpty) ...[
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                          vertical: 8,
                                        ),
                                        child: Text(
                                          'On Family Hub (${filteredRegistered.length})',
                                          style: theme.textTheme.labelLarge
                                              ?.copyWith(
                                            color: scheme.primary,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      ...filteredRegistered.map((item) {
                                        final user = item.user;
                                        final inCircle =
                                            memberIds.contains(user.id);
                                        final isAdding =
                                            _addingUserIds.contains(user.id);
                                        final display =
                                            user.displayName.isNotEmpty
                                                ? user.displayName
                                                : item.contactName;

                                        return PressableScale(
                                          child: Card(
                                            margin: const EdgeInsets.only(
                                              bottom: 8,
                                            ),
                                            child: ListTile(
                                              leading: UserAvatar(
                                                displayName: display,
                                                avatarUrl: user.avatarUrl,
                                                seed: user.id,
                                              ),
                                              title: Text(
                                                display,
                                                style: const TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                              subtitle: Text(user.phone),
                                              trailing: inCircle
                                                  ? Chip(
                                                      label: const Text(
                                                        'In Circle',
                                                      ),
                                                      visualDensity:
                                                          VisualDensity.compact,
                                                    )
                                                  : FilledButton.tonal(
                                                      onPressed: isAdding
                                                          ? null
                                                          : () =>
                                                              _addMember(item),
                                                      child: isAdding
                                                          ? const SizedBox(
                                                              width: 16,
                                                              height: 16,
                                                              child:
                                                                  CircularProgressIndicator(
                                                                strokeWidth: 2,
                                                              ),
                                                            )
                                                          : const Text('Add'),
                                                    ),
                                            ),
                                          ),
                                        );
                                      }),
                                      const SizedBox(height: 12),
                                    ],
                                    if (filteredUnregistered.isNotEmpty) ...[
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                          vertical: 8,
                                        ),
                                        child: Text(
                                          'Invite to Family Hub (${filteredUnregistered.length})',
                                          style: theme.textTheme.labelLarge
                                              ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      ...filteredUnregistered.map((entry) {
                                        return PressableScale(
                                          child: Card(
                                            margin: const EdgeInsets.only(
                                              bottom: 8,
                                            ),
                                            child: ListTile(
                                              leading: UserAvatar(
                                                displayName: entry.contactName,
                                                seed: entry.normalizedPhone,
                                                enableViewer: false,
                                              ),
                                              title: Text(
                                                entry.contactName,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                              subtitle:
                                                  Text(entry.normalizedPhone),
                                              trailing: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  IconButton.filledTonal(
                                                    tooltip:
                                                        'Invite via WhatsApp',
                                                    onPressed: () =>
                                                        _inviteViaWhatsApp(
                                                      entry,
                                                    ),
                                                    icon: const Icon(
                                                      Icons.chat_rounded,
                                                      size: 18,
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  OutlinedButton.icon(
                                                    onPressed: () =>
                                                        _shareInvite(entry),
                                                    icon: const Icon(
                                                      Icons.share_outlined,
                                                      size: 16,
                                                    ),
                                                    label: const Text('Invite'),
                                                    style: OutlinedButton
                                                        .styleFrom(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                        horizontal: 12,
                                                        vertical: 8,
                                                      ),
                                                      visualDensity:
                                                          VisualDensity.compact,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        );
                                      }),
                                    ],
                                  ],
                                ),
                              ),
          ),
        ],
      ),
    );
  }
}
