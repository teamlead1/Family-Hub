import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/network/connectivity_providers.dart';
import '../../../core/security/e2ee_service.dart';
import '../../../core/supabase/supabase_providers.dart';
import '../../auth/presentation/auth_providers.dart';
import '../domain/chat_message.dart';
import 'chat_repository.dart';

enum OutboxStatus {
  pending,
  sending,
  failed,
}

/// Persisted outgoing text message queued for FIFO delivery + E2EE on reconnect.
class OutboxMessage {
  const OutboxMessage({
    required this.localId,
    required this.circleId,
    required this.senderId,
    this.dmPeerId,
    required this.text,
    this.replyToId,
    required this.createdAt,
    this.status = OutboxStatus.pending,
    this.retryCount = 0,
    this.lastError,
  });

  final String localId;
  final String circleId;
  final String senderId;
  final String? dmPeerId;
  final String text;
  final String? replyToId;
  final DateTime createdAt;
  final OutboxStatus status;
  final int retryCount;
  final String? lastError;

  bool get isFailed => status == OutboxStatus.failed;

  OutboxMessage copyWith({
    OutboxStatus? status,
    int? retryCount,
    String? lastError,
    bool clearError = false,
  }) {
    return OutboxMessage(
      localId: localId,
      circleId: circleId,
      senderId: senderId,
      dmPeerId: dmPeerId,
      text: text,
      replyToId: replyToId,
      createdAt: createdAt,
      status: status ?? this.status,
      retryCount: retryCount ?? this.retryCount,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }

  /// Converts this outbox entry into an optimistic [ChatMessage] for timeline UI.
  ChatMessage toChatMessage() {
    return ChatMessage(
      id: 'outbox_$localId',
      circleId: circleId,
      senderId: senderId,
      receiverId: dmPeerId,
      content: text,
      isEncrypted: false,
      isRead: false,
      createdAt: createdAt,
    );
  }

  factory OutboxMessage.fromMap(Map<String, dynamic> map) {
    final rawStatus = (map['status'] as String?) ?? 'pending';
    final status = OutboxStatus.values.firstWhere(
      (s) => s.name == rawStatus,
      orElse: () => OutboxStatus.pending,
    );
    return OutboxMessage(
      localId: map['localId'] as String,
      circleId: map['circleId'] as String,
      senderId: map['senderId'] as String,
      dmPeerId: map['dmPeerId'] as String?,
      text: (map['text'] as String?) ?? '',
      replyToId: map['replyToId'] as String?,
      createdAt: DateTime.parse(map['createdAt'] as String).toLocal(),
      status: status,
      retryCount: (map['retryCount'] as num?)?.toInt() ?? 0,
      lastError: map['lastError'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'localId': localId,
      'circleId': circleId,
      'senderId': senderId,
      'dmPeerId': dmPeerId,
      'text': text,
      'replyToId': replyToId,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'status': status.name,
      'retryCount': retryCount,
      'lastError': lastError,
    };
  }
}

final chatRepositoryDirectProvider = Provider<ChatRepository>((ref) {
  return ChatRepository(
    ref.watch(supabaseClientProvider),
    ref.watch(e2eeServiceProvider),
  );
});

final offlineOutboxServiceProvider = Provider<OfflineOutboxService>((ref) {
  final service = OfflineOutboxService(
    Hive.box<dynamic>(OfflineOutboxService.boxName),
    ref.watch(supabaseClientProvider),
    (item) => ref.read(chatRepositoryDirectProvider).sendMessage(
          circleId: item.circleId,
          content: item.text,
          receiverId: item.dmPeerId,
          enqueueIfOffline: false,
        ),
  );
  ref.onDispose(service.dispose);
  return service;
});

final offlineOutboxStreamProvider = StreamProvider<List<OutboxMessage>>((ref) {
  return ref.watch(offlineOutboxServiceProvider).watchAll();
});

/// Queued/failed outbox messages scoped to a specific circle and optional DM peer.
final roomOutboxMessagesProvider = Provider.family<List<OutboxMessage>,
    ({String circleId, String? peerUserId})>((ref, args) {
  final currentUserId = ref.watch(currentUserProvider)?.id;
  final all = ref.watch(offlineOutboxStreamProvider).valueOrNull ??
      ref.watch(offlineOutboxServiceProvider).currentItems;
  return all.where((item) {
    if (currentUserId != null && item.senderId != currentUserId) return false;
    if (item.circleId != args.circleId) return false;
    return args.peerUserId == null
        ? item.dmPeerId == null
        : item.dmPeerId == args.peerUserId;
  }).toList(growable: false);
});

/// Persists offline outgoing messages in Hive (`offline_outbox`) and flushes them
/// sequentially through the encrypted [ChatRepository] pipeline on reconnection.
class OfflineOutboxService {
  OfflineOutboxService(
    this._box,
    this._client,
    this._sendExecutor, {
    Connectivity? connectivity,
  }) : _connectivity = connectivity ?? Connectivity() {
    _recoverStaleSending();
    _connectivitySub = _connectivity.onConnectivityChanged.listen((results) {
      if (hasNetworkConnection(results)) {
        unawaited(flushPending());
      }
    });
    _updatePeriodicTimer();
  }

  static const String boxName = 'offline_outbox';
  static const int maxAutoRetries = 3;
  static const Duration _periodicFlushInterval = Duration(seconds: 15);

  final Box<dynamic> _box;
  final SupabaseClient _client;
  final Future<void> Function(OutboxMessage item) _sendExecutor;
  final Connectivity _connectivity;
  final Random _random = Random.secure();

  final StreamController<List<OutboxMessage>> _controller =
      StreamController<List<OutboxMessage>>.broadcast();
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _periodicTimer;
  List<OutboxMessage> _items = const [];
  bool _isFlushing = false;

  List<OutboxMessage> get currentItems => _items;

  Stream<List<OutboxMessage>> watchAll() async* {
    yield _items;
    yield* _controller.stream;
  }

  String _generateUuidV4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int v) => v.toRadixString(16).padLeft(2, '0');
    final b = bytes.map(hex).join();
    return '${b.substring(0, 8)}-${b.substring(8, 12)}-'
        '${b.substring(12, 16)}-${b.substring(16, 20)}-${b.substring(20, 32)}';
  }

