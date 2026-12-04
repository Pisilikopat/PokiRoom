// lib/features/quiz/logic/quiz_sync.dart
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'quiz_game_controller.dart';
import '../models/quiz_mode.dart';
import '../models/quiz_side.dart';

/// `room:$roomId:quiz` kanalı üzerinden iki oyuncu arasındaki canlı oyun senkronizasyonu.
class QuizSync {
  QuizSync({
    required this.roomId,
    required this.myId,
    required this.isHost,
    SupabaseClient? client,
  }) : _db = client ?? Supabase.instance.client;

  final String roomId;
  final String myId;
  final bool isHost;
  final SupabaseClient _db;

  RealtimeChannel? _channel;
  QuizGameController? _controller;
  bool _disposed = false;
  bool _everSawPartner = false;
  bool _gameFinished = false;
  int _lastRevealedRoundSent = -1;
  Timer? _abandonDebounce;

  final ValueNotifier<bool> partnerPresent = ValueNotifier(false);

  final StreamController<void> _abandonEvents =
      StreamController<void>.broadcast();
  Stream<void> get onAbandon => _abandonEvents.stream;

  void markGameFinished() {
    _gameFinished = true;
    _abandonDebounce?.cancel();
  }

  void attach(QuizGameController controller) {
    _controller = controller;
    _channel = _db.channel(
      'room:$roomId:quiz',
      opts: RealtimeChannelConfig(key: myId),
    );

    _channel!
        .onPresenceSync((_) => _checkPresence())
        .onBroadcast(event: 'quiz_move', callback: _onRemoteMove)
        .onBroadcast(event: 'quiz_reveal', callback: _onRemoteReveal)
        .onBroadcast(event: 'quiz_advance', callback: _onRemoteAdvance)
        .onBroadcast(event: 'quiz_abandon', callback: _onRemoteAbandon)
        .onBroadcast(event: 'quiz_finish', callback: _onRemoteFinish)
        .subscribe((status, error) async {
      if (status == RealtimeSubscribeStatus.subscribed) {
        await _channel?.track({'here': true, 'host': isHost});
      }
    });
  }

  void _checkPresence() {
    if (_disposed || _gameFinished) return;
    final presences = _channel?.presenceState() ?? [];
    var partnerHere = false;
    for (final state in presences) {
      if (state.key != myId && state.presences.isNotEmpty) {
        partnerHere = true;
        break;
      }
    }

    if (partnerHere) {
      _everSawPartner = true;
      _abandonDebounce?.cancel();
    } else if (_everSawPartner && !partnerHere) {
      // Kısa ağ dalgalanmalarında veya normal oyun bitiminde hemen çıkış sayma.
      _abandonDebounce?.cancel();
      _abandonDebounce = Timer(const Duration(milliseconds: 1600), () {
        if (!_disposed &&
            !_gameFinished &&
            !partnerPresent.value &&
            !_abandonEvents.isClosed) {
          _abandonEvents.add(null);
        }
      });
    }

    partnerPresent.value = partnerHere;
  }

  // ------------------------------------------------------------- Gönderme

  /// Kendi seçimimi kilitlediğimde partnerime haber ver
  void sendLock({required int option}) {
    final c = _controller;
    if (c == null || _channel == null || _disposed) return;
    final mode = c.config.mode;
    final round = c.engine.index;

    if (mode == QuizMode.readMyMind) {
      if (c.engine.chooser == QuizSide.me) {
        _send('quiz_move', {'action': 'lock_choice', 'round': round});
      } else {
        _send('quiz_move',
            {'action': 'lock_guess', 'option': option, 'round': round});
      }
    } else {
      _send('quiz_move', {'action': 'lock_answer', 'round': round});
    }
  }

  /// İki taraf da kilitleyince gizli şıkkı açığa çıkar
  void sendReveal({required int option}) {
    final c = _controller;
    if (c == null || _disposed) return;
    final round = c.engine.index;
    if (_lastRevealedRoundSent == round) return;
    _lastRevealedRoundSent = round;
    _send('quiz_reveal', {'option': option, 'round': round});
  }

