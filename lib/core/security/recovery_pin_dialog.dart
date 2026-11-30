import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/auth/domain/profile.dart';
import '../../features/auth/presentation/auth_providers.dart';
import 'e2ee_service.dart';

/// Prompts the user to create or change their 6-digit Chat Recovery PIN.
Future<bool> showSetupRecoveryPinDialog(
  BuildContext context,
  WidgetRef ref,
  Profile profile, {
  bool isChange = false,
}) async {
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: isChange,
    builder: (_) => _SetupRecoveryPinDialog(
      profile: profile,
      isChange: isChange,
    ),
  );
  if (saved == true) {
    ref.invalidate(currentProfileProvider);
  }
  return saved == true;
}

/// Prompts the user on a new device to enter their 6-digit Chat Recovery PIN
/// and restore their private key from cloud backup.
Future<bool> showRestoreRecoveryPinDialog(
  BuildContext context,
  WidgetRef ref,
  Profile profile,
) async {
  final restored = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _RestoreRecoveryPinDialog(profile: profile),
  );
  return restored == true;
}

/// Shown when the server has a `public_key` for this account, no local private
/// key exists, and no Recovery PIN backup was previously saved.
Future<bool> showKeyResetRequiredDialog(
  BuildContext context,
  WidgetRef ref,
  Profile profile,
) async {
  final reset = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogCtx) {
      final theme = Theme.of(dialogCtx);
      final scheme = theme.colorScheme;
      var busy = false;
      String? errorText;

      return StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          icon: Icon(Icons.key_off_rounded, color: scheme.primary, size: 32),
          title: const Text('New Encryption Key Needed'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Your previous device key is not available on this phone and no Recovery PIN backup was found. Generate a fresh key on this device to continue sending encrypted messages.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (errorText != null) ...[
                const SizedBox(height: 12),
                Text(
                  errorText!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(ctx).pop(false),
              child: const Text('Not Now'),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setState(() {
                        busy = true;
                        errorText = null;
                      });
                      try {
                        await ref
                            .read(e2eeServiceProvider)
                            .resetIdentityKeys(profile.id);
                        ref.invalidate(currentProfileProvider);
                        if (ctx.mounted) Navigator.of(ctx).pop(true);
                      } catch (e) {
                        if (ctx.mounted) {
                          setState(() {
                            busy = false;
                            errorText =
                                e.toString().replaceFirst('Bad state: ', '');
                          });
                        }
                      }
                    },
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Generate Key'),
            ),
          ],
        ),
      );
    },
  );
  return reset == true;
}

class _SetupRecoveryPinDialog extends ConsumerStatefulWidget {
  const _SetupRecoveryPinDialog({
    required this.profile,
    required this.isChange,
  });

  final Profile profile;
  final bool isChange;

  @override
  ConsumerState<_SetupRecoveryPinDialog> createState() =>
      _SetupRecoveryPinDialogState();
}

class _SetupRecoveryPinDialogState
    extends ConsumerState<_SetupRecoveryPinDialog> {
  final _pinController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _obscure = true;
  bool _isSaving = false;
  String? _error;

  @override
  void dispose() {
    _pinController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final pin = _pinController.text.trim();
    final confirm = _confirmController.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(pin)) {
      setState(() => _error = 'Enter a 6-digit numeric PIN.');
      return;
    }
    if (pin != confirm) {
      setState(() => _error = 'PINs do not match.');
      return;
    }

    HapticFeedback.lightImpact();
    setState(() {
      _isSaving = true;
      _error = null;
    });
    try {
      await ref
          .read(e2eeServiceProvider)
          .setupRecoveryPin(widget.profile, pin);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _error = _cleanError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return AlertDialog(
      icon: Icon(Icons.lock_rounded, color: scheme.primary, size: 32),
      title: Text(
        widget.isChange ? 'Change Chat Recovery PIN' : 'Set Chat Recovery PIN',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Choose a 6-digit PIN to safely back up your end-to-end encryption key so you can read encrypted chats if you switch phones.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _pinController,
              enabled: !_isSaving,
              obscureText: _obscure,
              keyboardType: TextInputType.number,
              maxLength: 6,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                labelText: '6-digit PIN',
                counterText: '',
                suffixIcon: IconButton(
                  tooltip: _obscure ? 'Show PIN' : 'Hide PIN',
                  icon: Icon(
                    _obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _confirmController,
              enabled: !_isSaving,
              obscureText: _obscure,
              keyboardType: TextInputType.number,
              maxLength: 6,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(
                labelText: 'Confirm 6-digit PIN',
                counterText: '',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving
              ? null
              : () {
                  if (!widget.isChange) {
                    ref
                        .read(e2eeServiceProvider)
                        .dismissPinPromptForSession();
                  }
                  Navigator.of(context).pop(false);
                },
          child: Text(widget.isChange ? 'Cancel' : 'Remind Me Later'),
        ),
        FilledButton(
          onPressed: _isSaving ? null : _submit,
          child: _isSaving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Save Backup'),
        ),
      ],
    );
  }
}

class _RestoreRecoveryPinDialog extends ConsumerStatefulWidget {
  const _RestoreRecoveryPinDialog({required this.profile});

  final Profile profile;

  @override
  ConsumerState<_RestoreRecoveryPinDialog> createState() =>
      _RestoreRecoveryPinDialogState();
}

class _RestoreRecoveryPinDialogState
    extends ConsumerState<_RestoreRecoveryPinDialog> {
  final _pinController = TextEditingController();
  bool _obscure = true;
  bool _isBusy = false;
  String? _error;

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final pin = _pinController.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(pin)) {
      setState(() => _error = 'Enter your 6-digit numeric PIN.');
      return;
    }

    HapticFeedback.lightImpact();
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      await ref
          .read(e2eeServiceProvider)
          .restorePrivateKeyWithPin(widget.profile, pin);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _error = _cleanError(e);
        });
      }
    }
  }

  Future<void> _confirmResetKeys() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset Encryption Keys?'),
        content: const Text(
          'Generating new encryption keys lets you send new encrypted messages, but older encrypted messages from before this reset cannot be decrypted without your old PIN.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Reset Keys'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      await ref
          .read(e2eeServiceProvider)
          .resetIdentityKeys(widget.profile.id);
      ref.invalidate(currentProfileProvider);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isBusy = false;
          _error = _cleanError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return AlertDialog(
      icon: Icon(Icons.key_rounded, color: scheme.primary, size: 32),
      title: const Text('Restore Encrypted Chats'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter your 6-digit Chat Recovery PIN to unlock end-to-end encrypted messages on this device.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _pinController,
              enabled: !_isBusy,
              obscureText: _obscure,
              keyboardType: TextInputType.number,
              maxLength: 6,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              onSubmitted: (_) => _restore(),
              decoration: InputDecoration(
                labelText: '6-digit Recovery PIN',
                counterText: '',
                suffixIcon: IconButton(
                  tooltip: _obscure ? 'Show PIN' : 'Hide PIN',
                  icon: Icon(
                    _obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _isBusy ? null : _confirmResetKeys,
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  foregroundColor: scheme.error,
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('Forgot PIN? Reset Encryption Keys'),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isBusy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Later'),
        ),
        FilledButton(
          onPressed: _isBusy ? null : _restore,
          child: _isBusy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Unlock'),
        ),
      ],
    );
  }
}

String _cleanError(Object error) {
  final raw = error.toString();
  if (raw.startsWith('Invalid argument(s): ')) {
    return raw.substring('Invalid argument(s): '.length);
  }
  if (raw.startsWith('Bad state: ')) {
    return raw.substring('Bad state: '.length);
  }
  return raw;
}
