// lib/features/puzzle/logic/puzzle_sync.dart
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class PuzzlePieceMove {
  const PuzzlePieceMove({
    required this.slotIndex,
    required this.pieceIndex,
    required this.byUserId,
  });

  final int slotIndex;
  final int pieceIndex;
  final String byUserId;
}

/// Supabase Realtime üzerinden iki oyuncu arasındaki canlı puzzle senkronizasyonu.
class PuzzleSync {
  PuzzleSync({
    required this.roomId,
    required this.myId,
    SupabaseClient? client,
  }) : _db = client ?? Supabase.instance.client {
    _initChannel();
  }

  final String roomId;
  final String myId;
  final SupabaseClient _db;

  RealtimeChannel? _channel;
  bool _disposed = false;
  bool _everSawPartner = false;
  bool _completed = false;
  Timer? _abandonDebounce;

  final ValueNotifier<bool> partnerPresent = ValueNotifier(false);
  final StreamController<PuzzlePieceMove> _moveController =
      StreamController<PuzzlePieceMove>.broadcast();
  final StreamController<void> _restartController =
      StreamController<void>.broadcast();
  final StreamController<void> _abandonController =
      StreamController<void>.broadcast();

  Stream<PuzzlePieceMove> get onPiecePlaced => _moveController.stream;
  Stream<void> get onRestart => _restartController.stream;
  Stream<void> get onAbandon => _abandonController.stream;

  void setCompleted(bool completed) {
    _completed = completed;
    if (completed) {
      _abandonDebounce?.cancel();
    }
  }

  Map<String, dynamic> _unwrap(Map<String, dynamic> payload) {
    final nested = payload['payload'];
    return nested is Map ? nested.cast<String, dynamic>() : payload;
  }

  void _initChannel() {
    final chan = _db.channel(
      'room:$roomId:puzzle',
      opts: RealtimeChannelConfig(key: myId),
    );
    _channel = chan;

    chan.onPresenceSync((_) => _checkPresence());

    chan.onBroadcast(event: 'piece_placed', callback: (payload) {
      if (_disposed) return;
      final data = _unwrap(payload);
      final by = data['byUserId'] as String?;
      if (by == myId) return;

      final slot = (data['slotIndex'] as num?)?.toInt();
      final piece = (data['pieceIndex'] as num?)?.toInt();
      if (slot != null && piece != null && !_moveController.isClosed) {
        _moveController.add(PuzzlePieceMove(
          slotIndex: slot,
          pieceIndex: piece,
          byUserId: by ?? '',
        ));
      }
    });

    chan.onBroadcast(event: 'puzzle_restart', callback: (payload) {
      if (_disposed) return;
      final data = _unwrap(payload);
      final by = data['byUserId'] as String?;
      if (by == myId) return;
      if (!_restartController.isClosed) {
        _restartController.add(null);
      }
    });

    chan.onBroadcast(event: 'puzzle_abandon', callback: (payload) {
      if (_disposed || _completed) return;
      final data = _unwrap(payload);
      final by = data['byUserId'] as String?;
      if (by == myId) return;
      if (!_abandonController.isClosed) {
        _abandonController.add(null);
      }
    });

    chan.subscribe((status, [error]) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        chan.track({
          'user_id': myId,
          'online_at': DateTime.now().toUtc().toIso8601String(),
        });
      }
    });
  }

  void _checkPresence() {
    if (_disposed || _channel == null || _completed) return;
    final presences = _channel!.presenceState();
    var hasPartner = false;
    for (final state in presences) {
      if (state.key != myId && state.presences.isNotEmpty) {
        hasPartner = true;
        break;
      }
    }

    if (hasPartner) {
      _everSawPartner = true;
      _abandonDebounce?.cancel();
    } else if (_everSawPartner && !hasPartner) {
      _abandonDebounce?.cancel();
      _abandonDebounce = Timer(const Duration(milliseconds: 1600), () {
        if (!_disposed &&
            !_completed &&
            !partnerPresent.value &&
            !_abandonController.isClosed) {
          _abandonController.add(null);
        }
      });
    }

    partnerPresent.value = hasPartner;
  }

  void _send(String event, Map<String, dynamic> payload) {
    if (_disposed || _channel == null) return;
    _channel!
        .sendBroadcastMessage(event: event, payload: payload)
        .then<void>((_) {}, onError: (_) {});
  }

  void sendPiecePlaced({required int slotIndex, required int pieceIndex}) {
    _send('piece_placed', {
      'slotIndex': slotIndex,
      'pieceIndex': pieceIndex,
      'byUserId': myId,
    });
  }

  void sendRestart() {
    setCompleted(false);
    _send('puzzle_restart', {'byUserId': myId});
  }

  void sendAbandon() {
    _send('puzzle_abandon', {'byUserId': myId});
  }

  void dispose() {
    _disposed = true;
    _abandonDebounce?.cancel();
    partnerPresent.dispose();
    _moveController.close();
    _restartController.close();
    _abandonController.close();
    _channel?.untrack();
    final ch = _channel;
    _channel = null;
    if (ch != null) {
      _db.removeChannel(ch);
    }
  }
}