  void _recoverStaleSending() {
    final loaded = _readFromBox();
    var mutated = false;
    final recovered = <OutboxMessage>[];
    for (final item in loaded) {
      if (item.status == OutboxStatus.sending) {
        final reset = item.copyWith(status: OutboxStatus.pending);
        unawaited(_box.put(reset.localId, jsonEncode(reset.toJson())));
        recovered.add(reset);
        mutated = true;
      } else {
        recovered.add(item);
      }
    }
    _items = recovered;
    if (mutated) {
      _emit(_items);
    }
  }

  List<OutboxMessage> _readFromBox() {
    final items = <OutboxMessage>[];
    for (final key in _box.keys) {
      final raw = _box.get(key);
      if (raw is! String || raw.isEmpty) continue;
      try {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        items.add(OutboxMessage.fromMap(decoded));
      } catch (_) {}
    }
    items.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return items;
  }

  void _emit(List<OutboxMessage> items) {
    _items = List<OutboxMessage>.unmodifiable(items);
    if (!_controller.isClosed) {
      _controller.add(_items);
    }
    _updatePeriodicTimer();
  }

  void _updatePeriodicTimer() {
    final hasPending = _items.any((i) => i.status == OutboxStatus.pending);
    if (hasPending) {
      _periodicTimer ??= Timer.periodic(_periodicFlushInterval, (_) {
        unawaited(flushPending());
      });
    } else {
      _periodicTimer?.cancel();
      _periodicTimer = null;
    }
  }

  Future<void> _saveItem(OutboxMessage item) async {
    await _box.put(item.localId, jsonEncode(item.toJson()));
    final next = _readFromBox();
    _emit(next);
  }

  /// Adds a message to `offline_outbox` for automatic FIFO delivery.
  Future<OutboxMessage> enqueue({
    required String circleId,
    required String senderId,
    required String text,
    String? dmPeerId,
    String? replyToId,
    DateTime? createdAt,
  }) async {
    final item = OutboxMessage(
      localId: _generateUuidV4(),
      circleId: circleId,
      senderId: senderId,
      dmPeerId: dmPeerId,
      text: text,
      replyToId: replyToId,
      createdAt: createdAt ?? DateTime.now(),
      status: OutboxStatus.pending,
      retryCount: 0,
    );
    await _saveItem(item);
    return item;
  }

  /// Removes a queued or failed outbox message.
  Future<void> remove(String localId) async {
    await _box.delete(localId);
    _emit(_readFromBox());
  }

  /// Clears all outbox items (e.g., on sign-out).
  Future<void> clearAll() async {
    await _box.clear();
    _emit(const []);
  }

  /// Retries a specific `failed` message immediately.
  Future<void> retryMessage(String localId) async {
    final target = _items.where((i) => i.localId == localId).firstOrNull;
    if (target == null) return;
    await _saveItem(
      target.copyWith(
        status: OutboxStatus.pending,
        retryCount: 0,
        clearError: true,
      ),
    );
    await flushPending();
  }

  /// Flushes all pending outbox items sequentially in FIFO order.
  Future<void> flushPending() async {
    if (_isFlushing) return;
    final currentUserId = _client.auth.currentUser?.id;
    if (currentUserId == null) return;

    final pendingQueue = _items
        .where(
          (i) =>
              i.senderId == currentUserId && i.status == OutboxStatus.pending,
        )
        .toList(growable: false);
    if (pendingQueue.isEmpty) return;

    final connectivityResults = await _connectivity.checkConnectivity();
    if (!hasNetworkConnection(connectivityResults)) return;

    _isFlushing = true;
    try {
      for (final item in pendingQueue) {
        if (_client.auth.currentUser?.id != currentUserId) break;
        final latest =
            _items.where((i) => i.localId == item.localId).firstOrNull;
        if (latest == null || latest.status != OutboxStatus.pending) continue;

        await _saveItem(
          latest.copyWith(status: OutboxStatus.sending, clearError: true),
        );

        try {
          await _sendExecutor(latest);
          await _box.delete(latest.localId);
          _emit(_readFromBox());
        } catch (e) {
          final nextRetry = latest.retryCount + 1;
          final isNetwork = isOfflineError(e);
          final isAuthOrPinBlock = e is StateError;
          final permanentlyFailed =
              isAuthOrPinBlock || nextRetry >= maxAutoRetries;

          final errorLabel = e is StateError
              ? e.message
              : (isNetwork ? 'Waiting to reconnect' : 'Failed to send');

          await _saveItem(
            latest.copyWith(
              status:
                  permanentlyFailed ? OutboxStatus.failed : OutboxStatus.pending,
              retryCount: nextRetry,
              lastError: errorLabel,
            ),
          );

          if (isNetwork && !permanentlyFailed) {
            // Preserve strict FIFO ordering until connectivity stabilizes.
            break;
          }
        }
      }
    } finally {
      _isFlushing = false;
      _updatePeriodicTimer();
    }
  }

  /// Triggers a flush check when the app returns to the foreground.
  void handleLifecycleChange(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(flushPending());
    }
  }

  void dispose() {
    _connectivitySub?.cancel();
    _periodicTimer?.cancel();
    _controller.close();
  }
}
