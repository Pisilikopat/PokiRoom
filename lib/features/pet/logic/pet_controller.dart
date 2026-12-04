// lib/features/pet/logic/pet_controller.dart

import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/pet_event.dart';
import '../models/pet_state.dart';
import 'pet_math.dart';
import 'pet_sync.dart';
import 'pet_vibrator.dart';

class PetController extends ChangeNotifier {
  PetController({
    required this.roomId,
    required this.myId,
    this.myNickname = 'Sen',
    this.partnerNickname = 'Partnerin',
  }) {
    _init();
  }

  final String roomId;
  final String myId;
  String myNickname;
  String partnerNickname;
  final Map<String, String> _userNicknames = {};

  PetState? _state;
  PetState? get state => _state;

  PetStats _stats = const PetStats(hunger: 70, affection: 70, energy: 80);
  PetStats get stats => _stats;

  bool _loading = true;
  bool get loading => _loading;

  String? _error;
  String? get error => _error;

  // Anlık yerel animasyon durumları
  bool _isGrooming = false;
  bool get isGrooming => _isGrooming;

  bool _isMeowing = false;
  bool get isMeowing => _isMeowing;

  String? _speechBubble;
  String? get speechBubble => _speechBubble;

  // Efekt tetikleyici sayaçları (EffectsLayer dinler)
  int _heartBurstCount = 0;
  int get heartBurstCount => _heartBurstCount;

  int _sparkleCount = 0;
  int get sparkleCount => _sparkleCount;

  double _actionProgress = 0.0;
  double get actionProgress => _actionProgress;

  List<PetEvent> _history = [];
  List<PetEvent> get history => _history;
  bool _historyLoading = false;
  bool get historyLoading => _historyLoading;

  PetSync? _sync;
  Timer? _ticker;
  Timer? _groomTimer;
  Timer? _groomEndTimer;
  Timer? _meowTimer;
  Timer? _meowEndTimer;
  Timer? _speechBubbleTimer;
  Timer? _actionSafetyTimer;
  bool _disposed = false;
  bool _isActionFinishing = false;
  final math.Random _random = math.Random();

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _init() {
    _sync = PetSync(
      roomId: roomId,
      myId: myId,
      onRemoteUpdate: _onRemoteState,
      onEffectReceived: (effect, fromId) => _onRemoteEffect(effect),
    );

    _fetchPet();
    _fetchUserNicknames();
    _startTicker();
    _scheduleAutonomousGroom();
    _scheduleAutonomousMeow();
  }

  Future<void> _fetchUserNicknames() async {
    try {
      final client = Supabase.instance.client;
      final roomRes = await client
          .from('rooms')
          .select('user1_id, user2_id')
          .eq('id', roomId)
          .maybeSingle();
      if (_disposed) return;

      if (roomRes != null) {
        final u1 = roomRes['user1_id'] as String?;
        final u2 = roomRes['user2_id'] as String?;
        final ids = [u1, u2].whereType<String>().toList();
        if (ids.isNotEmpty) {
          final usersRes = await client
              .from('users')
              .select('id, nickname')
              .inFilter('id', ids);
          if (_disposed) return;

          for (final u in usersRes) {
            final uid = u['id'] as String;
            final nick = (u['nickname'] as String?)?.trim();
            if (nick != null && nick.isNotEmpty) {
              _userNicknames[uid] = nick;
              if (uid == myId) {
                myNickname = nick;
              } else {
                partnerNickname = nick;
              }
            }
          }
          _safeNotify();
        }
      }
    } catch (_) {}
  }