  /// Sıradaki soruya geç
  void sendAdvance() {
    final round = _controller?.engine.index;
    _send('quiz_advance', {if (round != null) 'round': round});
  }

  /// Oyun tamamlandı bildirimi (normal bitişi terk sanmayı engeller)
  void sendFinish() {
    _gameFinished = true;
    _abandonDebounce?.cancel();
    _send('quiz_finish', {});
  }

  /// Oyundan ayrılma bildirimi
  void sendAbandon() {
    _send('quiz_abandon', {'reason': 'player_left'});
  }

  void _send(String event, Map<String, dynamic> payload) {
    if (_disposed || _channel == null) return;
    _channel!
        .sendBroadcastMessage(
            event: event, payload: {...payload, 'from': myId})
        .then<void>((_) {}, onError: (_) {});
  }

  // ----------------------------------------------------------- Karşılama

  Map<String, dynamic> _unwrap(Map<String, dynamic> payload) {
    final nested = payload['payload'];
    return nested is Map ? nested.cast<String, dynamic>() : payload;
  }

  void _onRemoteMove(Map<String, dynamic> payload) {
    final c = _controller;
    if (c == null || _disposed || _gameFinished) return;

    final data = _unwrap(payload);
    if (data['from'] == myId) return;
    final round = data['round'] as int?;
    if (round != null && round != c.engine.index) return;

    final action = data['action'] as String?;
    final option = data['option'] as int?;

    try {
      if (action == 'lock_choice') {
        c.engine.lockChoice(QuizSide.partner);
        c.notifyExternalChange();
      } else if (action == 'lock_guess') {
        if (option != null) {
          c.engine.lockGuess(QuizSide.partner, option);
          if (c.engine.chooser == QuizSide.me && c.selection != null) {
            sendReveal(option: c.selection!);
          }
          c.notifyExternalChange();
        }
      } else if (action == 'lock_answer') {
        c.engine.lockAnswer(QuizSide.partner);
        if (c.engine.hasLocked(QuizSide.me) && c.selection != null) {
          sendReveal(option: c.selection!);
        }
        c.notifyExternalChange();
      }
    } catch (_) {}
  }

  void _onRemoteReveal(Map<String, dynamic> payload) {
    final c = _controller;
    if (c == null || _disposed || _gameFinished) return;

    final data = _unwrap(payload);
    if (data['from'] == myId) return;
    final round = data['round'] as int?;
    if (round != null && round != c.engine.index) return;

    final option = data['option'] as int?;
    if (option == null) return;

    try {
      if (c.config.mode == QuizMode.readMyMind) {
        c.engine.reveal(option);
      } else {
        c.engine.revealPick(QuizSide.partner, option);
        if (c.engine.hasLocked(QuizSide.me) && c.selection != null) {
          sendReveal(option: c.selection!);
        }
      }
      c.notifyExternalChange();
    } catch (_) {}
  }

  void _onRemoteAdvance(Map<String, dynamic> payload) {
    final c = _controller;
    if (c == null || _disposed || _gameFinished) return;

    final data = _unwrap(payload);
    if (data['from'] == myId) return;

    c.handleRemoteAdvance();
  }

  void _onRemoteFinish(Map<String, dynamic> payload) {
    final data = _unwrap(payload);
    if (data['from'] == myId) return;
    markGameFinished();
  }

  void _onRemoteAbandon(Map<String, dynamic> payload) {
    final data = _unwrap(payload);
    if (data['from'] == myId || _gameFinished) return;

    if (!_disposed && !_abandonEvents.isClosed) {
      _abandonEvents.add(null);
    }
  }

  void dispose() {
    _disposed = true;
    _abandonDebounce?.cancel();
    _abandonEvents.close();
    partnerPresent.dispose();
    if (_channel != null) {
      _db.removeChannel(_channel!);
      _channel = null;
    }
  }
}
