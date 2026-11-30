import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/connectivity_providers.dart';
import '../../../core/security/app_lock_service.dart';
import '../../../core/security/e2ee_service.dart';
import '../../../core/security/recovery_pin_dialog.dart';
import '../../../core/theme/theme_providers.dart';
import '../../../core/update/app_update_service.dart';
import '../../../core/update/update_dialog.dart';
import '../../../core/widgets/funny_avatars.dart';
import '../../../core/widgets/user_avatar.dart';
import '../../circle/presentation/circle_providers.dart';
import '../domain/profile.dart';
import 'auth_providers.dart';

/// Allows the signed-in user to update their profile, avatar/preset, and theme.
class EditProfileScreen extends ConsumerStatefulWidget {
  const EditProfileScreen({super.key, this.initialProfile});

  final Profile? initialProfile;

  @override
  ConsumerState<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends ConsumerState<EditProfileScreen> {
  final _formKey = GlobalKey<FormState>();
  final _imagePicker = ImagePicker();
  late final TextEditingController _nameController;

  File? _pickedAvatar;
  String? _selectedPresetValue;
  bool _isSaving = false;
  bool _isCheckingUpdate = false;
  String? _appVersion;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(
      text: widget.initialProfile?.displayName ?? '',
    );
    final initialAvatar = widget.initialProfile?.avatarUrl;
    if (initialAvatar != null &&
        initialAvatar.startsWith(FunnyAvatars.prefix)) {
      _selectedPresetValue = initialAvatar;
    }
    _loadAppVersion();
  }

  Future<void> _loadAppVersion() async {
    try {
      final version =
          await ref.read(appUpdateServiceProvider).getCurrentVersion();
      if (mounted) setState(() => _appVersion = version);
    } catch (_) {}
  }

