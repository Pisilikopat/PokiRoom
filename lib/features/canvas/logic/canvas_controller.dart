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
      if (stroke.isBucketContour) {
        return _contourContainsPoint(stroke.points, point.dx, point.dy);
      }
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

  bool _contourContainsPoint(List<DrawingPoint> points, double px, double py) {
    bool inside = false;
    int i = 0;
    while (i < points.length) {
      int end = i + 1;
      while (end < points.length && points[end].pressure > 0.05) {
        end++;
      }
      final count = end - i;
      if (count >= 3) {
        for (int a = 0; a < count; a++) {
          final p1 = points[i + a];
          final p2 = points[i + ((a + 1) % count)];
          final crossesY = (p1.y > py) != (p2.y > py);
          if (crossesY) {
            final intersectX =
                (p2.x - p1.x) * (py - p1.y) / (p2.y - p1.y) + p1.x;
            if (px < intersectX) {
              inside = !inside;
            }
          }
        }
      }
      i = end;
    }
    return inside;
  }

  /// Gerçek Skia/CanvasKit çıktısından piksel hassasiyetli ve pürüzsüz konturlu kova dolgu üretir.
  DrawingStroke? fillFromRgba({
    required Offset worldPoint,
    required Uint8List rgba,
    required int gridW,
    required int gridH,
    double? paperWidth,
    double? paperHeight,
  }) {
    final pw = paperWidth ?? this.paperWidth;
    final ph = paperHeight ?? this.paperHeight;
    if (worldPoint.dx < 0 ||
        worldPoint.dx > pw ||
        worldPoint.dy < 0 ||
        worldPoint.dy > ph ||
        gridW <= 0 ||
        gridH <= 0 ||
        rgba.length < gridW * gridH * 4) {
      return null;
    }

    if (_strokes.isEmpty) {
      return fillFullPaper(paperWidth: pw, paperHeight: ph);
    }

    final int startX = (worldPoint.dx * gridW / pw).floor().clamp(0, gridW - 1);
    final int startY = (worldPoint.dy * gridH / ph).floor().clamp(0, gridH - 1);
    final int startIdx = startY * gridW + startX;
    final int sOff = startIdx << 2;

    final int sr = rgba[sOff];
    final int sg = rgba[sOff + 1];
    final int sb = rgba[sOff + 2];
    final int sa = rgba[sOff + 3];
    final bool fillingEmpty = sa < 36;

    // Zaten aynı renk ve saydamlıktaki dolu alana dokunulduysa gereksiz yeni katman ekleme
    if (!fillingEmpty) {
      final int targetA = (opacity.clamp(0.04, 1.0) * 255).round();
      final double alphaRatio = targetA / 255.0;
      final int targetR = ((selectedColor.r * 255.0) * alphaRatio).round();
      final int targetG = ((selectedColor.g * 255.0) * alphaRatio).round();
      final int targetB = ((selectedColor.b * 255.0) * alphaRatio).round();
      if ((sr - targetR).abs() <= 8 &&
          (sg - targetG).abs() <= 8 &&
          (sb - targetB).abs() <= 8 &&
          (sa - targetA).abs() <= 8) {
        return null;
      }
    }

    bool matchesStart(int pixelIdx) {
      final int o = pixelIdx << 2;
      final int a = rgba[o + 3];
      if (fillingEmpty) {
        return a <= 36;
      }
      if (a < 24) return false;
      final int dr = (rgba[o] - sr).abs();
      final int dg = (rgba[o + 1] - sg).abs();
      final int db = (rgba[o + 2] - sb).abs();
      final int da = (a - sa).abs();
      return dr <= 32 &&
          dg <= 32 &&
          db <= 32 &&
          da <= 32 &&
          (dr + dg + db + da) <= 84;
    }

    final total = gridW * gridH;
    final mask = Uint8List(total);
    final queue = Int32List(total);
    int head = 0;
    int tail = 0;

    mask[startIdx] = 1;
    queue[tail++] = startIdx;

    int minX = startX, maxX = startX, minY = startY, maxY = startY;

    while (head < tail) {
      final int idx = queue[head++];
      final int cx = idx % gridW;
      final int cy = idx ~/ gridW;
      if (cx < minX) minX = cx;
      if (cx > maxX) maxX = cx;
      if (cy < minY) minY = cy;
      if (cy > maxY) maxY = cy;

      if (cx > 0) {
        final left = idx - 1;
        if (mask[left] == 0 && matchesStart(left)) {
          mask[left] = 1;
          queue[tail++] = left;
        }
      }
      if (cx < gridW - 1) {
        final right = idx + 1;
        if (mask[right] == 0 && matchesStart(right)) {
          mask[right] = 1;
          queue[tail++] = right;
        }
      }
      if (cy > 0) {
        final up = idx - gridW;
        if (mask[up] == 0 && matchesStart(up)) {
          mask[up] = 1;
          queue[tail++] = up;
        }
      }
      if (cy < gridH - 1) {
        final down = idx + gridW;
        if (mask[down] == 0 && matchesStart(down)) {
          mask[down] = 1;
          queue[tail++] = down;
        }
      }
    }

    // 2. Geçiş: Anti-aliasing kenar halesini beyaz boşluk bırakmadan yumuşakça kapat
    void tryAbsorbFringe(int nIdx, int nx, int ny) {
      if (mask[nIdx] != 0) return;
      final int o = nIdx << 2;
      final int na = rgba[o + 3];
      if (fillingEmpty) {
        if (na >= 130) return;
      } else {
        if (na == 0) return;
        final int diffSum = (rgba[o] - sr).abs() +
            (rgba[o + 1] - sg).abs() +
            (rgba[o + 2] - sb).abs() +
            (na - sa).abs();
        if (na >= 130 && diffSum > 195) return;
      }
      mask[nIdx] = 2;
      if (nx < minX) minX = nx;
      if (nx > maxX) maxX = nx;
      if (ny < minY) minY = ny;
      if (ny > maxY) maxY = ny;
    }

    for (int i = 0; i < tail; i++) {
      final int idx = queue[i];
      final int cx = idx % gridW;
      final int cy = idx ~/ gridW;
      if (cx > 0) tryAbsorbFringe(idx - 1, cx - 1, cy);
      if (cx < gridW - 1) tryAbsorbFringe(idx + 1, cx + 1, cy);
      if (cy > 0) tryAbsorbFringe(idx - gridW, cx, cy - 1);
      if (cy < gridH - 1) tryAbsorbFringe(idx + gridW, cx, cy + 1);
    }

    return _commitBucketFromMask(
      mask: mask,
      gridW: gridW,
      gridH: gridH,
      paperWidth: pw,
      paperHeight: ph,
      minX: minX,
      maxX: maxX,
      minY: minY,
      maxY: maxY,
    );
  }

  /// Tam kağıdı dolduran anlık 4-köşeli vektörel kova dolgu üretir.
  DrawingStroke fillFullPaper({
    double? paperWidth,
    double? paperHeight,
  }) {
    final pw = paperWidth ?? this.paperWidth;
    final ph = paperHeight ?? this.paperHeight;
    final ts = _nextTimestampMs();
    final stroke = DrawingStroke(
      id: _nextStrokeId(ts),
      authorId: myId,
      authorNickname: _myNickname,
      tool: DrawingTool.bucket,
      color: selectedColor,
      strokeWidth: 2.0,
      opacity: opacity,
      createdAtMs: ts,
      points: [
        const DrawingPoint(x: 0, y: 0, pressure: 0.0),
        DrawingPoint(x: pw, y: 0, pressure: 1.0),
        DrawingPoint(x: pw, y: ph, pressure: 1.0),
        DrawingPoint(x: 0, y: ph, pressure: 1.0),
      ],
    );
    _insertSorted(stroke);
    _undoStack.add(_HistoryEntry(_HistoryOp.addStroke, stroke));
    _redoStack.clear();
    notifyListeners();
    return stroke;
  }

  /// Boya Kovası (Bucket Tool) — Saf Dart renk-duyarlı + eğri & damga uyumlu hızlı BFS dolgu (test & fallback).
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

    if (_strokes.isEmpty) {
      return fillFullPaper(paperWidth: pw, paperHeight: ph);
    }

    final double longSide = math.max(pw, ph);
    final double scale = (1200.0 / longSide).clamp(0.25, 1.0);
    final int gridW = math.max(1, (pw * scale).round());
    final int gridH = math.max(1, (ph * scale).round());

    final double scaleX = gridW / pw;
    final double scaleY = gridH / ph;
    final double avgScale = (scaleX + scaleY) * 0.5;

    final colorGrid = Uint32List(gridW * gridH);

    // Mevcut çizgileri Z-order sırasıyla renk ızgarasına işle
    for (final stroke in _strokes) {
      if (stroke.tool == DrawingTool.bucket) {
        final fillRgb = stroke.color.toARGB32() | 0xFF000000;
        if (stroke.isBucketContour) {
          _rasterizeContourFill(
            colorGrid,
            gridW,
            gridH,
            stroke.points,
            scaleX,
            scaleY,
            fillRgb,
          );
        } else {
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
                colorGrid[rowOffset + x] = fillRgb;
              }
            }
          }
        }
        continue;
      }

      final int value =
          stroke.isEraser ? 0 : (stroke.color.toARGB32() | 0xFF000000);

      if (stroke.tool == DrawingTool.pawStamp ||
          stroke.tool == DrawingTool.heartStamp) {
        final double minSpacing = math.max(22.0, stroke.strokeWidth * 2.9);
        final double rCells = (stroke.strokeWidth * 1.45 * avgScale).clamp(1.0, 40.0);
        Offset? lastDrawn;
        for (final p in stroke.points) {
          if (lastDrawn != null &&
              (p.offset - lastDrawn).distance < minSpacing) {
            continue;
          }
          lastDrawn = p.offset;
          _paintGridDisk(
            colorGrid,
            gridW,
            gridH,
            (p.x * scaleX).round(),
            (p.y * scaleY).round(),
            rCells,
            value,
          );
        }
        continue;
      }

      final double effectiveStrokeWidth = stroke.isEraser
          ? stroke.strokeWidth * 2.2
          : (stroke.tool == DrawingTool.highlighter
              ? stroke.strokeWidth * 2.0
              : stroke.strokeWidth);
      final double rCells = (effectiveStrokeWidth * 0.5 * avgScale).clamp(0.45, 28.0);

      if (stroke.points.length == 1) {
        final p = stroke.points[0];
        _paintGridDisk(
          colorGrid,
          gridW,
          gridH,
          (p.x * scaleX).round(),
          (p.y * scaleY).round(),
          rCells,
          value,
        );
        continue;
      }

      // Kuadratik Bezier orta nokta alt-örneklemesi ile eğri duvarlarını doğru çiz
      Offset prev = stroke.points[0].offset;
      for (int i = 0; i < stroke.points.length - 1; i++) {
        final p0 = stroke.points[i].offset;
        final p1 = stroke.points[i + 1].offset;
        final mid = Offset((p0.dx + p1.dx) * 0.5, (p0.dy + p1.dy) * 0.5);
        final quarter = Offset(
          0.25 * prev.dx + 0.5 * p0.dx + 0.25 * mid.dx,
          0.25 * prev.dy + 0.5 * p0.dy + 0.25 * mid.dy,
        );
        _rasterizeLine(
          colorGrid,
          gridW,
          gridH,
          (prev.dx * scaleX).round(),
          (prev.dy * scaleY).round(),
          (quarter.dx * scaleX).round(),
          (quarter.dy * scaleY).round(),
          rCells,
          value,
        );
        _rasterizeLine(
          colorGrid,
          gridW,
          gridH,
          (quarter.dx * scaleX).round(),
          (quarter.dy * scaleY).round(),
          (mid.dx * scaleX).round(),
          (mid.dy * scaleY).round(),
          rCells,
          value,
        );
        prev = mid;
      }
      final last = stroke.points.last.offset;
      _rasterizeLine(
        colorGrid,
        gridW,
        gridH,
        (prev.dx * scaleX).round(),
        (prev.dy * scaleY).round(),
        (last.dx * scaleX).round(),
        (last.dy * scaleY).round(),
        rCells,
        value,
      );
    }

    final startX = (worldPoint.dx * scaleX).floor().clamp(0, gridW - 1);
    final startY = (worldPoint.dy * scaleY).floor().clamp(0, gridH - 1);
    final startIdx = startY * gridW + startX;
    final int startColor = colorGrid[startIdx];
    final int newRgb = selectedColor.toARGB32() | 0xFF000000;
    if (startColor != 0 && startColor == newRgb) {
      return null;
    }

    final mask = Uint8List(gridW * gridH);
    final queue = Int32List(gridW * gridH);
    int head = 0;
    int tail = 0;

    mask[startIdx] = 1;
    queue[tail++] = startIdx;

    int minX = startX, maxX = startX, minY = startY, maxY = startY;

    while (head < tail) {
      final idx = queue[head++];
      final cx = idx % gridW;
      final cy = idx ~/ gridW;
      if (cx < minX) minX = cx;
      if (cx > maxX) maxX = cx;
      if (cy < minY) minY = cy;
      if (cy > maxY) maxY = cy;

      if (cx > 0) {
        final left = idx - 1;
        if (mask[left] == 0 && colorGrid[left] == startColor) {
          mask[left] = 1;
          queue[tail++] = left;
        }
      }
      if (cx < gridW - 1) {
        final right = idx + 1;
        if (mask[right] == 0 && colorGrid[right] == startColor) {
          mask[right] = 1;
          queue[tail++] = right;
        }
      }
      if (cy > 0) {
        final up = idx - gridW;
        if (mask[up] == 0 && colorGrid[up] == startColor) {
          mask[up] = 1;
          queue[tail++] = up;
        }
      }
      if (cy < gridH - 1) {
        final down = idx + gridW;
        if (mask[down] == 0 && colorGrid[down] == startColor) {
          mask[down] = 1;
          queue[tail++] = down;
        }
      }
    }

    return _commitBucketFromMask(
      mask: mask,
      gridW: gridW,
      gridH: gridH,
      paperWidth: pw,
      paperHeight: ph,
      minX: minX,
      maxX: maxX,
      minY: minY,
      maxY: maxY,
    );
  }

  DrawingStroke? _commitBucketFromMask({
    required Uint8List mask,
    required int gridW,
    required int gridH,
    required double paperWidth,
    required double paperHeight,
    required int minX,
    required int maxX,
    required int minY,
    required int maxY,
  }) {
    final fillPoints = _traceSmoothContours(
      mask: mask,
      gridW: gridW,
      gridH: gridH,
      paperWidth: paperWidth,
      paperHeight: paperHeight,
      minX: minX,
      maxX: maxX,
      minY: minY,
      maxY: maxY,
    );
    if (fillPoints.isEmpty) return null;

    final ts = _nextTimestampMs();
    final fillStroke = DrawingStroke(
      id: _nextStrokeId(ts),
      authorId: myId,
      authorNickname: _myNickname,
      tool: DrawingTool.bucket,
      color: selectedColor,
      strokeWidth: 2.0,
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

  /// İkili maske bölgesinin tüm dış sınır ve iç boşluklarını Ramer-Douglas-Peucker ile pürüzsüzleştirip vektörleştirir.
  List<DrawingPoint> _traceSmoothContours({
    required Uint8List mask,
    required int gridW,
    required int gridH,
    required double paperWidth,
    required double paperHeight,
    required int minX,
    required int maxX,
    required int minY,
    required int maxY,
  }) {
    final int stride = gridW + 1;
    final outMask = Uint8List((gridW + 1) * (gridH + 1));

    for (int y = minY; y <= maxY; y++) {
      final int rowOff = y * gridW;
      for (int x = minX; x <= maxX; x++) {
        if (mask[rowOff + x] == 0) continue;
        if (y == 0 || mask[rowOff - gridW + x] == 0) {
          outMask[y * stride + x] |= 1; // E
        }
        if (x == gridW - 1 || mask[rowOff + x + 1] == 0) {
          outMask[y * stride + x + 1] |= 2; // S
        }
        if (y == gridH - 1 || mask[rowOff + gridW + x] == 0) {
          outMask[(y + 1) * stride + x + 1] |= 4; // W
        }
        if (x == 0 || mask[rowOff + x - 1] == 0) {
          outMask[(y + 1) * stride + x] |= 8; // N
        }
      }
    }

    const dx = <int>[1, 0, -1, 0];
    const dy = <int>[0, 1, 0, -1];
    final loops = <({List<({int x, int y})> pts, int absArea2})>[];
    final int safetyLimit = (maxX - minX + 3) * (maxY - minY + 3) * 4;

    for (int vy = minY; vy <= maxY + 1; vy++) {
      for (int vx = minX; vx <= maxX + 1; vx++) {
        while (outMask[vy * stride + vx] != 0) {
          final int firstBits = outMask[vy * stride + vx];
          int startDir = 0;
          for (int d = 0; d < 4; d++) {
            if ((firstBits & (1 << d)) != 0) {
              startDir = d;
              break;
            }
          }

          final raw = <({int x, int y})>[];
          int curX = vx;
          int curY = vy;
          outMask[vy * stride + vx] &= ~(1 << startDir);
          raw.add((x: curX, y: curY));
          curX += dx[startDir];
          curY += dy[startDir];
          int prevDir = startDir;
          int steps = 0;

          while ((curX != vx || curY != vy) && steps < safetyLimit) {
            steps++;
            final int cIdx = curY * stride + curX;
            final int bits = outMask[cIdx];
            if (bits == 0) break;

            int nextDir = -1;
            final int rightTurn = (prevDir + 1) & 3;
            final int leftTurn = (prevDir + 3) & 3;
            final int uTurn = (prevDir + 2) & 3;
            for (final candidate in [rightTurn, prevDir, leftTurn, uTurn]) {
              if ((bits & (1 << candidate)) != 0) {
                nextDir = candidate;
                break;
              }
            }
            if (nextDir == -1) break;

            outMask[cIdx] &= ~(1 << nextDir);
            if (nextDir != prevDir) {
              raw.add((x: curX, y: curY));
            }
            curX += dx[nextDir];
            curY += dy[nextDir];
            prevDir = nextDir;
          }

          if (prevDir == startDir && raw.length >= 2) {
            raw.removeAt(0);
          }
          if (raw.length < 3) continue;

          int area2 = 0;
          for (int i = 0; i < raw.length; i++) {
            final a = raw[i];
            final b = raw[(i + 1) % raw.length];
            area2 += a.x * b.y - b.x * a.y;
          }
          loops.add((pts: raw, absArea2: area2.abs()));
        }
      }
    }

    if (loops.isEmpty) return const [];

    loops.sort((a, b) => b.absArea2.compareTo(a.absArea2));

    final double invScaleX = paperWidth / gridW;
    final double invScaleY = paperHeight / gridH;
    final outPoints = <DrawingPoint>[];

    for (int li = 0; li < loops.length; li++) {
      final loop = loops[li];
      // Büyük dış sınırı koru; anti-aliasing köşesindeki tek piksellik mikro iğne deliklerini atla
      if (li > 0 && loop.absArea2 < 4) continue;

      final simplified = _simplifyClosedPolygon(loop.pts, epsilon: 0.72);
      if (simplified.length < 3) continue;

      for (int i = 0; i < simplified.length; i++) {
        final v = simplified[i];
        outPoints.add(DrawingPoint(
          x: (v.x * invScaleX).clamp(0.0, paperWidth),
          y: (v.y * invScaleY).clamp(0.0, paperHeight),
          pressure: i == 0 ? 0.0 : 1.0,
        ));
      }
    }
    return outPoints;
  }

  List<({int x, int y})> _simplifyClosedPolygon(
    List<({int x, int y})> pts, {
    required double epsilon,
  }) {
    if (pts.length <= 4) return pts;

    int splitIdx = 0;
    double maxDistSq = -1.0;
    final p0 = pts[0];
    for (int i = 1; i < pts.length; i++) {
      final dx = (pts[i].x - p0.x).toDouble();
      final dy = (pts[i].y - p0.y).toDouble();
      final d2 = dx * dx + dy * dy;
      if (d2 > maxDistSq) {
        maxDistSq = d2;
        splitIdx = i;
      }
    }
    if (splitIdx == 0) return pts;

    final chainA = pts.sublist(0, splitIdx + 1);
    final chainB = [...pts.sublist(splitIdx), p0];

    final simA = _rdpOpen(chainA, epsilon);
    final simB = _rdpOpen(chainB, epsilon);

    final merged = <({int x, int y})>[
      ...simA.sublist(0, simA.length - 1),
      ...simB.sublist(0, simB.length - 1),
    ];
    return merged.length >= 3 ? merged : pts;
  }

  List<({int x, int y})> _rdpOpen(List<({int x, int y})> pts, double epsilon) {
    if (pts.length <= 2) return pts;
    final epsSq = epsilon * epsilon;
    final keep = List<bool>.filled(pts.length, false);
    keep[0] = true;
    keep[pts.length - 1] = true;

    final stack = <({int start, int end})>[(start: 0, end: pts.length - 1)];
    while (stack.isNotEmpty) {
      final range = stack.removeLast();
      final a = pts[range.start];
      final b = pts[range.end];
      final abx = (b.x - a.x).toDouble();
      final aby = (b.y - a.y).toDouble();
      final abLenSq = abx * abx + aby * aby;

      double bestDistSq = -1.0;
      int bestIdx = -1;
      for (int i = range.start + 1; i < range.end; i++) {
        final p = pts[i];
        final apx = (p.x - a.x).toDouble();
        final apy = (p.y - a.y).toDouble();
        final double distSq;
        if (abLenSq <= 1e-9) {
          distSq = apx * apx + apy * apy;
        } else {
          final cross = apx * aby - apy * abx;
          distSq = (cross * cross) / abLenSq;
        }
        if (distSq > bestDistSq) {
          bestDistSq = distSq;
          bestIdx = i;
        }
      }

      if (bestIdx != -1 && bestDistSq > epsSq) {
        keep[bestIdx] = true;
        if (bestIdx - range.start > 1) {
          stack.add((start: range.start, end: bestIdx));
        }
        if (range.end - bestIdx > 1) {
          stack.add((start: bestIdx, end: range.end));
        }
      }
    }

    return [
      for (int i = 0; i < pts.length; i++)
        if (keep[i]) pts[i],
    ];
  }

  void _rasterizeContourFill(
    Uint32List grid,
    int gridW,
    int gridH,
    List<DrawingPoint> points,
    double scaleX,
    double scaleY,
    int fillRgb,
  ) {
    final contours = <List<Offset>>[];
    int i = 0;
    double minY = double.infinity;
    double maxY = -double.infinity;
    while (i < points.length) {
      int end = i + 1;
      while (end < points.length && points[end].pressure > 0.05) {
        end++;
      }
      if (end - i >= 3) {
        final loop = <Offset>[];
        for (int k = i; k < end; k++) {
          final gx = points[k].x * scaleX;
          final gy = points[k].y * scaleY;
          if (gy < minY) minY = gy;
          if (gy > maxY) maxY = gy;
          loop.add(Offset(gx, gy));
        }
        contours.add(loop);
      }
      i = end;
    }
    if (contours.isEmpty) return;

    final int yStart = minY.floor().clamp(0, gridH - 1);
    final int yEnd = maxY.ceil().clamp(0, gridH - 1);
    final xs = <double>[];

    for (int y = yStart; y <= yEnd; y++) {
      final double scanY = y + 0.5;
      xs.clear();
      for (final loop in contours) {
        for (int a = 0; a < loop.length; a++) {
          final p1 = loop[a];
          final p2 = loop[(a + 1) % loop.length];
          if ((p1.dy <= scanY && p2.dy > scanY) ||
              (p2.dy <= scanY && p1.dy > scanY)) {
            xs.add(p1.dx + (scanY - p1.dy) * (p2.dx - p1.dx) / (p2.dy - p1.dy));
          }
        }
      }
      if (xs.length < 2) continue;
      xs.sort();
      final int rowOff = y * gridW;
      for (int k = 0; k + 1 < xs.length; k += 2) {
        final int xStart = xs[k].floor().clamp(0, gridW - 1);
        final int xEnd = (xs[k + 1] - 0.01).floor().clamp(-1, gridW - 1);
        for (int x = xStart; x <= xEnd; x++) {
          grid[rowOff + x] = fillRgb;
        }
      }
    }
  }

  void _paintGridDisk(
    Uint32List grid,
    int w,
    int h,
    int cx,
    int cy,
    double radius,
    int value,
  ) {
    final rCeil = radius.ceil();
    final r2 = radius * radius;
    for (int ry = -rCeil; ry <= rCeil; ry++) {
      final ny = cy + ry;
      if (ny < 0 || ny >= h) continue;
      final rowOff = ny * w;
      for (int rx = -rCeil; rx <= rCeil; rx++) {
        final nx = cx + rx;
        if (nx < 0 || nx >= w) continue;
        if (rx * rx + ry * ry <= r2) {
          grid[rowOff + nx] = value;
        }
      }
    }
  }

  void _rasterizeLine(
    Uint32List grid,
    int w,
    int h,
    int x0,
    int y0,
    int x1,
    int y1,
    double radius,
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
