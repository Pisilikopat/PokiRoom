// lib/features/canvas/logic/coop_canvas_sync.dart
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/drawing_stroke.dart';
import 'canvas_controller.dart';

enum CanvasConnectionStatus {
  connecting,
  connected,
  reconnecting,
  offline,
}

class CoopCanvasSync extends ChangeNotifier {
  CoopCanvasSync({
    required this.roomId,
    required this.controller,
    SupabaseClient? client,
  }) : _db = client ?? Supabase.instance.client;

  final String roomId;
  final CanvasController controller;
  final SupabaseClient _db;

  static const Duration _chunkInterval = Duration(milliseconds: 35);
  static const Duration _cursorInterval = Duration(milliseconds: 50);
  static const int _syncChunkSize = 8;
  static const List<int> _backoffSeconds = [2, 4, 8, 15];

  RealtimeChannel? _channel;
  bool _disposed = false;
  bool _subscribed = false;

  CanvasConnectionStatus _status = CanvasConnectionStatus.connecting;
  CanvasConnectionStatus get status => _status;

  bool _partnerPresent = false;
  bool get partnerPresent => _partnerPresent;

  String? _partnerNickname;
  String? get partnerNickname => _partnerNickname;

  bool _dbAvailable = true;
  bool get dbPersistenceActive => _dbAvailable;

  // Ağ yeniden bağlanma geri çekilmesi
  int _reconnectAttempt = 0;
  Timer? _reconnectTimer;
  int _channelNonce = 0;

  // Çizim noktalarını paketleyip göndermek için throttle (~35ms)
  Timer? _chunkTimer;
  final List<DrawingPoint> _pendingChunkPoints = [];
  String? _pendingChunkStrokeId;

  // İmleç throttle (~50ms)
  Timer? _cursorTimer;
  Offset? _pendingCursorPos;

  // Çevrimdışı / hata durumunda bekleyen DB işlemleri
  final Map<String, DrawingStroke> _pendingDbUpserts = {};
  final Set<String> _pendingDbDeletes = {};
  final Set<String> _locallyDeletedIds = {};
  bool _pendingClear = false;
  bool _syncingDb = false;
  bool _presetColumnAvailable = true;
  DateTime? _lastClearedAtUtc;

  // Parçalı Broadcast sync takibi
  final Set<String> _handledSyncRequests = {};

  static Map<String, dynamic> _unwrap(Map<String, dynamic> payload) {
    final nested = payload['payload'];
    if (nested is Map) {
      return nested.cast<String, dynamic>();
    }
    return payload;
  }

  Future<void> init() async {
    if (_disposed) return;
    _setStatus(CanvasConnectionStatus.connecting);
    unawaited(_hydrateFromDb());
    _connectChannel();
  }

  Future<void> reconnectNow() async {
    if (_disposed) return;
    _reconnectTimer?.cancel();
    _reconnectAttempt = 0;
    _setStatus(CanvasConnectionStatus.reconnecting);
    _teardownChannel();
    _connectChannel();
  }

  Future<void> _trackPresence(RealtimeChannel ch) async {
    try {
      await ch.track({
        'nick': controller.myNickname,
        'at': DateTime.now().millisecondsSinceEpoch,
      });
    } catch (_) {}
  }

  void updatePresenceNickname() {
    final ch = _channel;
    if (_disposed || !_subscribed || ch == null) return;
    unawaited(_trackPresence(ch));
  }

