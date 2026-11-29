// lib/features/canvas/logic/canvas_controller.dart
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';

import '../models/drawing_stroke.dart';

class PartnerCursor {
  const PartnerCursor({
    required this.position,
    required this.nickname,
    required this.color,
  });

  final Offset position;
  final String nickname;
  final Color color;
}

enum _HistoryOp { addStroke, deleteStroke }

class _HistoryEntry {
  const _HistoryEntry(this.op, this.stroke);

  final _HistoryOp op;
  final DrawingStroke stroke;
}

/// Undo / Redo sonrası tuvalde çizginin eklendiğini mi yoksa kaldırıldığını mı bildirir.
class CanvasHistoryMutation {
  const CanvasHistoryMutation({
    required this.stroke,
    required this.addedToCanvas,
  });

  final DrawingStroke stroke;
  final bool addedToCanvas;
}

class CanvasController extends ChangeNotifier {
  CanvasController({
    required this.myId,
    required String myNickname,
    this.isCoop = false,
  }) : _myNickname = myNickname;

  final String myId;
  final bool isCoop;

  String _myNickname;
  String get myNickname => _myNickname;

  void updateMyNickname(String nickname) {
    final trimmed = nickname.trim();
    if (trimmed.isEmpty || trimmed == _myNickname) return;
    _myNickname = trimmed;
    notifyListeners();
  }

  // Tamamlanmış çizgiler (deterministik z-order sırasıyla tutulur)
  final List<DrawingStroke> _strokes = [];
  // Birleştirilmiş Geri / İleri alma geçmişi (Çizgi Ekle + Çizgi Sil destekli)
  final List<_HistoryEntry> _undoStack = [];
  final List<_HistoryEntry> _redoStack = [];
  // Cache invalidation sayacı: _strokes her mutasyona uğradığında artar
  int _strokesRevision = 0;

  // Kullanıcının şu an çizmekte olduğu aktif çizgi
  DrawingStroke? _currentStroke;
  // Partnerin çizmekte olduğu aktif çizgiler: partnerId -> DrawingStroke
  final Map<String, DrawingStroke> _partnerActiveStrokes = {};
  // Partnerin canlı imleci ve otomatik gizleme zamanlayıcısı
  PartnerCursor? _partnerCursor;
  Timer? _cursorExpiryTimer;

  // Monotonik saat & benzersiz ID üreticisi
  int _lastTs = 0;
  int _seq = 0;

  // Hız tabanlı fırça incelme durumu
  int _lastAppendMs = 0;
  double _smoothedPressure = 0.95;

  // Seçili araç, kağıt stili/boyutu ve fırça ayarları
  DrawingTool selectedTool = DrawingTool.pen;
  CanvasPaperStyle paperStyle = CanvasPaperStyle.dots;
  CanvasPaperPreset paperPreset = CanvasPaperPreset.portrait;
  Color selectedColor = const Color(0xFFE88A9A); // Poki Pembesi
  double strokeWidth = 4.0;
  double opacity = 1.0;

  double get paperWidth => paperPreset.width;
  double get paperHeight => paperPreset.height;

  // Zoom & Pan Dönüşüm Kontrolcüsü
  final TransformationController transformController = TransformationController();

  List<DrawingStroke> get strokes => List.unmodifiable(_strokes);
  int get strokesRevision => _strokesRevision;
  DrawingStroke? get currentStroke => _currentStroke;
  Map<String, DrawingStroke> get partnerActiveStrokes => _partnerActiveStrokes;
  PartnerCursor? get partnerCursor => _partnerCursor;

  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;

  void setTool(DrawingTool tool) {
    if (selectedTool == tool) return;
    selectedTool = tool;
    notifyListeners();
  }