  Future<void> _fetchPet() async {
    try {
      _loading = true;
      _safeNotify();

      final client = Supabase.instance.client;
      // 1) Atomik RPC dene
      try {
        final res =
            await client.rpc('pet_get_or_create', params: {'p_room_id': roomId});
        if (_disposed) return;
        if (res != null && res is Map) {
          _state = PetState.fromMap(res.cast<String, dynamic>());
        }
      } catch (_) {
        // Fallback: doğrudan select / upsert dene
        final data = await client
            .from('room_pets')
            .select()
            .eq('room_id', roomId)
            .maybeSingle();
        if (_disposed) return;

        if (data != null) {
          _state = PetState.fromMap(data);
        } else {
          final inserted = await client
              .from('room_pets')
              .upsert({
                'room_id': roomId,
                'pet_name': 'Mırnav',
                'hunger': 70,
                'affection': 70,
                'energy': 80,
                'stats_updated_at': DateTime.now().toUtc().toIso8601String(),
              }, onConflict: 'room_id')
              .select()
              .single();
          if (_disposed) return;
          _state = PetState.fromMap(inserted);
        }
      }

      _error = null;
    } catch (e) {
      _error = 'Kedi durumu yüklenemedi: $e';
    } finally {
      if (!_disposed) {
        _loading = false;
        _updateStats();
        _safeNotify();
      }
    }
  }

  Future<List<PetEvent>> fetchHistory() async {
    try {
      _historyLoading = true;
      _safeNotify();

      final client = Supabase.instance.client;
      final res = await client
          .from('pet_events')
          .select()
          .eq('room_id', roomId)
          .order('created_at', ascending: false)
          .limit(50);

      if (!_disposed) {
        _history = res
            .map((e) => PetEvent.fromMap((e as Map).cast<String, dynamic>()))
            .toList();
      }
      return _history;
    } catch (_) {
      return _history;
    } finally {
      if (!_disposed) {
        _historyLoading = false;
        _safeNotify();
      }
    }
  }

