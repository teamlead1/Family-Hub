import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/auth/domain/profile.dart';
import '../../features/chats/domain/chat_message.dart';
import '../supabase/supabase_providers.dart';

enum E2eeStatus {
  uninitialized,
  ready,
  needsPinSetup,
  needsPinRestore,
  needsKeyReset,
}

class E2eeState {
  const E2eeState({
    this.status = E2eeStatus.uninitialized,
    this.userId,
    this.publicKeyBase64,
    this.hasCloudBackup = false,
    this.revision = 0,
  });

  final E2eeStatus status;
  final String? userId;
  final String? publicKeyBase64;
  final bool hasCloudBackup;
  final int revision;

  bool get hasLocalPrivateKey =>
      status == E2eeStatus.ready || status == E2eeStatus.needsPinSetup;

  E2eeState copyWith({
    E2eeStatus? status,
    String? userId,
    String? publicKeyBase64,
    bool? hasCloudBackup,
    int? revision,
  }) {
    return E2eeState(
      status: status ?? this.status,
      userId: userId ?? this.userId,
      publicKeyBase64: publicKeyBase64 ?? this.publicKeyBase64,
      hasCloudBackup: hasCloudBackup ?? this.hasCloudBackup,
      revision: revision ?? this.revision,
    );
  }
}

class EncryptedPayload {
  const EncryptedPayload({
    required this.ciphertextBase64,
    required this.nonceBase64,
    required this.keyVersion,
  });

  final String ciphertextBase64;
  final String nonceBase64;
  final int keyVersion;
}

final e2eeServiceProvider = Provider<E2eeService>((ref) {
  return E2eeService(ref.watch(supabaseClientProvider));
});

final e2eeStateProvider =
    StateNotifierProvider<E2eeStateNotifier, E2eeState>((ref) {
  return E2eeStateNotifier(ref.watch(e2eeServiceProvider));
});

class E2eeStateNotifier extends StateNotifier<E2eeState> {
  E2eeStateNotifier(this._service) : super(_service.state) {
    _sub = _service.stateStream.listen((next) {
      if (mounted) state = next;
    });
  }

  final E2eeService _service;
  StreamSubscription<E2eeState>? _sub;

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}

/// Manages X25519 identity keys, AES-256-GCM message & circle encryption,
/// group circle key wrapping, and PBKDF2 6-digit Recovery PIN key backup.
class E2eeService {
  E2eeService(this._client);

  static const int _pbkdf2Iterations = 100000;
  static const int _gcmMacLength = 16;
  static const String _dmHkdfInfo = 'family-hub-dm-v1';
  static const String _circleWrapHkdfInfo = 'family-hub-circle-wrap-v1';
  static const String _lockedFallbackText = '🔒 Encrypted message';
  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage(
    aOptions: AndroidOptions(),
  );