  Future<void> _checkForUpdatesManually() async {
    if (_isCheckingUpdate || _isSaving) return;
    HapticFeedback.lightImpact();
    setState(() => _isCheckingUpdate = true);

    try {
      final update = await ref
          .read(appUpdateServiceProvider)
          .checkForUpdate(throwOnError: true);
      if (!mounted) return;

      if (update != null) {
        await showUpdateAvailableDialog(context, info: update);
      } else {
        final suffix = _appVersion != null ? ' (v$_appVersion)' : '';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Family Hub is up to date$suffix.')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Could not check for updates',
      );
    } finally {
      if (mounted) setState(() => _isCheckingUpdate = false);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _pickAvatar(ImageSource source) async {
    final picked = await _imagePicker.pickImage(
      source: source,
      maxWidth: 512,
      maxHeight: 512,
      imageQuality: 80,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _pickedAvatar = File(picked.path);
      _selectedPresetValue = null;
    });
  }

  Future<void> _showAvatarSourceSheet() async {
    if (_isSaving) return;
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Camera'),
              onTap: () => Navigator.pop(context, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Gallery'),
              onTap: () => Navigator.pop(context, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source != null) {
      await _pickAvatar(source);
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false) || _isSaving) return;

    setState(() => _isSaving = true);
    try {
      await ref.read(authRepositoryProvider).updateProfile(
            displayName: _nameController.text,
            avatarFile: _pickedAvatar,
            avatarPresetUrl: _pickedAvatar == null ? _selectedPresetValue : null,
          );
      ref.invalidate(currentProfileProvider);
      final activeCircle = ref.read(activeCircleProvider);
      if (activeCircle != null) {
        ref.invalidate(circleMembersProvider(activeCircle.id));
      }
      if (!mounted) return;
      HapticFeedback.lightImpact();
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profile updated')),
      );
    } catch (e) {
      if (!mounted) return;
      showActionErrorSnackBar(
        context,
        e,
        isOnline: ref.read(isOnlineProvider).valueOrNull ?? true,
        fallbackPrefix: 'Failed to update profile',
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final profile =
        ref.watch(currentProfileProvider).valueOrNull ?? widget.initialProfile;
    final displayName = profile?.displayName ?? '';
    final effectiveAvatarUrl = _selectedPresetValue ?? profile?.avatarUrl;
    final themeMode = ref.watch(themeModeProvider);
    final lockState = ref.watch(appLockProvider);
    final e2eeState = ref.watch(e2eeStateProvider);
    final activeProfile =
        ref.watch(currentProfileProvider).valueOrNull ?? widget.initialProfile;
    final needsRestore = e2eeState.status == E2eeStatus.needsPinRestore;
    final needsKeyReset = e2eeState.status == E2eeStatus.needsKeyReset;
    final hasBackup =
        (activeProfile?.hasRecoveryPinBackup ?? false) || e2eeState.hasCloudBackup;

    return Scaffold(
      appBar: AppBar(title: const Text('Profile & Settings')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Stack(
                            alignment: Alignment.bottomRight,
                            children: [
                              if (_pickedAvatar != null)
                                CircleAvatar(
                                  radius: 50,
                                  backgroundImage: FileImage(_pickedAvatar!),
                                )
                              else
                                UserAvatar(
                                  displayName: displayName,
                                  avatarUrl: effectiveAvatarUrl,
                                  seed: profile?.id,
                                  radius: 50,
                                  enableViewer: false,
                                ),
                              FilledButton.tonal(
                                onPressed:
                                    _isSaving ? null : _showAvatarSourceSheet,
                                style: FilledButton.styleFrom(
                                  shape: const CircleBorder(),
                                  padding: const EdgeInsets.all(10),
                                  minimumSize: Size.zero,
                                ),
                                child: const Icon(
                                  Icons.camera_alt_outlined,
                                  size: 18,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'Pick a Funny Avatar',
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          height: 76,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: FunnyAvatars.all.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 10),
                            itemBuilder: (context, index) {
                              final preset = FunnyAvatars.all[index];
                              final isSelected = _pickedAvatar == null &&
                                  effectiveAvatarUrl == preset.storageValue;
                              return GestureDetector(
                                onTap: _isSaving
                                    ? null
                                    : () {
                                        HapticFeedback.selectionClick();
                                        setState(() {
                                          _pickedAvatar = null;
                                          _selectedPresetValue =
                                              preset.storageValue;
                                        });
                                      },
                                child: Column(
                                  children: [
                                    AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 160),
                                      padding: const EdgeInsets.all(2),
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: isSelected
                                              ? scheme.primary
                                              : Colors.transparent,
                                          width: 2.5,
                                        ),
                                      ),
                                      child: CircleAvatar(
                                        radius: 23,
                                        backgroundColor: preset
                                            .backgroundFor(theme.brightness),
                                        child: Text(
                                          preset.emoji,
                                          style: const TextStyle(fontSize: 22),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      preset.label,
                                      style:
                                          theme.textTheme.labelSmall?.copyWith(
                                        color: isSelected
                                            ? scheme.primary
                                            : scheme.onSurfaceVariant,
                                        fontWeight: isSelected
                                            ? FontWeight.w700
                                            : FontWeight.normal,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(height: 18),
                        TextFormField(
                          controller: _nameController,
                          textCapitalization: TextCapitalization.words,
                          decoration: const InputDecoration(
                            labelText: 'Display Name',
                            prefixIcon: Icon(Icons.person_outline),
                          ),
                          validator: (value) {
                            if (value == null || value.trim().isEmpty) {
                              return 'Display name cannot be empty';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 18),
                        FilledButton(
                          onPressed: _isSaving ? null : _save,
                          child: _isSaving
                              ? const SizedBox(
                                  height: 20,
                                  width: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text('Save Changes'),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Appearance',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Choose how Family Hub looks on this device.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 14),
                        SizedBox(
                          width: double.infinity,
                          child: SegmentedButton<ThemeMode>(
                            segments: const [
                              ButtonSegment(
                                value: ThemeMode.system,
                                label: Text('System'),
                                icon: Icon(Icons.brightness_auto_outlined),
                              ),
                              ButtonSegment(
                                value: ThemeMode.light,
                                label: Text('Light'),
                                icon: Icon(Icons.light_mode_outlined),
                              ),
                              ButtonSegment(
                                value: ThemeMode.dark,
                                label: Text('Dark'),
                                icon: Icon(Icons.dark_mode_outlined),
                              ),
                            ],
                            selected: {themeMode},
                            onSelectionChanged: (selection) {
                              HapticFeedback.lightImpact();
                              ref
                                  .read(themeModeProvider.notifier)
                                  .setThemeMode(selection.first);
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Security & Privacy',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Protect your family chats on this device.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      SwitchListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 4,
                        ),
                        secondary: const Icon(Icons.fingerprint_rounded),
                        title: const Text(
                          'App Lock (Fingerprint / Face / PIN)',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: const Text(
                          'Lock on launch and after 30s in background',
                        ),
                        value: lockState.appLockEnabled,
                        onChanged: (_isSaving || lockState.isAuthenticating)
                            ? null
                            : (enabled) async {
                                HapticFeedback.lightImpact();
                                final err = await ref
                                    .read(appLockProvider.notifier)
                                    .setAppLockEnabled(enabled);
                                if (!context.mounted) return;
                                if (err != null) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(err)),
                                  );
                                }
                              },
                      ),
                      const Divider(height: 1, indent: 20, endIndent: 20),
                      SwitchListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 4,
                        ),
                        secondary: const Icon(Icons.privacy_tip_outlined),
                        title: const Text(
                          'Block Screenshots & Hide Preview',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: const Text(
                          'Blank Recent Apps preview and block screen captures',
                        ),
                        value: lockState.screenPrivacyEnabled,
                        onChanged: _isSaving
                            ? null
                            : (enabled) async {
                                HapticFeedback.lightImpact();
                                await ref
                                    .read(appLockProvider.notifier)
                                    .setScreenPrivacyEnabled(enabled);
                              },
                      ),
                      const Divider(height: 1, indent: 20, endIndent: 20),
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 4,
                        ),
                        leading: Icon(
                          needsRestore || needsKeyReset
                              ? Icons.key_off_rounded
                              : Icons.key_rounded,
                          color: needsRestore ? scheme.error : null,
                        ),
                        title: const Text(
                          'Chat Recovery PIN (6-Digit)',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          needsRestore
                              ? 'Tap to enter your 6-digit PIN and restore encrypted chats'
                              : needsKeyReset
                                  ? 'Encryption key reset required on this device'
                                  : hasBackup
                                      ? 'Cloud key backup active · Tap to change PIN'
                                      : 'Back up your encryption key for new devices',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: (_isSaving || activeProfile == null)
                            ? null
                            : () async {
                                final profile = activeProfile;
                                HapticFeedback.lightImpact();
                                if (needsRestore) {
                                  final ok =
                                      await showRestoreRecoveryPinDialog(
                                    context,
                                    ref,
                                    profile,
                                  );
                                  if (ok && context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'Encrypted chats unlocked.',
                                        ),
                                      ),
                                    );
                                  }
                                } else if (needsKeyReset) {
                                  await showKeyResetRequiredDialog(
                                    context,
                                    ref,
                                    profile,
                                  );
                                } else {
                                  final saved =
                                      await showSetupRecoveryPinDialog(
                                    context,
                                    ref,
                                    profile,
                                    isChange: hasBackup,
                                  );
                                  if (saved && context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          '6-digit Recovery PIN saved.',
                                        ),
                                      ),
                                    );
                                  }
                                }
                              },
                      ),
                      const SizedBox(height: 6),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 6,
                    ),
                    leading: CircleAvatar(
                      backgroundColor: scheme.primaryContainer,
                      child: Icon(
                        Icons.system_update_rounded,
                        color: scheme.primary,
                      ),
                    ),
                    title: const Text(
                      'Check for Updates',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      _appVersion != null
                          ? 'Installed version: v$_appVersion'
                          : 'Check GitHub for newer releases',
                    ),
                    trailing: _isCheckingUpdate
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.chevron_right_rounded),
                    onTap: (_isSaving || _isCheckingUpdate)
                        ? null
                        : _checkForUpdatesManually,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
