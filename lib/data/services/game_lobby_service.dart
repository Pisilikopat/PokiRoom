// lib/data/services/game_lobby_service.dart
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/puzzle/models/puzzle_config.dart';
import '../../features/quiz/models/quiz_config.dart';
import '../../features/quiz/models/quiz_question.dart';

class CanvasInvite {
  const CanvasInvite({
    required this.hostId,
    required this.hostNickname,
    required this.timestamp,
  });

  final String hostId;
  final String hostNickname;
  final DateTime timestamp;

  bool get isExpired =>
      DateTime.now().difference(timestamp) > const Duration(minutes: 5);
}

class QuizInvite {
  const QuizInvite({
    required this.hostId,
    required this.hostNickname,
    required this.config,
    required this.questions,
    required this.timestamp,
  });

  final String hostId;
  final String hostNickname;
  final QuizConfig config;
  final List<QuizQuestion> questions;
  final DateTime timestamp;

  bool get isExpired =>
      DateTime.now().difference(timestamp) > const Duration(minutes: 5);
}

class PuzzleInvite {
  const PuzzleInvite({
    required this.hostId,
    required this.hostNickname,
    required this.config,
    required this.timestamp,
  });

  final String hostId;
  final String hostNickname;
  final PuzzleConfig config;
  final DateTime timestamp;

  bool get isExpired =>
      DateTime.now().difference(timestamp) > const Duration(minutes: 5);
}

/// Tüm oyun lobileri ve canlı davetleri yöneten servis.
class GameLobbyService extends ChangeNotifier {
  GameLobbyService._();
  static final GameLobbyService instance = GameLobbyService._();

  final SupabaseClient _db = Supabase.instance.client;
  RealtimeChannel? _channel;
  String? _roomId;
  String? _myId;
  bool _disposed = false;

  CanvasInvite? _activeCanvasInvite;
  CanvasInvite? get activeCanvasInvite =>
      (_activeCanvasInvite?.isExpired ?? true) ? null : _activeCanvasInvite;

  bool _isPartnerInCanvas = false;
  String? _canvasPartnerNickname;
  DateTime? _lastCanvasPresence;
  Timer? _canvasExpiryTimer;
  Timer? _inviteExpiryTimer;

  bool get isCanvasActive {
    if (_isPartnerInCanvas && _lastCanvasPresence != null) {
      if (DateTime.now().difference(_lastCanvasPresence!) <
          const Duration(seconds: 15)) {
        return true;
      }
    }
    return _activeCanvasInvite != null && !_activeCanvasInvite!.isExpired;
  }

  String get canvasPartnerNickname {
    if (_activeCanvasInvite != null && !_activeCanvasInvite!.isExpired) {
      return _activeCanvasInvite!.hostNickname;
    }
    return _canvasPartnerNickname ?? 'Partnerin';
  }

  final StreamController<CanvasInvite> _canvasInviteEvents =
      StreamController<CanvasInvite>.broadcast();
  Stream<CanvasInvite> get onCanvasInvite => _canvasInviteEvents.stream;

  QuizInvite? _activeQuizInvite;
  QuizInvite? get activeQuizInvite =>
      (_activeQuizInvite?.isExpired ?? true) ? null : _activeQuizInvite;

  PuzzleInvite? _activePuzzleInvite;
  PuzzleInvite? get activePuzzleInvite =>
      (_activePuzzleInvite?.isExpired ?? true) ? null : _activePuzzleInvite;

  final StreamController<QuizInvite> _quizInviteEvents =
      StreamController<QuizInvite>.broadcast();
  Stream<QuizInvite> get onQuizInvite => _quizInviteEvents.stream;

  final StreamController<PuzzleInvite> _puzzleInviteEvents =
      StreamController<PuzzleInvite>.broadcast();
  Stream<PuzzleInvite> get onPuzzleInvite => _puzzleInviteEvents.stream;

  void _notifySafe() {
    if (!_disposed) notifyListeners();
  }

  void _scheduleInviteExpiryRefresh() {
    _inviteExpiryTimer?.cancel();
    _inviteExpiryTimer = Timer(const Duration(minutes: 5, seconds: 1), () {
      _notifySafe();
    });
  }