  void _connectChannel() {
    if (_disposed) return;
    _teardownChannel();

    final channelName = 'room:$roomId:canvas';
    final channel = _db.channel(
      channelName,
      opts: RealtimeChannelConfig(key: controller.myId),
    );
    final nonce = ++_channelNonce;
    _subscribed = false;

    channel
      ..onPresenceSync((_) => _syncPresence())
      ..onBroadcast(event: 'stroke_start', callback: _onRemoteStrokeStart)
      ..onBroadcast(event: 'stroke_chunk', callback: _onRemoteStrokeChunk)
      ..onBroadcast(event: 'stroke_cancel', callback: _onRemoteStrokeCancel)
      ..onBroadcast(event: 'stroke_end', callback: _onRemoteStrokeEnd)
      ..onBroadcast(event: 'stroke_undo', callback: _onRemoteUndo)
      ..onBroadcast(event: 'stroke_redo', callback: _onRemoteRedo)
      ..onBroadcast(event: 'stroke_delete', callback: _onRemoteDelete)
      ..onBroadcast(event: 'canvas_clear', callback: _onRemoteClear)
      ..onBroadcast(event: 'paper_style', callback: _onRemotePaperStyle)
      ..onBroadcast(event: 'paper_preset', callback: _onRemotePaperPreset)
      ..onBroadcast(event: 'sync_request', callback: _onSyncRequest)
      ..onBroadcast(event: 'sync_response', callback: _onSyncResponseLegacy)
      ..onBroadcast(event: 'sync_response_chunk', callback: _onSyncResponseChunk)
      ..onBroadcast(event: 'cursor', callback: _onRemoteCursor)
      ..onBroadcast(event: 'cursor_hide', callback: _onRemoteCursorHide)
      ..subscribe((status, error) {
        if (_disposed || nonce != _channelNonce) return;

        if (status == RealtimeSubscribeStatus.subscribed) {
          _subscribed = true;
          _reconnectAttempt = 0;
          _reconnectTimer?.cancel();
          _setStatus(CanvasConnectionStatus.connected);

          unawaited(_trackPresence(channel));
          unawaited(_onChannelSubscribed());
        } else if (status == RealtimeSubscribeStatus.channelError ||
            status == RealtimeSubscribeStatus.timedOut) {
          _subscribed = false;
          _partnerPresent = false;
          _setStatus(CanvasConnectionStatus.reconnecting);
          _scheduleReconnect();
        } else if (status == RealtimeSubscribeStatus.closed) {
          _subscribed = false;
          _partnerPresent = false;
          if (!_disposed) {
            _setStatus(CanvasConnectionStatus.offline);
            _scheduleReconnect();
          }
        }
      });

    _channel = channel;
  }

  Future<void> _onChannelSubscribed() async {
    await _hydrateFromDb(prunePendingBeforeFlush: true);
    await _flushPendingDbOps();
    _sendSyncRequest();
  }

  void _scheduleReconnect() {
    if (_disposed) return;
    if (_reconnectTimer?.isActive ?? false) return;

    final idx = _reconnectAttempt.clamp(0, _backoffSeconds.length - 1);
    final delaySec = _backoffSeconds[idx];
    _reconnectAttempt++;

    _reconnectTimer = Timer(Duration(seconds: delaySec), () {
      if (_disposed) return;
      _setStatus(CanvasConnectionStatus.reconnecting);
      _connectChannel();
    });
  }

  Future<void> _untrackAndRemove(RealtimeChannel ch) async {
    try {
      await ch.untrack();
    } catch (_) {}
    try {
      await _db.removeChannel(ch);
    } catch (_) {}
  }

  void _teardownChannel() {
    _subscribed = false;
    final ch = _channel;
    _channel = null;
    if (ch != null) {
      unawaited(_untrackAndRemove(ch));
    }
  }

  void _setStatus(CanvasConnectionStatus next) {
    if (_disposed || _status == next) return;
    _status = next;
    notifyListeners();
  }

  void _syncPresence() {
    if (_disposed || _channel == null) return;
    var present = false;
    String? nick;

    for (final state in _channel!.presenceState()) {
      if (state.key == controller.myId || state.presences.isEmpty) continue;
      present = true;
      for (final p in state.presences) {
        final rawNick = (p.payload['nick'] as String?)?.trim();
        if (rawNick != null && rawNick.isNotEmpty) {
          nick = rawNick;
        }
      }
    }

    if (_partnerPresent != present || (nick != null && nick != _partnerNickname)) {
      _partnerPresent = present;
      if (nick != null) {
        _partnerNickname = nick;
      } else if (!present) {
        controller.clearPartnerCursor();
      }
      notifyListeners();
    }
  }

  // ───────────────────────── Broadcast Yardımcıları ─────────────────────────

  void _broadcast(String event, Map<String, dynamic> payload) {
    final ch = _channel;
    if (_disposed || ch == null) return;
    unawaited(_sendQuietly(ch, event, payload));
  }