  final SupabaseClient _client;
  final X25519 _x25519 = X25519();
  final AesGcm _aesGcm = AesGcm.with256bits();
  final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  final Pbkdf2 _pbkdf2 = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: _pbkdf2Iterations,
    bits: 256,
  );
  final Random _random = Random.secure();

  final StreamController<E2eeState> _stateController =
      StreamController<E2eeState>.broadcast();
  E2eeState _state = const E2eeState();

  SimpleKeyPair? _identityKeyPair;
  Future<E2eeState>? _initInFlight;
  String? _initInFlightUserId;
  final Map<String, SecretKey> _dmKeyCache = {};
  final Map<String, SecretKey> _circleKeyCache = {};
  final Map<String, String> _memberPublicKeyCache = {};
  final Set<String> _syncedMemberSyncCircles = {};

  E2eeState get state => _state;
  Stream<E2eeState> get stateStream => _stateController.stream;

  void _emitState(E2eeState next) {
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  String _seedStorageKey(String userId) => 'e2ee_x25519_seed_$userId';
  String _circleStorageKey(String userId, String circleId, int version) =>
      'e2ee_circle_key_${userId}_${circleId}_v$version';

  List<int> _randomBytes(int length) =>
      List<int>.generate(length, (_) => _random.nextInt(256));

  Future<({String ciphertextBase64, String nonceBase64})> _encryptWithKey(
    SecretKey key,
    List<int> plainBytes,
  ) async {
    final nonce = _aesGcm.newNonce();
    final box = await _aesGcm.encrypt(plainBytes, secretKey: key, nonce: nonce);
    final combined = <int>[...box.cipherText, ...box.mac.bytes];
    return (
      ciphertextBase64: base64Encode(combined),
      nonceBase64: base64Encode(box.nonce),
    );
  }

  Future<List<int>> _decryptWithKey(
    SecretKey key,
    String ciphertextBase64,
    String nonceBase64,
  ) async {
    final combined = base64Decode(ciphertextBase64);
    final nonce = base64Decode(nonceBase64);
    if (combined.length < _gcmMacLength) {
      throw const FormatException('Ciphertext too short');
    }
    final cipherText = combined.sublist(0, combined.length - _gcmMacLength);
    final macBytes = combined.sublist(combined.length - _gcmMacLength);
    return _aesGcm.decrypt(
      SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes)),
      secretKey: key,
    );
  }

  Future<SecretKey> _derivePairwiseKey(
    SimpleKeyPair myKeyPair,
    String peerPublicKeyBase64,
    String info,
  ) async {
    final cacheKey = '$peerPublicKeyBase64:$info';
    final cached = _dmKeyCache[cacheKey];
    if (cached != null) return cached;

    final remotePub = SimplePublicKey(
      base64Decode(peerPublicKeyBase64.trim()),
      type: KeyPairType.x25519,
    );
    final shared = await _x25519.sharedSecretKey(
      keyPair: myKeyPair,
      remotePublicKey: remotePub,
    );
    final derived = await _hkdf.deriveKey(
      secretKey: shared,
      info: utf8.encode(info),
    );
    _dmKeyCache[cacheKey] = derived;
    return derived;
  }

  /// Clears in-memory cryptographic state on sign out while preserving
  /// per-user keys in Android Keystore-backed secure storage.
  void resetInMemorySession() {
    _identityKeyPair = null;
    _dmKeyCache.clear();
    _circleKeyCache.clear();
    _memberPublicKeyCache.clear();
    _syncedMemberSyncCircles.clear();
    _emitState(const E2eeState());
  }

  /// Initializes identity keys for [profile] without overwriting an existing
  /// remote identity key when logging in on a new device.
  Future<E2eeState> initializeForProfile(Profile profile) async {
    if (_state.userId == profile.id &&
        _identityKeyPair != null &&
        _state.status != E2eeStatus.uninitialized) {
      final hasBackup = profile.hasRecoveryPinBackup;
      if (hasBackup != _state.hasCloudBackup) {
        _emitState(
          _state.copyWith(
            hasCloudBackup: hasBackup,
            status: hasBackup ? E2eeStatus.ready : E2eeStatus.needsPinSetup,
            revision: _state.revision + 1,
          ),
        );
      }
      return _state;
    }

    if (_initInFlight != null && _initInFlightUserId == profile.id) {
      return _initInFlight!;
    }

    final future = _initializeForProfileImpl(profile);
    _initInFlight = future;
    _initInFlightUserId = profile.id;
    try {
      return await future;
    } finally {
      if (_initInFlight == future) {
        _initInFlight = null;
        _initInFlightUserId = null;
      }
    }
  }

  Future<E2eeState> _initializeForProfileImpl(Profile profile) async {

    _dmKeyCache.clear();
    _circleKeyCache.clear();
    _syncedMemberSyncCircles.clear();

    try {
      final seedB64 = await _secureStorage.read(key: _seedStorageKey(profile.id));
      if (seedB64 != null && seedB64.isNotEmpty) {
        final seed = base64Decode(seedB64);
        final pair = await _x25519.newKeyPairFromSeed(seed);
        final pub = await pair.extractPublicKey();
        final pubB64 = base64Encode(pub.bytes);
        _identityKeyPair = pair;

        if ((profile.publicKey ?? '').trim().isEmpty) {
          await _client
              .from('profiles')
              .update({'public_key': pubB64}).eq('id', profile.id);
        }

        final hasBackup = profile.hasRecoveryPinBackup;
        final next = E2eeState(
          status: hasBackup ? E2eeStatus.ready : E2eeStatus.needsPinSetup,
          userId: profile.id,
          publicKeyBase64: pubB64,
          hasCloudBackup: hasBackup,
          revision: _state.revision + 1,
        );
        _emitState(next);
        return next;
      }
    } catch (e) {
      debugPrint('E2EE local key load error: $e');
    }

    final remotePub = (profile.publicKey ?? '').trim();
    if (remotePub.isEmpty) {
      return _generateAndPublishIdentityKey(
        profile.id,
        clearCloudBackup: false,
      );
    }

    if (profile.hasRecoveryPinBackup) {
      final next = E2eeState(
        status: E2eeStatus.needsPinRestore,
        userId: profile.id,
        publicKeyBase64: remotePub,
        hasCloudBackup: true,
        revision: _state.revision + 1,
      );
      _emitState(next);
      return next;
    }

    final next = E2eeState(
      status: E2eeStatus.needsKeyReset,
      userId: profile.id,
      publicKeyBase64: remotePub,
      hasCloudBackup: false,
      revision: _state.revision + 1,
    );
    _emitState(next);
    return next;
  }

  Future<E2eeState> _generateAndPublishIdentityKey(
    String userId, {
    required bool clearCloudBackup,
  }) async {
    final pair = await _x25519.newKeyPair();
    final seed = await pair.extractPrivateKeyBytes();
    final pub = await pair.extractPublicKey();
    final pubB64 = base64Encode(pub.bytes);

    await _secureStorage.write(
      key: _seedStorageKey(userId),
      value: base64Encode(seed),
    );

    final updates = <String, dynamic>{'public_key': pubB64};
    if (clearCloudBackup) {
      updates['encrypted_private_key'] = null;
      updates['key_salt'] = null;
      updates['key_nonce'] = null;
    }

    await _client.from('profiles').update(updates).eq('id', userId);

    _identityKeyPair = pair;
    _dmKeyCache.clear();
    _circleKeyCache.clear();
    _syncedMemberSyncCircles.clear();

    final next = E2eeState(
      status: E2eeStatus.needsPinSetup,
      userId: userId,
      publicKeyBase64: pubB64,
      hasCloudBackup: false,
      revision: _state.revision + 1,
    );
    _emitState(next);
    return next;
  }

  /// Replaces lost identity keys when a user has neither the old device nor a PIN.
  Future<void> resetIdentityKeys(String userId) async {
    await _generateAndPublishIdentityKey(userId, clearCloudBackup: true);
  }

  /// Derives a wrapping key from a 6-digit [pin] (PBKDF2-HMAC-SHA256,
  /// 100,000 iterations) and saves an AES-256-GCM backup of the private key.
  Future<void> setupRecoveryPin(Profile profile, String pin) async {
    final trimmed = pin.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(trimmed)) {
      throw ArgumentError('Recovery PIN must be exactly 6 digits.');
    }

    if (_identityKeyPair == null || _state.userId != profile.id) {
      await initializeForProfile(profile);
    }
    final pair = _identityKeyPair;
    if (pair == null) {
      throw StateError('No local encryption key available to back up.');
    }

    final seed = await pair.extractPrivateKeyBytes();
    final pub = await pair.extractPublicKey();
    final pubB64 = base64Encode(pub.bytes);

    final salt = _randomBytes(16);
    final wrappingKey = await _pbkdf2.deriveKeyFromPassword(
      password: trimmed,
      nonce: salt,
    );
    final wrapped = await _encryptWithKey(wrappingKey, seed);

    await _client.from('profiles').update({
      'public_key': pubB64,
      'encrypted_private_key': wrapped.ciphertextBase64,
      'key_salt': base64Encode(salt),
      'key_nonce': wrapped.nonceBase64,
    }).eq('id', profile.id);

    _emitState(
      _state.copyWith(
        status: E2eeStatus.ready,
        publicKeyBase64: pubB64,
        hasCloudBackup: true,
        revision: _state.revision + 1,
      ),
    );
  }

  /// Restores the user's encrypted X25519 private key from [profile] using
  /// their 6-digit Recovery [pin] and persists it in `flutter_secure_storage`.
  Future<void> restorePrivateKeyWithPin(Profile profile, String pin) async {
    final trimmed = pin.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(trimmed)) {
      throw ArgumentError('Recovery PIN must be exactly 6 digits.');
    }
    if (!profile.hasRecoveryPinBackup) {
      throw StateError('No cloud key backup found for this account.');
    }

    final salt = base64Decode(profile.keySalt!);
    final wrappingKey = await _pbkdf2.deriveKeyFromPassword(
      password: trimmed,
      nonce: salt,
    );

    final List<int> seed;
    try {
      seed = await _decryptWithKey(
        wrappingKey,
        profile.encryptedPrivateKey!,
        profile.keyNonce!,
      );
    } on SecretBoxAuthenticationError {
      throw ArgumentError('Incorrect 6-digit Recovery PIN.');
    }

    final pair = await _x25519.newKeyPairFromSeed(seed);
    final pub = await pair.extractPublicKey();
    final pubB64 = base64Encode(pub.bytes);

    await _secureStorage.write(
      key: _seedStorageKey(profile.id),
      value: base64Encode(seed),
    );

    _identityKeyPair = pair;
    _dmKeyCache.clear();
    _circleKeyCache.clear();

    _emitState(
      E2eeState(
        status: E2eeStatus.ready,
        userId: profile.id,
        publicKeyBase64: pubB64,
        hasCloudBackup: true,
        revision: _state.revision + 1,
      ),
    );
  }

  /// Marks PIN setup skipped for this session without blocking messaging.
  void dismissPinPromptForSession() {
    if (_state.status == E2eeStatus.needsPinSetup) {
      _emitState(_state.copyWith(status: E2eeStatus.ready));
    }
  }

  Future<String?> _getPeerPublicKey(
    String peerUserId,
    Map<String, String?>? memberPublicKeys,
  ) async {
    final fromMembers = memberPublicKeys?[peerUserId]?.trim();
    if (fromMembers != null && fromMembers.isNotEmpty) {
      _memberPublicKeyCache[peerUserId] = fromMembers;
      return fromMembers;
    }
    final cached = _memberPublicKeyCache[peerUserId];
    if (cached != null && cached.isNotEmpty) return cached;

    try {
      final row = await _client
          .from('profiles')
          .select('public_key')
          .eq('id', peerUserId)
          .maybeSingle();
      final pub = (row?['public_key'] as String?)?.trim();
      if (pub != null && pub.isNotEmpty) {
        _memberPublicKeyCache[peerUserId] = pub;
        return pub;
      }
    } catch (_) {}
    return null;
  }

  /// Fetches and unwraps the Circle AES-256 key for [circleId] if available.
  Future<SecretKey?> getCircleKey(
    String circleId, {
    int keyVersion = 1,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return null;

    final cacheKey = '${userId}_${circleId}_v$keyVersion';
    final inMemory = _circleKeyCache[cacheKey];
    if (inMemory != null) return inMemory;

    try {
      final stored = await _secureStorage.read(
        key: _circleStorageKey(userId, circleId, keyVersion),
      );
      if (stored != null && stored.isNotEmpty) {
        final key = SecretKey(base64Decode(stored));
        _circleKeyCache[cacheKey] = key;
        return key;
      }
    } catch (_) {}

    final pair = _identityKeyPair;
    if (pair == null) return null;

    try {
      final row = await _client
          .from('circle_keys')
          .select('encrypted_circle_key, sender_public_key, nonce')
          .eq('circle_id', circleId)
          .eq('user_id', userId)
          .eq('key_version', keyVersion)
          .maybeSingle();
      if (row == null) return null;

      final wrappingKey = await _derivePairwiseKey(
        pair,
        row['sender_public_key'] as String,
        _circleWrapHkdfInfo,
      );
      final rawKeyBytes = await _decryptWithKey(
        wrappingKey,
        row['encrypted_circle_key'] as String,
        row['nonce'] as String,
      );
      final circleKey = SecretKey(rawKeyBytes);
      _circleKeyCache[cacheKey] = circleKey;
      await _secureStorage.write(
        key: _circleStorageKey(userId, circleId, keyVersion),
        value: base64Encode(rawKeyBytes),
      );
      _emitState(_state.copyWith(revision: _state.revision + 1));
      return circleKey;
    } catch (e) {
      debugPrint('Failed unwrapping circle key ($circleId v$keyVersion): $e');
      return null;
    }
  }

  /// Ensures a Circle Key exists for [circleId], generating and wrapping it
  /// for all circle members if none has been created yet.
  Future<SecretKey?> ensureCircleKeyForSend(
    String circleId, {
    int keyVersion = 1,
  }) async {
    final existing = await getCircleKey(circleId, keyVersion: keyVersion);
    if (existing != null) {
      await syncMissingMemberCircleKeys(circleId, keyVersion: keyVersion);
      return existing;
    }

    final userId = _client.auth.currentUser?.id;
    final pair = _identityKeyPair;
    final myPubB64 = _state.publicKeyBase64;
    if (userId == null || pair == null || myPubB64 == null) return null;

    var hasAnyKey = false;
    try {
      hasAnyKey = (await _client.rpc(
            'circle_has_any_key',
            params: {'p_circle_id': circleId, 'p_key_version': keyVersion},
          )) ==
          true;
    } catch (_) {
      // Fallback if RPC not yet installed: proceed safely.
    }

    if (hasAnyKey) {
      return null;
    }

    final rawCircleBytes = _randomBytes(32);
    final circleKey = SecretKey(rawCircleBytes);
    final cacheKey = '${userId}_${circleId}_v$keyVersion';
    _circleKeyCache[cacheKey] = circleKey;
    await _secureStorage.write(
      key: _circleStorageKey(userId, circleId, keyVersion),
      value: base64Encode(rawCircleBytes),
    );

    final memberRows = await _client
        .from('circle_members')
        .select('user_id, profiles(id, public_key)')
        .eq('circle_id', circleId);

    final recipients = <({String userId, String publicKey})>[];
    for (final row in memberRows as List) {
      final profile = row['profiles'] as Map<String, dynamic>?;
      final uid = row['user_id'] as String?;
      final pub = (profile?['public_key'] as String?)?.trim();
      if (uid != null && pub != null && pub.isNotEmpty) {
        recipients.add((userId: uid, publicKey: pub));
      }
    }
    if (!recipients.any((r) => r.userId == userId)) {
      recipients.add((userId: userId, publicKey: myPubB64));
    }

    await _wrapAndUploadCircleKey(
      circleId: circleId,
      keyVersion: keyVersion,
      rawCircleBytes: rawCircleBytes,
      myKeyPair: pair,
      myPubB64: myPubB64,
      recipients: recipients,
    );

    _emitState(_state.copyWith(revision: _state.revision + 1));
    return circleKey;
  }

  /// Automatically wraps the existing Circle Key for any new or upgraded
  /// circle member who has a `public_key` but no row in `public.circle_keys`.
  Future<void> syncMissingMemberCircleKeys(
    String circleId, {
    int keyVersion = 1,
  }) async {
    final pair = _identityKeyPair;
    final myPubB64 = _state.publicKeyBase64;
    if (pair == null || myPubB64 == null) return;

    final circleKey = await getCircleKey(circleId, keyVersion: keyVersion);
    if (circleKey == null) {
      if (!_syncedMemberSyncCircles.contains(circleId)) {
        _syncedMemberSyncCircles.add(circleId);
        await ensureCircleKeyForSend(circleId, keyVersion: keyVersion);
      }
      return;
    }

    try {
      final rawNeeders = await _client.rpc(
        'get_members_needing_circle_key',
        params: {'p_circle_id': circleId, 'p_key_version': keyVersion},
      );
      final needers = (rawNeeders as List?) ?? const [];
      if (needers.isEmpty) return;

      final recipients = <({String userId, String publicKey})>[];
      for (final row in needers.whereType<Map>()) {
        final uid = row['user_id'] as String?;
        final pub = (row['public_key'] as String?)?.trim();
        if (uid != null && pub != null && pub.isNotEmpty) {
          recipients.add((userId: uid, publicKey: pub));
        }
      }
      if (recipients.isEmpty) return;

      final rawBytes = await circleKey.extractBytes();
      await _wrapAndUploadCircleKey(
        circleId: circleId,
        keyVersion: keyVersion,
        rawCircleBytes: rawBytes,
        myKeyPair: pair,
        myPubB64: myPubB64,
        recipients: recipients,
      );
    } catch (_) {
      // Safe no-op before schema deployment or while offline.
    }
  }

  Future<void> _wrapAndUploadCircleKey({
    required String circleId,
    required int keyVersion,
    required List<int> rawCircleBytes,
    required SimpleKeyPair myKeyPair,
    required String myPubB64,
    required List<({String userId, String publicKey})> recipients,
  }) async {
    final rowsToUpsert = <Map<String, dynamic>>[];
    for (final recipient in recipients) {
      final wrappingKey = await _derivePairwiseKey(
        myKeyPair,
        recipient.publicKey,
        _circleWrapHkdfInfo,
      );
      final wrapped = await _encryptWithKey(wrappingKey, rawCircleBytes);
      rowsToUpsert.add({
        'circle_id': circleId,
        'user_id': recipient.userId,
        'encrypted_circle_key': wrapped.ciphertextBase64,
        'sender_public_key': myPubB64,
        'nonce': wrapped.nonceBase64,
        'key_version': keyVersion,
      });
    }

    if (rowsToUpsert.isNotEmpty) {
      await _client.from('circle_keys').upsert(
            rowsToUpsert,
            onConflict: 'circle_id,user_id,key_version',
            ignoreDuplicates: true,
          );
    }
  }

  /// Watches `public.circle_keys` so newly wrapped group keys take effect live.
  Stream<void> watchMyCircleKeys(String circleId) {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return const Stream<void>.empty();

    return _client
        .from('circle_keys')
        .stream(primaryKey: ['id'])
        .eq('circle_id', circleId)
        .asyncMap((rows) async {
          for (final row in rows) {
            final version = (row['key_version'] as num?)?.toInt() ?? 1;
            await getCircleKey(circleId, keyVersion: version);
          }
        });
  }

  Future<void> _tryRecoverIdentityBeforeSend() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return;
    try {
      final row = await _client
          .from('profiles')
          .select()
          .eq('id', userId)
          .maybeSingle();
      if (row != null) {
        await initializeForProfile(Profile.fromMap(row));
      }
    } catch (_) {}
  }

  /// Encrypts [plaintext] for either a 1-on-1 DM or Family Room group chat.
  /// Returns `null` only if encryption keys are unavailable (e.g. legacy peer
  /// without a `public_key`). Throws if local key needs PIN restore first.
  Future<EncryptedPayload?> encryptOutgoingText({
    required String circleId,
    required String plaintext,
    String? receiverId,
  }) async {
    if (plaintext.isEmpty) return null;

    if (_identityKeyPair == null && _state.status == E2eeStatus.uninitialized) {
      await _tryRecoverIdentityBeforeSend();
    }

    if (_state.status == E2eeStatus.needsPinRestore) {
      throw StateError(
        'Enter your 6-digit Recovery PIN before sending encrypted messages.',
      );
    }
    if (_state.status == E2eeStatus.needsKeyReset) {
      throw StateError(
        'Reset or restore your encryption key before sending messages.',
      );
    }

    final pair = _identityKeyPair;
    if (pair == null) return null;

    if (receiverId != null) {
      final peerPub = await _getPeerPublicKey(receiverId, null);
      if (peerPub == null || peerPub.isEmpty) {
        return null;
      }
      final sharedKey = await _derivePairwiseKey(pair, peerPub, _dmHkdfInfo);
      final encrypted = await _encryptWithKey(sharedKey, utf8.encode(plaintext));
      return EncryptedPayload(
        ciphertextBase64: encrypted.ciphertextBase64,
        nonceBase64: encrypted.nonceBase64,
        keyVersion: 1,
      );
    }

    final circleKey = await ensureCircleKeyForSend(circleId);
    if (circleKey == null) return null;
    final encrypted = await _encryptWithKey(circleKey, utf8.encode(plaintext));
    return EncryptedPayload(
      ciphertextBase64: encrypted.ciphertextBase64,
      nonceBase64: encrypted.nonceBase64,
      keyVersion: 1,
    );
  }

  /// Decrypts all `isEncrypted` messages in [rawMessages], keeping plaintext
  /// legacy messages untouched.
  Future<List<ChatMessage>> decryptMessages(
    List<ChatMessage> rawMessages, {
    required Map<String, String?> memberPublicKeys,
  }) async {
    final myUserId = _client.auth.currentUser?.id;
    final pair = _identityKeyPair;

    final result = <ChatMessage>[];
    for (final msg in rawMessages) {
      if (!msg.isEncrypted || msg.content.isEmpty) {
        result.add(msg);
        continue;
      }

      final nonce = msg.encryptionNonce;
      if (nonce == null || nonce.isEmpty) {
        result.add(msg.copyWith(content: _lockedFallbackText));
        continue;
      }

      try {
        SecretKey? messageKey;
        if (msg.receiverId != null) {
          if (pair == null || myUserId == null) {
            result.add(msg.copyWith(content: _lockedFallbackText));
            continue;
          }
          final peerId =
              msg.senderId == myUserId ? msg.receiverId! : msg.senderId;
          final peerPub = await _getPeerPublicKey(peerId, memberPublicKeys);
          if (peerPub != null && peerPub.isNotEmpty) {
            messageKey = await _derivePairwiseKey(pair, peerPub, _dmHkdfInfo);
          }
        } else {
          messageKey = await getCircleKey(
            msg.circleId,
            keyVersion: msg.keyVersion,
          );
        }

        if (messageKey == null) {
          result.add(msg.copyWith(content: _lockedFallbackText));
          continue;
        }

        final clearBytes = await _decryptWithKey(
          messageKey,
          msg.content,
          nonce,
        );
        result.add(msg.copyWith(content: utf8.decode(clearBytes)));
      } catch (_) {
        result.add(msg.copyWith(content: _lockedFallbackText));
      }
    }
    return result;
  }
}