  void init(String roomId) {
    final uid = _db.auth.currentUser?.id;
    if (_roomId == roomId && _channel != null && _myId == uid) return;
    reset();
    _roomId = roomId;
    _myId = uid;

    final myKey = _myId ?? '';
    final channel = _db.channel(
      'room:$roomId:lobby',
      opts: RealtimeChannelConfig(key: myKey),
    );

    _channel = channel;
    channel
        .onBroadcast(event: 'quiz_invite', callback: _handleQuizInvite)
        .onBroadcast(event: 'quiz_cancel', callback: (p) => _handleCancel(p, clearQuizInvite))
        .onBroadcast(event: 'puzzle_invite', callback: _handlePuzzleInvite)
        .onBroadcast(event: 'puzzle_cancel', callback: (p) => _handleCancel(p, clearPuzzleInvite))
        .onBroadcast(event: 'canvas_invite', callback: _handleCanvasInvite)
        .onBroadcast(event: 'canvas_presence', callback: _handleCanvasPresence)
        .onBroadcast(event: 'canvas_cancel', callback: (p) => _handleCancel(p, clearCanvasInvite))
        .subscribe();
  }

  void _handleCancel(Map<String, dynamic> payload, VoidCallback clearFn) {
    final nested = payload['payload'];
    final data = nested is Map ? nested.cast<String, dynamic>() : payload;
    if (data['from'] == _myId) return;
    clearFn();
  }

  /// Oda kapanışında veya hesap çıkışında tüm davet ve kanal durumunu sıfırlar.
  void reset() {
    _canvasExpiryTimer?.cancel();
    _canvasExpiryTimer = null;
    _inviteExpiryTimer?.cancel();
    _inviteExpiryTimer = null;
    _disposeChannel();
    _roomId = null;
    _myId = null;
    _activeCanvasInvite = null;
    _activeQuizInvite = null;
    _activePuzzleInvite = null;
    _isPartnerInCanvas = false;
    _canvasPartnerNickname = null;
    _lastCanvasPresence = null;
    _notifySafe();
  }

  void _handleCanvasPresence(Map<String, dynamic> payload) {
    final nested = payload['payload'];
    final data = nested is Map ? nested.cast<String, dynamic>() : payload;

    final from = data['from'] as String?;
    if (from == _myId) return;

    final active = (data['active'] as bool?) ?? false;
    final nickname = (data['nickname'] as String?) ?? 'Partnerin';

    _isPartnerInCanvas = active;
    _canvasPartnerNickname = nickname;
    _lastCanvasPresence = active ? DateTime.now() : null;
    if (!active) {
      // Partner tuvalden çıkınca eski davet bayrağı 5 dakika asılı kalmasın
      _activeCanvasInvite = null;
    }

    _canvasExpiryTimer?.cancel();
    if (active) {
      _canvasExpiryTimer = Timer(const Duration(seconds: 15), () {
        _isPartnerInCanvas = false;
        _notifySafe();
      });
    }
    _notifySafe();
  }

  void _handleCanvasInvite(Map<String, dynamic> payload) {
    final nested = payload['payload'];
    final data = nested is Map ? nested.cast<String, dynamic>() : payload;

    final from = data['from'] as String?;
    if (from == _myId) return;

    try {
      final invite = CanvasInvite(
        hostId: from ?? '',
        hostNickname: (data['nickname'] as String?) ?? 'Partnerin',
        timestamp:
            DateTime.tryParse(data['timestamp'] as String? ?? '') ??
                DateTime.now(),
      );

      _activeCanvasInvite = invite;
      if (!_canvasInviteEvents.isClosed) _canvasInviteEvents.add(invite);
      _scheduleInviteExpiryRefresh();
      _notifySafe();
    } catch (_) {}
  }

  void _handleQuizInvite(Map<String, dynamic> payload) {
    final nested = payload['payload'];
    final data = nested is Map ? nested.cast<String, dynamic>() : payload;

    final from = data['from'] as String?;
    if (from == _myId) return; // Kendi gönderdiğimiz davet

    try {
      final configMap =
          (data['config'] as Map?)?.cast<String, dynamic>() ?? {};
      final questionsList = (data['questions'] as List?) ?? [];
      final questions = questionsList
          .map((q) =>
              QuizQuestion.fromJson((q as Map).cast<String, dynamic>()))
          .toList();

      final invite = QuizInvite(
        hostId: from ?? '',
        hostNickname: (data['nickname'] as String?) ?? 'Partnerin',
        config: QuizConfig.fromJson(configMap),
        questions: questions,
        timestamp:
            DateTime.tryParse(data['timestamp'] as String? ?? '') ??
                DateTime.now(),
      );

      _activeQuizInvite = invite;
      if (!_quizInviteEvents.isClosed) _quizInviteEvents.add(invite);
      _scheduleInviteExpiryRefresh();
      _notifySafe();
    } catch (_) {}
  }