  Future<void> _sendQuietly(
    RealtimeChannel ch,
    String event,
    Map<String, dynamic> payload,
  ) async {
    try {
      await ch.sendBroadcastMessage(
        event: event,
        payload: {
          ...payload,
          'from': controller.myId,
        },
      );
    } catch (e) {
      debugPrint('[CanvasSync] broadcast $event error: $e');
    }
  }

  bool _isFromSelf(Map<String, dynamic> data) => data['from'] == controller.myId;

  void _onRemoteStrokeStart(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      final rawMap = data['stroke'];
      if (rawMap is! Map) return;
      final stroke = DrawingStroke.fromMap(rawMap.cast<String, dynamic>());
      if (stroke.authorId != controller.myId) {
        controller.onPartnerStrokeStart(stroke);
      }
    } catch (e) {
      debugPrint('[CanvasSync] stroke_start error: $e');
    }
  }

  void _onRemoteStrokeChunk(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      final strokeId = data['id'] as String?;
      final points = DrawingPoint.decodeList(data['points']);
      if (strokeId != null && points.isNotEmpty) {
        controller.onPartnerStrokeChunk(strokeId, points);
      }
    } catch (e) {
      debugPrint('[CanvasSync] stroke_chunk error: $e');
    }
  }

  void _onRemoteStrokeCancel(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      final strokeId = data['strokeId'] as String?;
      if (strokeId != null) {
        controller.onPartnerStrokeCancel(strokeId);
      }
    } catch (e) {
      debugPrint('[CanvasSync] stroke_cancel error: $e');
    }
  }

  void _onRemoteStrokeEnd(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      final rawMap = data['stroke'];
      if (rawMap is! Map) return;
      final stroke = DrawingStroke.fromMap(rawMap.cast<String, dynamic>());
      if (stroke.authorId != controller.myId) {
        _locallyDeletedIds.remove(stroke.id);
        controller.onPartnerStrokeEnd(stroke);
      }
    } catch (e) {
      debugPrint('[CanvasSync] stroke_end error: $e');
    }
  }

  void _onRemoteUndo(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      final strokeId = data['strokeId'] as String?;
      if (strokeId != null) {
        controller.onPartnerUndo(strokeId);
      }
    } catch (e) {
      debugPrint('[CanvasSync] stroke_undo error: $e');
    }
  }

  void _onRemoteRedo(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      final rawMap = data['stroke'];
      if (rawMap is! Map) return;
      final stroke = DrawingStroke.fromMap(rawMap.cast<String, dynamic>());
      _locallyDeletedIds.remove(stroke.id);
      controller.onPartnerRedo(stroke);
    } catch (e) {
      debugPrint('[CanvasSync] stroke_redo error: $e');
    }
  }

  void _onRemoteDelete(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      final strokeId = data['strokeId'] as String?;
      if (strokeId != null) {
        controller.removeStrokeById(strokeId);
      }
    } catch (e) {
      debugPrint('[CanvasSync] stroke_delete error: $e');
    }
  }

  void _onRemoteClear(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      _pendingDbUpserts.clear();
      _pendingDbDeletes.clear();
      _locallyDeletedIds.clear();
      controller.onPartnerClear();
    } catch (e) {
      debugPrint('[CanvasSync] canvas_clear error: $e');
    }
  }

  void _onRemotePaperStyle(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      final style = CanvasPaperStyleExt.fromName(data['style'] as String?);
      controller.setPaperStyle(style);
    } catch (e) {
      debugPrint('[CanvasSync] paper_style error: $e');
    }
  }

  void _onRemotePaperPreset(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      final preset = CanvasPaperPreset.fromName(data['preset'] as String?);
      controller.setPaperPreset(preset);
    } catch (e) {
      debugPrint('[CanvasSync] paper_preset error: $e');
    }
  }

  void _onSyncRequest(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      final fromId = data['fromId'] as String? ?? data['from'] as String?;
      if (fromId == null || fromId == controller.myId) return;

      final reqId = data['reqId'] as String?;
      if (reqId != null) {
        if (_handledSyncRequests.contains(reqId)) return;
        _handledSyncRequests.add(reqId);
        if (_handledSyncRequests.length > 30) {
          _handledSyncRequests.remove(_handledSyncRequests.first);
        }
      }

      // DB aktif değilse tüm çizgileri, aktifse yalnızca henüz DB'ye yazılmamış yerel/aktif çizgileri parçalı yolla
      final toSend = _dbAvailable
          ? _pendingDbUpserts.values.toList()
          : controller.strokes;

      if (toSend.isNotEmpty) {
        sendChunkedSyncResponse(fromId, toSend);
      }

      // Partnerin aktif çizmekte olduğumuz yarım çizgisini de gönder
      final current = controller.currentStroke;
      if (current != null) {
        _broadcast('stroke_start', {'stroke': current.toMap(compact: true)});
      }
    } catch (e) {
      debugPrint('[CanvasSync] sync_request error: $e');
    }
  }

  void _onSyncResponseLegacy(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      final targetId = data['targetId'] as String?;
      if (targetId != controller.myId) return;
      final list = (data['strokes'] as List?) ?? [];
      final strokes = list
          .whereType<Map>()
          .map((s) => DrawingStroke.fromMap(s.cast<String, dynamic>()))
          .toList();
      if (strokes.isNotEmpty) {
        controller.mergeRemoteSync(
          strokes: strokes,
          deletedIds: _locallyDeletedIds,
        );
      }
    } catch (e) {
      debugPrint('[CanvasSync] sync_response error: $e');
    }
  }

  void _onSyncResponseChunk(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      final targetId = data['targetId'] as String?;
      if (targetId != controller.myId) return;
      final list = (data['strokes'] as List?) ?? [];
      final strokes = list
          .whereType<Map>()
          .map((s) => DrawingStroke.fromMap(s.cast<String, dynamic>()))
          .toList();
      final style = CanvasPaperStyleExt.fromName(data['paperStyle'] as String?);
      final preset = CanvasPaperPreset.fromName(data['paperPreset'] as String?);
      if (strokes.isNotEmpty) {
        controller.mergeRemoteSync(
          strokes: strokes,
          deletedIds: _locallyDeletedIds,
          remotePaperStyle: data['paperStyle'] != null ? style : null,
          remotePaperPreset: data['paperPreset'] != null ? preset : null,
        );
      }
    } catch (e) {
      debugPrint('[CanvasSync] sync_response_chunk error: $e');
    }
  }

  void _onRemoteCursor(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      final authorId = data['authorId'] as String?;
      if (authorId == controller.myId) return;
      final x = (data['x'] as num).toDouble();
      final y = (data['y'] as num).toDouble();
      final nick = (data['nick'] as String?)?.trim();
      final displayNick = (nick != null && nick.isNotEmpty)
          ? nick
          : (_partnerNickname ?? 'Partner');
      final colorInt = (data['color'] as num?)?.toInt() ?? 0xFFE88A9A;
      controller.onPartnerCursor(Offset(x, y), displayNick, Color(colorInt));
    } catch (e) {
      debugPrint('[CanvasSync] cursor error: $e');
    }
  }

  void _onRemoteCursorHide(Map<String, dynamic> raw) {
    try {
      final data = _unwrap(raw);
      if (_isFromSelf(data)) return;
      controller.clearPartnerCursor();
    } catch (_) {}
  }

  // ───────────────────────── Giden Senkron Çağrıları ─────────────────────────

  void _sendSyncRequest() {
    _broadcast('sync_request', {
      'fromId': controller.myId,
      'reqId': '${controller.myId}_${DateTime.now().millisecondsSinceEpoch}',
    });
  }

  void sendChunkedSyncResponse(String targetId, List<DrawingStroke> strokes) {
    if (strokes.isEmpty) return;
    final totalBatches = (strokes.length / _syncChunkSize).ceil();
    for (int i = 0; i < totalBatches; i++) {
      final start = i * _syncChunkSize;
      final end = (start + _syncChunkSize).clamp(0, strokes.length);
      final slice = strokes.sublist(start, end);
      _broadcast('sync_response_chunk', {
        'targetId': targetId,
        'batchIndex': i,
        'totalBatches': totalBatches,
        'paperStyle': controller.paperStyle.name,
        'paperPreset': controller.paperPreset.name,
        'strokes': slice.map((s) => s.toMap(compact: true)).toList(),
      });
    }
  }

  void sendStrokeStart(DrawingStroke stroke) {
    _broadcast('stroke_start', {'stroke': stroke.toMap(compact: true)});
  }

  void throttlePoint(String? strokeId, Offset point, {double pressure = 1.0}) {
    if (strokeId == null || _disposed) return;
    _pendingChunkStrokeId = strokeId;
    _pendingChunkPoints.add(
      DrawingPoint(x: point.dx, y: point.dy, pressure: pressure),
    );

    if (_chunkTimer == null || !_chunkTimer!.isActive) {
      _chunkTimer = Timer(_chunkInterval, _flushChunk);
    }
  }

  void _flushChunk() {
    if (_disposed) return;
    if (_pendingChunkStrokeId != null && _pendingChunkPoints.isNotEmpty) {
      _broadcast('stroke_chunk', {
        'id': _pendingChunkStrokeId,
        'points': DrawingPoint.encodeList(_pendingChunkPoints, compact: true),
      });
      _pendingChunkPoints.clear();
    }
  }

  void sendStrokeCancel(String strokeId) {
    _chunkTimer?.cancel();
    if (_pendingChunkStrokeId == strokeId) {
      _pendingChunkPoints.clear();
      _pendingChunkStrokeId = null;
    }
    _broadcast('stroke_cancel', {'strokeId': strokeId});
  }

  void sendStrokeEnd(DrawingStroke stroke) {
    _chunkTimer?.cancel();
    _pendingChunkPoints.clear();
    _pendingChunkStrokeId = null;

    _locallyDeletedIds.remove(stroke.id);
    _broadcast('stroke_end', {'stroke': stroke.toMap(compact: true)});
    unawaited(_persistStrokeUpsert(stroke));
  }

  /// Boya kovası gibi tek seferde oluşan çizimler için çift paket atmadan tek yayında yollar.
  void sendOneShotStroke(DrawingStroke stroke) {
    _locallyDeletedIds.remove(stroke.id);
    _broadcast('stroke_end', {'stroke': stroke.toMap(compact: true)});
    unawaited(_persistStrokeUpsert(stroke));
  }

  void sendUndo(String strokeId) {
    _locallyDeletedIds.add(strokeId);
    _pendingDbUpserts.remove(strokeId);
    _broadcast('stroke_undo', {'strokeId': strokeId});
    unawaited(_persistStrokeDeleted(strokeId, deleted: true));
  }

  void sendRedo(DrawingStroke stroke) {
    _locallyDeletedIds.remove(stroke.id);
    _pendingDbDeletes.remove(stroke.id);
    _broadcast('stroke_redo', {'stroke': stroke.toMap(compact: true)});
    unawaited(_persistStrokeUpsert(stroke));
  }

  void sendDeleteStroke(String strokeId) {
    _locallyDeletedIds.add(strokeId);
    _pendingDbUpserts.remove(strokeId);
    _broadcast('stroke_delete', {'strokeId': strokeId});
    unawaited(_persistStrokeDeleted(strokeId, deleted: true));
  }

  void sendClear() {
    _chunkTimer?.cancel();
    _pendingChunkPoints.clear();
    _pendingChunkStrokeId = null;
    _pendingDbUpserts.clear();
    _pendingDbDeletes.clear();
    _locallyDeletedIds.clear();

    _broadcast('canvas_clear', {'authorId': controller.myId});
    unawaited(_persistClear());
  }

  void sendPaperStyle(CanvasPaperStyle style) {
    _broadcast('paper_style', {'style': style.name});
    unawaited(_persistPaperStyle(style));
  }

  void sendPaperPreset(CanvasPaperPreset preset) {
    _broadcast('paper_preset', {'preset': preset.name});
    unawaited(_persistPaperPreset(preset));
  }

  void throttleCursor(Offset worldPosition) {
    if (_disposed) return;
    _pendingCursorPos = worldPosition;
    if (_cursorTimer == null || !_cursorTimer!.isActive) {
      _cursorTimer = Timer(_cursorInterval, () {
        if (_disposed || _pendingCursorPos == null) return;
        final pos = _pendingCursorPos!;
        _pendingCursorPos = null;
        _broadcast('cursor', {
          'authorId': controller.myId,
          'nick': controller.myNickname,
          'x': double.parse(pos.dx.toStringAsFixed(1)),
          'y': double.parse(pos.dy.toStringAsFixed(1)),
          'color': controller.selectedColor.toARGB32(),
        });
      });
    }
  }

  void sendCursorHide() {
    _cursorTimer?.cancel();
    _pendingCursorPos = null;
    _broadcast('cursor_hide', {'authorId': controller.myId});
  }

  // ───────────────────────── Veritabanı Kalıcılığı ─────────────────────────

  bool _isMissingTableError(Object error) {
    if (error is PostgrestException) {
      final code = error.code ?? '';
      final msg = error.message.toLowerCase();
      return code == '42P01' ||
          code == 'PGRST205' ||
          (msg.contains('relation') && msg.contains('room_canvas'));
    }
    return false;
  }

  bool _isMissingPresetFeature(Object error) {
    if (error is PostgrestException) {
      final code = error.code ?? '';
      final msg = error.message.toLowerCase();
      return code == '42703' ||
          code == 'PGRST204' ||
          code == 'PGRST202' ||
          msg.contains('paper_preset') ||
          msg.contains('canvas_set_preset');
    }
    return false;
  }

  Future<Map<String, dynamic>?> _fetchCanvasMetaRow() async {
    if (_presetColumnAvailable) {
      try {
        return await _db
            .from('room_canvases')
            .select('paper_style, paper_preset, cleared_at')
            .eq('room_id', roomId)
            .maybeSingle();
      } catch (e) {
        if (_isMissingPresetFeature(e)) {
          _presetColumnAvailable = false;
        } else {
          rethrow;
        }
      }
    }
    return await _db
        .from('room_canvases')
        .select('paper_style, cleared_at')
        .eq('room_id', roomId)
        .maybeSingle();
  }

  Future<void> _hydrateFromDb({bool prunePendingBeforeFlush = false}) async {
    if (_disposed || !_dbAvailable || _syncingDb) return;
    _syncingDb = true;
    try {
      final metaRow = await _fetchCanvasMetaRow();

      CanvasPaperStyle? remoteStyle;
      CanvasPaperPreset? remotePreset;
      int? clearedBeforeMs;

      if (metaRow != null) {
        if (metaRow['paper_style'] != null) {
          remoteStyle = CanvasPaperStyleExt.fromName(metaRow['paper_style'] as String?);
        }
        if (metaRow['paper_preset'] != null) {
          remotePreset = CanvasPaperPreset.fromName(metaRow['paper_preset'] as String?);
        }
        final rawCleared = metaRow['cleared_at'] as String?;
        final parsedCleared =
            rawCleared != null ? DateTime.tryParse(rawCleared)?.toUtc() : null;
        if (parsedCleared != null) {
          final prevCleared = _lastClearedAtUtc;
          final advanced =
              prevCleared != null && parsedCleared.isAfter(prevCleared);
          _lastClearedAtUtc = parsedCleared;
          if (advanced && !_pendingClear) {
            // Sunucuda daha yeni bir temizleme varsa eski çevrimdışı kuyruğu ayıkla (15sn saat toleransı)
            final cutoff = parsedCleared.millisecondsSinceEpoch - 15000;
            clearedBeforeMs = cutoff;
            if (prunePendingBeforeFlush) {
              _pendingDbUpserts.removeWhere((_, s) => s.createdAtMs < cutoff);
            }
          }
        }
      }

      final rows = await _db
          .from('room_canvas_strokes')
          .select()
          .eq('room_id', roomId)
          .order('client_ts', ascending: true);

      if (_disposed) return;

      final loaded = <DrawingStroke>[];
      final deletedIds = <String>{..._locallyDeletedIds};

      for (final r in (rows as List)) {
        final map = (r as Map).cast<String, dynamic>();
        final isDeleted = (map['is_deleted'] as bool?) ?? false;
        final strokeId = map['id'] as String? ?? '';
        if (isDeleted) {
          if (strokeId.isNotEmpty) deletedIds.add(strokeId);
        } else if (strokeId.isNotEmpty && !_locallyDeletedIds.contains(strokeId)) {
          loaded.add(DrawingStroke.fromDbRow(map));
        }
      }

      controller.mergeRemoteSync(
        strokes: loaded,
        deletedIds: deletedIds,
        remotePaperStyle: remoteStyle,
        remotePaperPreset: remotePreset,
        clearedBeforeMs: clearedBeforeMs,
      );
    } catch (e) {
      if (_isMissingTableError(e)) {
        if (_dbAvailable) {
          _dbAvailable = false;
          notifyListeners();
        }
      } else {
        debugPrint('[CanvasSync] hydrate DB error: $e');
      }
    } finally {
      _syncingDb = false;
    }
  }

  Future<void> _persistStrokeUpsert(DrawingStroke stroke) async {
    if (_disposed || !_dbAvailable) return;
    _pendingDbUpserts[stroke.id] = stroke;
    try {
      await _db
          .from('room_canvas_strokes')
          .upsert(stroke.toDbRow(roomId), onConflict: 'id');
      _pendingDbUpserts.remove(stroke.id);
    } catch (e) {
      if (_isMissingTableError(e)) {
        _dbAvailable = false;
        _pendingDbUpserts.clear();
        if (!_disposed) notifyListeners();
      } else {
        debugPrint('[CanvasSync] upsert stroke error: $e');
      }
    }
  }

  Future<void> _persistStrokeDeleted(String strokeId, {required bool deleted}) async {
    if (_disposed || !_dbAvailable) return;
    if (deleted) _pendingDbDeletes.add(strokeId);
    try {
      await _db
          .from('room_canvas_strokes')
          .update({
            'is_deleted': deleted,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', strokeId)
          .eq('room_id', roomId);
      _pendingDbDeletes.remove(strokeId);
    } catch (e) {
      if (_isMissingTableError(e)) {
        _dbAvailable = false;
        _pendingDbDeletes.clear();
        if (!_disposed) notifyListeners();
      } else {
        debugPrint('[CanvasSync] delete/undo stroke error: $e');
      }
    }
  }

  Future<void> _persistClear() async {
    if (_disposed || !_dbAvailable) return;
    _pendingClear = true;
    try {
      await _db.rpc('canvas_clear', params: {'p_room_id': roomId});
      _pendingClear = false;
    } catch (e) {
      if (_isMissingTableError(e)) {
        _dbAvailable = false;
        _pendingClear = false;
        if (!_disposed) notifyListeners();
      } else {
        // RPC henüz tanımlı değilse doğrudan silmeyi dene
        try {
          await _db.from('room_canvas_strokes').delete().eq('room_id', roomId);
          _pendingClear = false;
        } catch (_) {}
      }
    }
  }

  Future<void> _persistPaperStyle(CanvasPaperStyle style) async {
    if (_disposed || !_dbAvailable) return;
    try {
      await _db.rpc('canvas_set_paper', params: {
        'p_room_id': roomId,
        'p_style': style.name,
      });
    } catch (e) {
      if (_isMissingTableError(e)) {
        _dbAvailable = false;
        if (!_disposed) notifyListeners();
      }
    }
  }

  Future<void> _persistPaperPreset(CanvasPaperPreset preset) async {
    if (_disposed || !_dbAvailable || !_presetColumnAvailable) return;
    try {
      await _db.rpc('canvas_set_preset', params: {
        'p_room_id': roomId,
        'p_preset': preset.name,
      });
    } catch (e) {
      if (_isMissingPresetFeature(e)) {
        _presetColumnAvailable = false;
      } else if (_isMissingTableError(e)) {
        _dbAvailable = false;
        if (!_disposed) notifyListeners();
      }
    }
  }

  Future<void> _flushPendingDbOps() async {
    if (_disposed || !_dbAvailable) return;

    if (_pendingClear) {
      await _persistClear();
    }

    if (_pendingDbUpserts.isNotEmpty) {
      final toFlush = _pendingDbUpserts.values.toList();
      for (final s in toFlush) {
        await _persistStrokeUpsert(s);
      }
    }

    if (_pendingDbDeletes.isNotEmpty) {
      final toDelete = _pendingDbDeletes.toList();
      for (final id in toDelete) {
        await _persistStrokeDeleted(id, deleted: true);
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _chunkTimer?.cancel();
    _cursorTimer?.cancel();
    _reconnectTimer?.cancel();
    _teardownChannel();
    super.dispose();
  }
}