  void setPaperStyle(
    CanvasPaperStyle style, {
    bool adjustContrastColor = false,
  }) {
    var changed = paperStyle != style;
    paperStyle = style;

    if (adjustContrastColor) {
      if (style == CanvasPaperStyle.night &&
          selectedColor.computeLuminance() < 0.08) {
        selectedColor = const Color(0xFFFFFDF9);
        changed = true;
      } else if (style != CanvasPaperStyle.night &&
          selectedColor.toARGB32() == 0xFFFFFDF9) {
        selectedColor = const Color(0xFF2D2725);
        changed = true;
      }
    }

    if (changed) notifyListeners();
  }

  void setPaperPreset(CanvasPaperPreset preset) {
    if (paperPreset == preset) return;
    paperPreset = preset;
    notifyListeners();
  }

  int _nextTimestampMs() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _lastTs = math.max(now, _lastTs + 1);
    return _lastTs;
  }

  String _nextStrokeId(int ts) => '${myId}_${ts}_${++_seq}';

  void _insertSorted(DrawingStroke stroke) {
    _strokes.removeWhere((s) => s.id == stroke.id);
    _strokes.add(stroke);
    _strokes.sort(DrawingStroke.compareOrder);
    _strokesRevision++;
  }

  /// Ekran piksel koordinatını (Screen), tuvalin dünya koordinatına (World) çevirir.
  Offset toWorld(Offset screenPoint) {
    final matrix = transformController.value;
    final inv = Matrix4.tryInvert(matrix);
    if (inv == null) return screenPoint;
    return MatrixUtils.transformPoint(inv, screenPoint);
  }

  static Offset _clampToPaper(Offset p, double paperWidth, double paperHeight) =>
      Offset(p.dx.clamp(0.0, paperWidth), p.dy.clamp(0.0, paperHeight));

  /// Dokunma noktasının kağıt sınırları (veya kenar toleransı) içinde olup olmadığını kontrol eder.
  bool isNearPaperPoint(Offset worldPoint, {double margin = 16.0}) =>
      isNearPaper(
        worldPoint,
        paperWidth: paperWidth,
        paperHeight: paperHeight,
        margin: margin,
      );

  static bool isNearPaper(
    Offset worldPoint, {
    double paperWidth = 1800.0,
    double paperHeight = 2400.0,
    double margin = 16.0,
  }) {
    return worldPoint.dx >= -margin &&
        worldPoint.dx <= paperWidth + margin &&
        worldPoint.dy >= -margin &&
        worldPoint.dy <= paperHeight + margin;
  }

  void startStroke(
    Offset worldPoint, {
    double? paperWidth,
    double? paperHeight,
  }) {
    final pw = paperWidth ?? this.paperWidth;
    final ph = paperHeight ?? this.paperHeight;
    _redoStack.clear();
    final clamped = _clampToPaper(worldPoint, pw, ph);
    final ts = _nextTimestampMs();
    _lastAppendMs = ts;
    _smoothedPressure =
        (selectedTool == DrawingTool.pen || selectedTool == DrawingTool.brush)
            ? 0.90
            : 1.0;

    _currentStroke = DrawingStroke(
      id: _nextStrokeId(ts),
      authorId: myId,
      authorNickname: _myNickname,
      tool: selectedTool,
      color: selectedColor,
      strokeWidth: strokeWidth,
      opacity: opacity,
      createdAtMs: ts,
      points: [
        DrawingPoint(x: clamped.dx, y: clamped.dy, pressure: _smoothedPressure),
      ],
    );
    notifyListeners();
  }

  DrawingPoint? appendPoint(
    Offset worldPoint, {
    double? paperWidth,
    double? paperHeight,
  }) {
    final active = _currentStroke;
    if (active == null) return null;

    final pw = paperWidth ?? this.paperWidth;
    final ph = paperHeight ?? this.paperHeight;
    final clamped = _clampToPaper(worldPoint, pw, ph);
    final lastPoint = active.points.last;
    final dx = clamped.dx - lastPoint.x;
    final dy = clamped.dy - lastPoint.y;
    final distSq = dx * dx + dy * dy;

    // Zoom seviyesine duyarlı minimum nokta adımı (ekranda ~1.5px)
    final scale = transformController.value.getMaxScaleOnAxis().clamp(0.15, 5.0);
    final minWorldDist = (1.5 / scale).clamp(0.45, 3.8);
    if (distSq < minWorldDist * minWorldDist) return null;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final dtMs = math.max(1, nowMs - _lastAppendMs);
    _lastAppendMs = nowMs;

    double pressure = 1.0;
    if (active.tool == DrawingTool.pen || active.tool == DrawingTool.brush) {
      final screenSpeed = (math.sqrt(distSq) * scale) / dtMs; // px/ms
      final targetP = (1.12 - screenSpeed * 0.28).clamp(0.58, 1.12);
      _smoothedPressure = _smoothedPressure * 0.65 + targetP * 0.35;
      pressure = _smoothedPressure;
    }

    final pt = DrawingPoint(x: clamped.dx, y: clamped.dy, pressure: pressure);
    active.points.add(pt);
    notifyListeners();
    return pt;
  }

  DrawingStroke? endStroke() {
    final finished = _currentStroke;
    if (finished == null) return null;
    _currentStroke = null;
    _insertSorted(finished);
    _undoStack.add(_HistoryEntry(_HistoryOp.addStroke, finished));
    _redoStack.clear();
    notifyListeners();
    return finished;
  }

  /// Aktif çizgiyi iptal eder (ör. 2. parmak pinch başlayınca) ve iptal edilen çizgiyi döner.
  DrawingStroke? cancelCurrentStroke() {
    final cancelled = _currentStroke;
    if (cancelled == null) return null;
    _currentStroke = null;
    notifyListeners();
    return cancelled;
  }

  // --- Çizgi Silgisi (Dokunulan Çizgiyi Tamamen Silme) ---

  DrawingStroke? deleteStrokeAt(Offset worldPoint, {double hitDistance = 24.0}) {
    for (int i = _strokes.length - 1; i >= 0; i--) {
      final stroke = _strokes[i];
      if (_strokeHitsPoint(stroke, worldPoint, hitDistance)) {
        final deleted = _strokes.removeAt(i);
        _undoStack.add(_HistoryEntry(_HistoryOp.deleteStroke, deleted));
        _redoStack.clear();
        _strokesRevision++;
        notifyListeners();
        return deleted;
      }
    }
    return null;
  }

  bool _strokeHitsPoint(DrawingStroke stroke, Offset point, double hitDistance) {
    if (stroke.tool == DrawingTool.bucket) {
      for (int i = 0; i < stroke.points.length - 1; i += 2) {
        final p1 = stroke.points[i];
        final p2 = stroke.points[i + 1];
        if (point.dy < p1.y || point.dy > p2.y) continue;
        if (point.dx >= p1.x && point.dx <= p2.x) return true;
      }
      return false;
    }
    final effectiveDistance = math.max(hitDistance, stroke.strokeWidth * 1.5);
    final r2 = effectiveDistance * effectiveDistance;

    for (int i = 0; i < stroke.points.length; i++) {
      final p = stroke.points[i].offset;
      final dx = p.dx - point.dx;
      final dy = p.dy - point.dy;
      if (dx * dx + dy * dy <= r2) return true;

      if (i < stroke.points.length - 1) {
        final p2 = stroke.points[i + 1].offset;
        if (_pointToSegmentDistanceSq(point, p, p2) <= r2) return true;
      }
    }
    return false;
  }

  double _pointToSegmentDistanceSq(Offset p, Offset v, Offset w) {
    final l2 = (v.dx - w.dx) * (v.dx - w.dx) + (v.dy - w.dy) * (v.dy - w.dy);
    if (l2 == 0) {
      return (p.dx - v.dx) * (p.dx - v.dx) + (p.dy - v.dy) * (p.dy - v.dy);
    }
    final t = math.max(
      0.0,
      math.min(1.0, ((p.dx - v.dx) * (w.dx - v.dx) + (p.dy - v.dy) * (w.dy - v.dy)) / l2),
    );
    final projection = Offset(v.dx + t * (w.dx - v.dx), v.dy + t * (w.dy - v.dy));
    final dx = p.dx - projection.dx;
    final dy = p.dy - projection.dy;
    return dx * dx + dy * dy;
  }

  void removeStrokeById(String strokeId) {
    final beforeLen = _strokes.length;
    _strokes.removeWhere((s) => s.id == strokeId);
    _undoStack.removeWhere(
      (e) => e.op == _HistoryOp.addStroke && e.stroke.id == strokeId,
    );
    final beforePartner = _partnerActiveStrokes.length;
    _partnerActiveStrokes.removeWhere((_, s) => s.id == strokeId);
    if (_strokes.length != beforeLen) {
      _strokesRevision++;
      notifyListeners();
    } else if (_partnerActiveStrokes.length != beforePartner) {
      notifyListeners();
    }
  }

  CanvasHistoryMutation? undo() {
    while (_undoStack.isNotEmpty) {
      final entry = _undoStack.removeLast();
      if (entry.op == _HistoryOp.addStroke) {
        final idx = _strokes.indexWhere((s) => s.id == entry.stroke.id);
        if (idx == -1) continue;
        final removed = _strokes.removeAt(idx);
        _redoStack.add(_HistoryEntry(_HistoryOp.addStroke, removed));
        _strokesRevision++;
        notifyListeners();
        return CanvasHistoryMutation(stroke: removed, addedToCanvas: false);
      } else {
        // Silinmiş çizgiyi geri getir
        _insertSorted(entry.stroke);
        _redoStack.add(entry);
        notifyListeners();
        return CanvasHistoryMutation(stroke: entry.stroke, addedToCanvas: true);
      }
    }
    return null;
  }

  CanvasHistoryMutation? redo() {
    while (_redoStack.isNotEmpty) {
      final entry = _redoStack.removeLast();
      if (entry.op == _HistoryOp.addStroke) {
        _insertSorted(entry.stroke);
        _undoStack.add(entry);
        notifyListeners();
        return CanvasHistoryMutation(stroke: entry.stroke, addedToCanvas: true);
      } else {
        final idx = _strokes.indexWhere((s) => s.id == entry.stroke.id);
        if (idx != -1) {
          _strokes.removeAt(idx);
          _strokesRevision++;
        }
        _undoStack.add(entry);
        notifyListeners();
        return CanvasHistoryMutation(stroke: entry.stroke, addedToCanvas: false);
      }
    }
    return null;
  }

  void clearCanvas() {
    if (_strokes.isEmpty &&
        _undoStack.isEmpty &&
        _redoStack.isEmpty &&
        _partnerActiveStrokes.isEmpty) {
      return;
    }
    _undoStack.clear();
    _redoStack.clear();
    _strokes.clear();
    _currentStroke = null;
    _partnerActiveStrokes.clear();
    _strokesRevision++;
    notifyListeners();
  }

  void resetZoom() {
    transformController.value = Matrix4.identity();
    notifyListeners();
  }

  // --- Partner Eşitleme Metotları (Co-op) ---

  void onPartnerStrokeStart(DrawingStroke stroke) {
    if (stroke.authorId == myId) return;
    _partnerActiveStrokes[stroke.authorId] = stroke;
    notifyListeners();
  }

  void onPartnerStrokeChunk(String strokeId, List<DrawingPoint> newPoints) {
    for (final entry in _partnerActiveStrokes.entries) {
      if (entry.value.id == strokeId) {
        entry.value.points.addAll(newPoints);
        notifyListeners();
        break;
      }
    }
  }

  void onPartnerStrokeCancel(String strokeId) {
    var changed = false;
    final toRemoveKeys = <String>[];
    for (final entry in _partnerActiveStrokes.entries) {
      if (entry.value.id == strokeId) {
        toRemoveKeys.add(entry.key);
      }
    }
    for (final k in toRemoveKeys) {
      _partnerActiveStrokes.remove(k);
      changed = true;
    }
    final prevLen = _strokes.length;
    _strokes.removeWhere((s) => s.id == strokeId);
    if (_strokes.length != prevLen) {
      _strokesRevision++;
      changed = true;
    }

    if (changed) notifyListeners();
  }

  void applyRemoteStroke(DrawingStroke stroke) {
    if (stroke.authorId == myId && _currentStroke?.id == stroke.id) return;
    _partnerActiveStrokes.removeWhere((_, s) => s.id == stroke.id);
    if (_partnerActiveStrokes[stroke.authorId]?.id == stroke.id) {
      _partnerActiveStrokes.remove(stroke.authorId);
    }
    _insertSorted(stroke);
    notifyListeners();
  }

  void onPartnerStrokeEnd(DrawingStroke stroke) => applyRemoteStroke(stroke);

  void onPartnerRedo(DrawingStroke stroke) => applyRemoteStroke(stroke);

  void onPartnerUndo(String strokeId) => removeStrokeById(strokeId);

  void onPartnerClear() {
    _undoStack.clear();
    _redoStack.clear();
    _strokes.clear();
    _partnerActiveStrokes.clear();
    _strokesRevision++;
    notifyListeners();
  }

  /// Mevcut yerel çizimleri ezmeden gelen çizgileri birleştirir (Reconnect/DB sync güvenli).
  void mergeRemoteSync({
    required List<DrawingStroke> strokes,
    Set<String> deletedIds = const {},
    CanvasPaperStyle? remotePaperStyle,
    CanvasPaperPreset? remotePaperPreset,
    int? clearedBeforeMs,
  }) {
    var changed = false;
    var strokesMutated = false;

    if (remotePaperStyle != null && remotePaperStyle != paperStyle) {
      paperStyle = remotePaperStyle;
      changed = true;
    }

    if (remotePaperPreset != null && remotePaperPreset != paperPreset) {
      paperPreset = remotePaperPreset;
      changed = true;
    }

    if (clearedBeforeMs != null) {
      final before = _strokes.length;
      _strokes.removeWhere((s) => s.createdAtMs < clearedBeforeMs);
      _undoStack.removeWhere((e) => e.stroke.createdAtMs < clearedBeforeMs);
      _redoStack.removeWhere((e) => e.stroke.createdAtMs < clearedBeforeMs);
      if (_strokes.length != before) {
        changed = true;
        strokesMutated = true;
      }
    }

    if (deletedIds.isNotEmpty) {
      final before = _strokes.length;
      _strokes.removeWhere((s) => deletedIds.contains(s.id));
      _undoStack.removeWhere(
        (e) => e.op == _HistoryOp.addStroke && deletedIds.contains(e.stroke.id),
      );
      _partnerActiveStrokes.removeWhere((_, s) => deletedIds.contains(s.id));
      if (_strokes.length != before) {
        changed = true;
        strokesMutated = true;
      }
    }

    final existingById = {for (final s in _strokes) s.id: s};
    for (final incoming in strokes) {
      if (incoming.id.isEmpty || deletedIds.contains(incoming.id)) continue;
      if (clearedBeforeMs != null && incoming.createdAtMs < clearedBeforeMs) continue;
      final existing = existingById[incoming.id];
      if (existing == null || incoming.points.length > existing.points.length) {
        _strokes.removeWhere((s) => s.id == incoming.id);
        _strokes.add(incoming);
        changed = true;
        strokesMutated = true;
      }
    }

    if (strokesMutated) {
      _strokes.sort(DrawingStroke.compareOrder);
      _strokesRevision++;
    }
    if (changed) {
      notifyListeners();
    }
  }

  void onPartnerCursor(Offset worldPosition, String nickname, Color color) {
    _partnerCursor = PartnerCursor(
      position: worldPosition,
      nickname: nickname,
      color: color,
    );
    _cursorExpiryTimer?.cancel();
    _cursorExpiryTimer = Timer(const Duration(milliseconds: 2500), clearPartnerCursor);
    notifyListeners();
  }

  void clearPartnerCursor() {
    _cursorExpiryTimer?.cancel();
    _cursorExpiryTimer = null;
    if (_partnerCursor != null) {
      _partnerCursor = null;
      notifyListeners();
    }
  }

  /// Boya Kovası (Bucket Tool) — Z-order + silgi farkındalıklı yüksek çözünürlüklü hızlı BFS dolgu
  DrawingStroke? fillAt({
    required Offset worldPoint,
    double? paperWidth,
    double? paperHeight,
  }) {
    final pw = paperWidth ?? this.paperWidth;
    final ph = paperHeight ?? this.paperHeight;
    if (worldPoint.dx < 0 ||
        worldPoint.dx > pw ||
        worldPoint.dy < 0 ||
        worldPoint.dy > ph) {
      return null;
    }

    // Aktif kağıt en-boy oranını koruyarak ~480.000 hücreli yüksek çözünürlüklü grid kur
    final double aspect = pw / ph;
    final int gridH = (800 / math.sqrt(aspect / 0.75)).round().clamp(450, 900);
    final int gridW = (gridH * aspect).round().clamp(450, 960);

    final double scaleX = gridW / pw;
    final double scaleY = gridH / ph;
    final double avgScale = (scaleX + scaleY) * 0.5;

    final grid = Uint8List(gridW * gridH);

    // Mevcut çizgileri Z-order sırasıyla ızgaraya işle (silgi barrier'ı temizler)
    for (final stroke in _strokes) {
      if (stroke.tool == DrawingTool.bucket) {
        for (int i = 0; i < stroke.points.length - 1; i += 2) {
          final p1 = stroke.points[i];
          final p2 = stroke.points[i + 1];
          final x1 = (p1.x * scaleX).round().clamp(0, gridW - 1);
          final y1 = (p1.y * scaleY).round().clamp(0, gridH - 1);
          final x2 = (p2.x * scaleX).round().clamp(0, gridW - 1);
          final y2 = (p2.y * scaleY).round().clamp(0, gridH - 1);
          for (int y = y1; y <= y2; y++) {
            final rowOffset = y * gridW;
            for (int x = x1; x <= x2; x++) {
              grid[rowOffset + x] = 1;
            }
          }
        }
        continue;
      }

      final int value = stroke.isEraser ? 0 : 1;
      final double effectiveStrokeWidth = stroke.isEraser
          ? stroke.strokeWidth * 2.2
          : (stroke.tool == DrawingTool.highlighter
              ? stroke.strokeWidth * 1.9
              : stroke.strokeWidth);
      final int radius =
          (effectiveStrokeWidth * 0.5 * avgScale).round().clamp(1, 24);

      if (stroke.points.length == 1) {
        final p = stroke.points[0];
        _paintGridDisk(
          grid,
          gridW,
          gridH,
          (p.x * scaleX).round(),
          (p.y * scaleY).round(),
          radius,
          value,
        );
        continue;
      }

      for (int i = 0; i < stroke.points.length - 1; i++) {
        final p1 = stroke.points[i];
        final p2 = stroke.points[i + 1];
        _rasterizeLine(
          grid,
          gridW,
          gridH,
          (p1.x * scaleX).round(),
          (p1.y * scaleY).round(),
          (p2.x * scaleX).round(),
          (p2.y * scaleY).round(),
          radius,
          value,
        );
      }
    }

    final startX = (worldPoint.dx * scaleX).round().clamp(0, gridW - 1);
    final startY = (worldPoint.dy * scaleY).round().clamp(0, gridH - 1);

    if (grid[startY * gridW + startX] != 0) {
      return null;
    }

    final queue = Int32List(gridW * gridH);
    int head = 0;
    int tail = 0;

    final startIdx = startY * gridW + startX;
    grid[startIdx] = 2;
    queue[tail++] = startIdx;

    while (head < tail) {
      final idx = queue[head++];
      final cx = idx % gridW;
      final cy = idx ~/ gridW;

      if (cx > 0) {
        final left = idx - 1;
        if (grid[left] == 0) {
          grid[left] = 2;
          queue[tail++] = left;
        }
      }
      if (cx < gridW - 1) {
        final right = idx + 1;
        if (grid[right] == 0) {
          grid[right] = 2;
          queue[tail++] = right;
        }
      }
      if (cy > 0) {
        final up = idx - gridW;
        if (grid[up] == 0) {
          grid[up] = 2;
          queue[tail++] = up;
        }
      }
      if (cy < gridH - 1) {
        final down = idx + gridW;
        if (grid[down] == 0) {
          grid[down] = 2;
          queue[tail++] = down;
        }
      }
    }

    final fillPoints = <DrawingPoint>[];
    final double invScaleX = pw / gridW;
    final double invScaleY = ph / gridH;

    for (int y = 0; y < gridH; y++) {
      int x = 0;
      final rowOffset = y * gridW;
      while (x < gridW) {
        if (grid[rowOffset + x] == 2) {
          final startSpanX = x;
          while (x < gridW && grid[rowOffset + x] == 2) {
            x++;
          }
          final endSpanX = x;
          fillPoints.add(DrawingPoint(
            x: startSpanX * invScaleX,
            y: y * invScaleY,
          ));
          fillPoints.add(DrawingPoint(
            x: endSpanX * invScaleX,
            y: (y + 1) * invScaleY,
          ));
        } else {
          x++;
        }
      }
    }

    if (fillPoints.isEmpty) return null;

    final ts = _nextTimestampMs();
    final fillStroke = DrawingStroke(
      id: _nextStrokeId(ts),
      authorId: myId,
      authorNickname: _myNickname,
      tool: DrawingTool.bucket,
      color: selectedColor,
      strokeWidth: 1.0,
      opacity: opacity,
      createdAtMs: ts,
      points: fillPoints,
    );

    _insertSorted(fillStroke);
    _undoStack.add(_HistoryEntry(_HistoryOp.addStroke, fillStroke));
    _redoStack.clear();
    notifyListeners();
    return fillStroke;
  }

  void _paintGridDisk(
    Uint8List grid,
    int w,
    int h,
    int cx,
    int cy,
    int radius,
    int value,
  ) {
    final r2 = radius * radius;
    for (int ry = -radius; ry <= radius; ry++) {
      final ny = cy + ry;
      if (ny < 0 || ny >= h) continue;
      final rowOff = ny * w;
      for (int rx = -radius; rx <= radius; rx++) {
        final nx = cx + rx;
        if (nx < 0 || nx >= w) continue;
        if (rx * rx + ry * ry <= r2) {
          grid[rowOff + nx] = value;
        }
      }
    }
  }

  void _rasterizeLine(
    Uint8List grid,
    int w,
    int h,
    int x0,
    int y0,
    int x1,
    int y1,
    int radius,
    int value,
  ) {
    int dx = (x1 - x0).abs();
    int dy = (y1 - y0).abs();
    int sx = x0 < x1 ? 1 : -1;
    int sy = y0 < y1 ? 1 : -1;
    int err = dx - dy;

    int gx0 = x0;
    int gy0 = y0;

    while (true) {
      _paintGridDisk(grid, w, h, gx0, gy0, radius, value);
      if (gx0 == x1 && gy0 == y1) break;
      final int e2 = 2 * err;
      if (e2 > -dy) {
        err -= dy;
        gx0 += sx;
      }
      if (e2 < dx) {
        err += dx;
        gy0 += sy;
      }
    }
  }

  void loadInitialStrokes(List<DrawingStroke> loadedStrokes) {
    mergeRemoteSync(strokes: loadedStrokes);
  }

  @override
  void dispose() {
    _cursorExpiryTimer?.cancel();
    transformController.dispose();
    super.dispose();
  }
}