  void _handlePuzzleInvite(Map<String, dynamic> payload) {
    final nested = payload['payload'];
    final data = nested is Map ? nested.cast<String, dynamic>() : payload;

    final from = data['from'] as String?;
    if (from == _myId) return; // Kendi gönderdiğimiz davet

    try {
      final configMap =
          (data['config'] as Map?)?.cast<String, dynamic>() ?? {};

      final invite = PuzzleInvite(
        hostId: from ?? '',
        hostNickname: (data['nickname'] as String?) ?? 'Partnerin',
        config: PuzzleConfig.fromJson(configMap),
        timestamp:
            DateTime.tryParse(data['timestamp'] as String? ?? '') ??
                DateTime.now(),
      );

      _activePuzzleInvite = invite;
      if (!_puzzleInviteEvents.isClosed) _puzzleInviteEvents.add(invite);
      _scheduleInviteExpiryRefresh();
      _notifySafe();
    } catch (_) {}
  }

  Future<void> notifyInCanvas({required bool active, String? myNickname}) async {
    final myId = _myId ?? _db.auth.currentUser?.id;
    final nick = myNickname ??
        (_db.auth.currentUser?.userMetadata?['nickname'] as String?) ??
        'Partnerin';
    final payload = {
      'from': myId,
      'nickname': nick,
      'active': active,
      'timestamp': DateTime.now().toIso8601String(),
    };

    await _channel?.sendBroadcastMessage(
      event: 'canvas_presence',
      payload: payload,
    );
  }

  Future<void> sendCanvasInvite(String myNickname) async {
    final myId = _myId ?? _db.auth.currentUser?.id;
    final payload = {
      'from': myId,
      'nickname': myNickname,
      'timestamp': DateTime.now().toIso8601String(),
    };

    await _channel?.sendBroadcastMessage(
      event: 'canvas_invite',
      payload: payload,
    );
  }

  Future<void> sendQuizInvite({
    required QuizConfig config,
    required List<QuizQuestion> questions,
    required String myNickname,
  }) async {
    final myId = _myId ?? _db.auth.currentUser?.id;
    final payload = {
      'from': myId,
      'nickname': myNickname,
      'config': config.toJson(),
      'questions': questions.map((q) => q.toJson()).toList(),
      'timestamp': DateTime.now().toIso8601String(),
    };

    await _channel?.sendBroadcastMessage(
      event: 'quiz_invite',
      payload: payload,
    );
  }

  Future<void> sendPuzzleInvite({
    required PuzzleConfig config,
    required String myNickname,
  }) async {
    final myId = _myId ?? _db.auth.currentUser?.id;
    final payload = {
      'from': myId,
      'nickname': myNickname,
      'config': config.toJson(),
      'timestamp': DateTime.now().toIso8601String(),
    };

    await _channel?.sendBroadcastMessage(
      event: 'puzzle_invite',
      payload: payload,
    );
  }

  void clearCanvasInvite() {
    _activeCanvasInvite = null;
    _notifySafe();
  }

  void clearQuizInvite() {
    _activeQuizInvite = null;
    _notifySafe();
  }

  void clearPuzzleInvite() {
    _activePuzzleInvite = null;
    _notifySafe();
  }

  void clearInvite() {
    clearCanvasInvite();
    clearQuizInvite();
    clearPuzzleInvite();
  }

  void _disposeChannel() {
    final ch = _channel;
    _channel = null;
    if (ch != null) {
      unawaited(_db.removeChannel(ch));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _canvasExpiryTimer?.cancel();
    _inviteExpiryTimer?.cancel();
    _disposeChannel();
    _canvasInviteEvents.close();
    _quizInviteEvents.close();
    _puzzleInviteEvents.close();
    super.dispose();
  }
}
