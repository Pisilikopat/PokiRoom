// lib/data/services/notification_center.dart
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/poki_message.dart';
import '../models/poki_notification.dart';
import '../repositories/notification_repository.dart';

/// Uygulama genelinde tek bildirim akışı:
///  - [items]: son bildirimler (Aktivite Merkezi için)
///  - [unreadCount]: rozet sayısı
///  - [incoming]: oturum sırasında YENİ gelen bildirimler (canlı banner için)
class NotificationCenter extends ChangeNotifier {
  NotificationCenter._();

  static final NotificationCenter instance = NotificationCenter._();

  /// Yeniden bağlanmada gelen eski kayıtlar banner olmasın.
  static const Duration _bannerWindow = Duration(minutes: 5);

  final NotificationRepository _repo = NotificationRepository.instance;
  final SupabaseClient _db = Supabase.instance.client;
  final StreamController<PokiNotification> _incoming =
      StreamController<PokiNotification>.broadcast();

  StreamSubscription<List<PokiNotification>>? _sub;
  StreamSubscription<List<PokiMessage>>? _msgSub;
  final Set<String> _known = {};
  final Set<String> _knownMsgIds = {};
  bool _primed = false;
  bool _msgPrimed = false;
  int _sessionGen = 0;
  String? _roomId;
  String? _partnerNickname;
  bool isChatVisible = false;

  List<PokiNotification> items = const [];

  int get unreadCount => items.where((n) => !n.isRead).length;
  Stream<PokiNotification> get incoming => _incoming.stream;

  void start() {
    _sessionGen++;
    if (_sub == null) {
      _sub = _repo.watchNotifications().listen(_onData, onError: (_) {});
    }
    _autoBindRoom(_sessionGen);
  }

  void bindRoom(String roomId, {String? partnerNickname}) {
    if (_roomId == roomId && _msgSub != null) {
      if (partnerNickname != null) _partnerNickname = partnerNickname;
      return;
    }
    _roomId = roomId;
    if (partnerNickname != null) _partnerNickname = partnerNickname;
    _startMessageWatch();
  }

  void unbindRoom() {
    _msgSub?.cancel();
    _msgSub = null;
    _msgPrimed = false;
    _knownMsgIds.clear();
    _roomId = null;
    _partnerNickname = null;
  }

  Future<void> _autoBindRoom(int gen) async {
    try {
      final user = _db.auth.currentUser;
      if (user == null) return;
      final row = await _db
          .from('users')
          .select('current_room_id')
          .eq('id', user.id)
          .maybeSingle();
      if (gen != _sessionGen || _db.auth.currentUser?.id != user.id) return;
      final roomId = row?['current_room_id'] as String?;
      if (roomId != null) {
        bindRoom(roomId);
      }
    } catch (_) {}
  }

  void _startMessageWatch() {
    _msgSub?.cancel();
    _msgPrimed = false;
    _knownMsgIds.clear();

    if (_roomId == null) return;
    final myId = _db.auth.currentUser?.id;
    if (myId == null) return;

    _msgSub = _db
        .from('messages')
        .stream(primaryKey: ['id'])
        .eq('room_id', _roomId!)
        .order('created_at', ascending: false)
        .limit(10)
        .map((rows) => rows.map(PokiMessage.fromMap).toList())
        .listen((list) {
      if (!_msgPrimed) {
        _knownMsgIds.addAll(list.map((m) => m.id));
        _msgPrimed = true;
        return;
      }

      if (isChatVisible) {
        // Sohbet ekranı açıkken üst bildirim banner'ı göstermek yerine yerel toast çalışır
        _knownMsgIds.addAll(list.map((m) => m.id));
        return;
      }

      final nowUtc = DateTime.now().toUtc();
      for (final msg in list.reversed) {
        final isNew = _knownMsgIds.add(msg.id);
        if (isNew && msg.senderId != myId) {
          if (nowUtc.difference(msg.createdAt.toUtc()).abs() < _bannerWindow) {
            final senderNick = _partnerNickname ?? 'Partnerin';
            final notification = PokiNotification(
              id: 'msg_${msg.id}',
              roomId: _roomId,
              senderId: msg.senderId,
              receiverId: myId,
              type: NotificationType.message,
              title: '🐾 $senderNick',
              body: msg.displaySnippet,
              isRead: false,
              createdAt: msg.createdAt,
            );
            if (!_incoming.isClosed) _incoming.add(notification);
          }
        }
      }
    }, onError: (_) {});
  }

  /// Bildirim okunduğunda rozeti gecikmesiz düşürür.
  void markLocalRead(String notificationId) {
    var changed = false;
    final next = <PokiNotification>[];
    for (final n in items) {
      if (n.id == notificationId && !n.isRead) {
        changed = true;
        next.add(PokiNotification(
          id: n.id,
          roomId: n.roomId,
          senderId: n.senderId,
          receiverId: n.receiverId,
          type: n.type,
          title: n.title,
          body: n.body,
          isRead: true,
          createdAt: n.createdAt,
        ));
      } else {
        next.add(n);
      }
    }
    if (changed) {
      items = next;
      notifyListeners();
    }
  }

  void markAllLocalRead() {
    if (unreadCount == 0) return;
    items = [
      for (final n in items)
        PokiNotification(
          id: n.id,
          roomId: n.roomId,
          senderId: n.senderId,
          receiverId: n.receiverId,
          type: n.type,
          title: n.title,
          body: n.body,
          isRead: true,
          createdAt: n.createdAt,
        ),
    ];
    notifyListeners();
  }

  void stop() {
    _sessionGen++;
    _sub?.cancel();
    _sub = null;
    _msgSub?.cancel();
    _msgSub = null;
    _primed = false;
    _msgPrimed = false;
    _roomId = null;
    _partnerNickname = null;
    isChatVisible = false;
    _known.clear();
    _knownMsgIds.clear();
    items = const [];
    notifyListeners();
  }

  void _onData(List<PokiNotification> list) {
    items = list;
    if (!_primed) {
      _known.addAll(list.map((n) => n.id));
      _primed = true;
    } else {
      final nowUtc = DateTime.now().toUtc();
      for (final n in list.reversed) {
        final isNew = _known.add(n.id);
        if (isNew &&
            !n.isRead &&
            nowUtc.difference(n.createdAt.toUtc()).abs() < _bannerWindow) {
          if (isChatVisible &&
              (n.type == NotificationType.poke ||
                  n.type == NotificationType.message ||
                  n.type == NotificationType.foggyRevealed)) {
            continue;
          }
          if (!_incoming.isClosed) _incoming.add(n);
        }
      }
    }
    notifyListeners();
  }
}