  void _startTicker() {
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (_disposed) return;
      _updateStats();
      _updateActionProgress();
    });
  }

  void _updateStats() {
    final s = _state;
    if (s == null || _disposed) return;
    final current = PetMath.computeStats(s, DateTime.now());
    if (current.hunger != _stats.hunger ||
        current.affection != _stats.affection ||
        current.energy != _stats.energy) {
      _stats = current;
      _safeNotify();
    }
  }

  void _updateActionProgress() {
    final s = _state;
    if (_disposed) return;
    if (s == null || s.currentAction == PetActionKind.idle) {
      if (_actionProgress != 0.0) {
        _actionProgress = 0.0;
        _safeNotify();
      }
      return;
    }

    final end = s.actionEndsAt;
    if (end == null) {
      _finishAction();
      return;
    }

    final now = DateTime.now();
    final remainingMs = end.difference(now).inMilliseconds;

    if (remainingMs <= 0) {
      _actionProgress = 0.0;
      _safeNotify();
      _finishAction();
    } else {
      const totalMs = 3000.0;
      final elapsed = totalMs - remainingMs;
      _actionProgress = (elapsed / totalMs).clamp(0.0, 1.0);
      _safeNotify();
    }
  }

  void _onRemoteState(PetState newState) {
    if (_disposed) return;
    _state = newState;
    _updateStats();
    _safeNotify();
  }

  void _onRemoteEffect(String effect) {
    if (_disposed) return;
    if (effect == 'hearts') {
      PetVibrator.pet();
      _triggerHearts();
    } else if (effect == 'food') {
      PetVibrator.feed();
      _triggerSparkles();
    } else if (effect == 'meow') {
      _showBubble('Miyav~ 🐾');
    } else if (effect == 'wake') {
      PetVibrator.wake();
      _showBubble('Miyav~ ☀️');
    }
  }

  // ------------------------------------------------------------- Eylemler

  Future<void> feed() async {
    final s = _state;
    if (s == null ||
        _disposed ||
        s.isSleeping ||
        s.currentAction != PetActionKind.idle) {
      return;
    }

    try {
      PetVibrator.feed();
      _triggerSparkles();
      _sync?.sendEffect('food');

      final endsAt = DateTime.now().add(const Duration(seconds: 3));
      _state = s.copyWith(
        currentAction: PetActionKind.eating,
        actionEndsAt: endsAt,
        lastActionBy: myId,
        lastActionType: 'eating',
        lastActionAt: DateTime.now(),
      );
      _actionProgress = 0.01;
      _safeNotify();

      _actionSafetyTimer?.cancel();
      _actionSafetyTimer = Timer(const Duration(milliseconds: 3200), () {
        if (_disposed) return;
        if (_state?.currentAction == PetActionKind.eating) {
          _finishAction();
        }
      });

      final client = Supabase.instance.client;
      await client.rpc('pet_start_action', params: {
        'p_room_id': roomId,
        'p_kind': 'eating',
      });
    } catch (_) {
      if (!_disposed) {
        _actionSafetyTimer?.cancel();
        _actionProgress = 0.0;
        _state = s;
        _safeNotify();
      }
    }
  }

  Future<void> pet() async {
    final s = _state;
    if (s == null ||
        _disposed ||
        s.isSleeping ||
        s.currentAction != PetActionKind.idle) {
      return;
    }

    try {
      PetVibrator.pet();
      _triggerHearts();
      _sync?.sendEffect('hearts');

      final endsAt = DateTime.now().add(const Duration(seconds: 3));
      _state = s.copyWith(
        currentAction: PetActionKind.petting,
        actionEndsAt: endsAt,
        lastActionBy: myId,
        lastActionType: 'petting',
        lastActionAt: DateTime.now(),
      );
      _actionProgress = 0.01;
      _safeNotify();

      _actionSafetyTimer?.cancel();
      _actionSafetyTimer = Timer(const Duration(milliseconds: 3200), () {
        if (_disposed) return;
        if (_state?.currentAction == PetActionKind.petting) {
          _finishAction();
        }
      });

      final client = Supabase.instance.client;
      await client.rpc('pet_start_action', params: {
        'p_room_id': roomId,
        'p_kind': 'petting',
      });
    } catch (_) {
      if (!_disposed) {
        _actionSafetyTimer?.cancel();
        _actionProgress = 0.0;
        _state = s;
        _safeNotify();
      }
    }
  }

  Future<void> _finishAction() async {
    if (_isActionFinishing || _disposed) return;
    _isActionFinishing = true;
    _actionSafetyTimer?.cancel();

    final s = _state;
    if (s == null || s.currentAction == PetActionKind.idle) {
      _isActionFinishing = false;
      return;
    }

    final action = s.currentAction;
    int targetHunger = _stats.hunger;
    int targetAffection = _stats.affection;

    if (action == PetActionKind.eating) {
      targetHunger = (targetHunger + 25).clamp(0, 100);
    } else if (action == PetActionKind.petting) {
      targetAffection = (targetAffection + 20).clamp(0, 100);
    }

    _state = s.copyWith(
      hunger: targetHunger,
      affection: targetAffection,
      energy: _stats.energy,
      currentAction: PetActionKind.idle,
      clearActionEndsAt: true,
      statsUpdatedAt: DateTime.now(),
    );
    _actionProgress = 0.0;
    _updateStats();
    _safeNotify();

    try {
      final client = Supabase.instance.client;
      bool rpcSuccess = false;
      try {
        final res = await client
            .rpc('pet_finish_action', params: {'p_room_id': roomId});
        if (_disposed) return;
        if (res != null && res is Map) {
          final serverState = PetState.fromMap(res.cast<String, dynamic>());
          if (serverState.currentAction == PetActionKind.idle) {
            _state = serverState;
            rpcSuccess = true;
          }
        }
      } catch (_) {}

      if (!rpcSuccess && !_disposed) {
        await client.from('room_pets').update({
          'hunger': targetHunger,
          'affection': targetAffection,
          'energy': _stats.energy,
          'current_action': 'idle',
          'action_ends_at': null,
          'stats_updated_at': DateTime.now().toUtc().toIso8601String(),
        }).eq('room_id', roomId);

        try {
          await client.from('pet_events').insert({
            'room_id': roomId,
            'actor_id': myId,
            'type': action == PetActionKind.eating ? 'feed' : 'pet',
          });
        } catch (_) {}
      }
    } catch (_) {
    } finally {
      _isActionFinishing = false;
      if (!_disposed) {
        _updateStats();
        _safeNotify();
      }
    }
  }

  Future<void> sleep(String? note) async {
    final s = _state;
    if (s == null || _disposed || s.isSleeping) return;

    try {
      final trimmed = note?.trim();
      final sanitized = trimmed != null && trimmed.isNotEmpty
          ? trimmed.substring(0, math.min(120, trimmed.length))
          : null;
      final now = DateTime.now();

      _state = s.copyWith(
        hunger: _stats.hunger,
        affection: _stats.affection,
        energy: _stats.energy,
        statsUpdatedAt: now,
        isSleeping: true,
        sleepNote: sanitized,
        clearSleepNote: sanitized == null,
        sleepStartedAt: now,
        currentAction: PetActionKind.idle,
        clearActionEndsAt: true,
        lastActionBy: myId,
        lastActionType: 'sleep',
        lastActionAt: now,
      );
      _safeNotify();

      final client = Supabase.instance.client;
      bool rpcSuccess = false;
      try {
        final res = await client.rpc('pet_sleep', params: {
          'p_room_id': roomId,
          'p_note': sanitized,
        });
        if (_disposed) return;
        if (res is Map) {
          _state = PetState.fromMap(res.cast<String, dynamic>());
        }
        rpcSuccess = true;
      } catch (_) {}

      if (!rpcSuccess && !_disposed) {
        await client.from('room_pets').update({
          'hunger': _stats.hunger,
          'affection': _stats.affection,
          'energy': _stats.energy,
          'stats_updated_at': now.toUtc().toIso8601String(),
          'is_sleeping': true,
          'sleep_note': sanitized,
          'sleep_started_at': now.toUtc().toIso8601String(),
          'current_action': 'idle',
          'action_ends_at': null,
          'last_action_by': myId,
          'last_action_type': 'sleep',
          'last_action_at': now.toUtc().toIso8601String(),
        }).eq('room_id', roomId);

        try {
          await client.from('pet_events').insert({
            'room_id': roomId,
            'actor_id': myId,
            'type': 'sleep',
            'note': sanitized,
          });
        } catch (_) {}
      }
    } catch (_) {
      if (!_disposed) {
        _fetchPet();
      }
    }
  }

  Future<void> wake() async {
    final s = _state;
    if (s == null || _disposed || !s.isSleeping) return;

    try {
      PetVibrator.wake();
      _showBubble('Miyav~ ☀️');
      _sync?.sendEffect('wake');
      final now = DateTime.now();

      _state = s.copyWith(
        hunger: _stats.hunger,
        affection: _stats.affection,
        energy: _stats.energy,
        statsUpdatedAt: now,
        isSleeping: false,
        clearSleepNote: true,
        clearSleepStartedAt: true,
        lastActionBy: myId,
        lastActionType: 'wake',
        lastActionAt: now,
      );
      _safeNotify();

      final client = Supabase.instance.client;
      bool rpcSuccess = false;
      try {
        final res = await client.rpc('pet_wake', params: {'p_room_id': roomId});
        if (_disposed) return;
        if (res is Map) {
          _state = PetState.fromMap(res.cast<String, dynamic>());
        }
        rpcSuccess = true;
      } catch (_) {}

      if (!rpcSuccess && !_disposed) {
        await client.from('room_pets').update({
          'hunger': _stats.hunger,
          'affection': _stats.affection,
          'energy': _stats.energy,
          'stats_updated_at': now.toUtc().toIso8601String(),
          'is_sleeping': false,
          'sleep_note': null,
          'sleep_started_at': null,
          'last_action_by': myId,
          'last_action_type': 'wake',
          'last_action_at': now.toUtc().toIso8601String(),
        }).eq('room_id', roomId);

        try {
          await client.from('pet_events').insert({
            'room_id': roomId,
            'actor_id': myId,
            'type': 'wake',
          });
        } catch (_) {}
      }
    } catch (_) {
      if (!_disposed) {
        _fetchPet();
      }
    }
  }

  // ------------------------------------------------------------- Otonom Efektler

  void _triggerHearts() {
    _heartBurstCount++;
    _safeNotify();
  }

  void _triggerSparkles() {
    _sparkleCount++;
    _safeNotify();
  }

  void showCustomBubble(String text) {
    _showBubble(text);
    PetVibrator.pet();
  }

  void _showBubble(String text) {
    _speechBubble = text;
    _safeNotify();
    _speechBubbleTimer?.cancel();
    _speechBubbleTimer = Timer(const Duration(seconds: 3), () {
      if (_disposed) return;
      _speechBubble = null;
      _safeNotify();
    });
  }

  void _scheduleAutonomousGroom() {
    if (_disposed) return;
    _groomTimer?.cancel();
    final delaySeconds = 12 + _random.nextInt(6); // ~15s (±3s)
    _groomTimer = Timer(Duration(seconds: delaySeconds), () {
      if (_disposed) return;
      final s = _state;
      if (s != null && !s.isSleeping && s.currentAction == PetActionKind.idle) {
        _isGrooming = true;
        _safeNotify();
        _groomEndTimer?.cancel();
        _groomEndTimer = Timer(const Duration(milliseconds: 2500), () {
          if (_disposed) return;
          _isGrooming = false;
          _safeNotify();
        });
      }
      _scheduleAutonomousGroom();
    });
  }

  void _scheduleAutonomousMeow() {
    if (_disposed) return;
    _meowTimer?.cancel();
    final delaySeconds = 20 + _random.nextInt(10); // ~25s
    _meowTimer = Timer(Duration(seconds: delaySeconds), () {
      if (_disposed) return;
      final s = _state;
      if (s != null && !s.isSleeping && s.currentAction == PetActionKind.idle) {
        _isMeowing = true;
        _showBubble('Miyav~ 🐾');
        _safeNotify();
        _meowEndTimer?.cancel();
        _meowEndTimer = Timer(const Duration(milliseconds: 2000), () {
          if (_disposed) return;
          _isMeowing = false;
          _safeNotify();
        });
      }
      _scheduleAutonomousMeow();
    });
  }

  String get lastActionFormatted {
    final s = _state;
    if (s == null || s.lastActionAt == null || s.lastActionType == null) {
      return 'Kediyle henüz bir işlem yapılmadı 🐾';
    }

    final isMe = s.lastActionBy == myId;
    final actor = isMe
        ? (myNickname.isNotEmpty && myNickname != 'Sen'
            ? '$myNickname (Sen)'
            : 'Sen')
        : (_userNicknames[s.lastActionBy] ?? partnerNickname);
    final type = s.lastActionType;
    String actionName = 'ilgilendi';
    if (type == 'eating' || type == 'feed') actionName = 'onu besledi 🍖';
    if (type == 'petting' || type == 'pet') actionName = 'onu sevdi 🤍';
    if (type == 'sleep') actionName = 'onu uyuttu 💤';
    if (type == 'wake') actionName = 'onu uyandırdı ☀️';

    final rawDiff = DateTime.now().difference(s.lastActionAt!);
    final diff = rawDiff.isNegative ? Duration.zero : rawDiff;
    String timeAgo = 'az önce';
    if (diff.inMinutes >= 1) timeAgo = '${diff.inMinutes} dk önce';
    if (diff.inHours >= 1) timeAgo = '${diff.inHours} sa önce';
    if (diff.inDays >= 1) timeAgo = '${diff.inDays} gün önce';

    return 'Son işlem: $actor $timeAgo $actionName';
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _groomTimer?.cancel();
    _groomEndTimer?.cancel();
    _meowTimer?.cancel();
    _meowEndTimer?.cancel();
    _speechBubbleTimer?.cancel();
    _actionSafetyTimer?.cancel();
    _sync?.dispose();
    super.dispose();
  }
}
