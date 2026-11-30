// lib/features/canvas/models/drawing_stroke.dart
import 'package:flutter/material.dart';

enum CanvasPaperStyle {
  dots,
  grid,
  plain,
  night,
}

extension CanvasPaperStyleExt on CanvasPaperStyle {
  String get label {
    switch (this) {
      case CanvasPaperStyle.dots:
        return 'Noktalı';
      case CanvasPaperStyle.grid:
        return 'Kareli';
      case CanvasPaperStyle.plain:
        return 'Düz';
      case CanvasPaperStyle.night:
        return 'Gece';
    }
  }

  static CanvasPaperStyle fromName(String? name) {
    return CanvasPaperStyle.values.firstWhere(
      (s) => s.name == name,
      orElse: () => CanvasPaperStyle.dots,
    );
  }
}

enum CanvasPaperPreset {
  portrait(label: 'Dikey', width: 1800.0, height: 2400.0),
  landscape(label: 'Yatay', width: 2400.0, height: 1800.0),
  square(label: 'Kare', width: 2000.0, height: 2000.0),
  wide(label: 'Geniş', width: 2560.0, height: 1440.0);

  const CanvasPaperPreset({
    required this.label,
    required this.width,
    required this.height,
  });

  final String label;
  final double width;
  final double height;

  static CanvasPaperPreset fromName(String? name) {
    return CanvasPaperPreset.values.firstWhere(
      (p) => p.name == name,
      orElse: () => CanvasPaperPreset.portrait,
    );
  }
}

enum DrawingTool {
  pen, // İnce tükenmez / kurşun kalem
  brush, // Yumuşak fırça / suluboya
  highlighter, // Yarı saydam fosforlu kalem
  bucket, // Boya kovası (kapalı alanı doldurur)
  pawStamp, // Pati damgası 🐾
  heartStamp, // Kalp damgası 💖
  eraser, // Silgi (Klasik alan/piksel silgisi)
  strokeEraser, // Çizgi Silgisi (Dokunulan çizgiyi tamamen siler)
  hand, // El / Kaydır (Ekranda gezinme / pan aracı)
}

extension DrawingToolExt on DrawingTool {
  bool get isEraser => this == DrawingTool.eraser;
  bool get isStrokeEraser => this == DrawingTool.strokeEraser;
  bool get isBucket => this == DrawingTool.bucket;
  bool get isHand => this == DrawingTool.hand;
  bool get isAnyEraser => isEraser || isStrokeEraser;

  String get label {
    switch (this) {
      case DrawingTool.pen:
        return 'Kalem';
      case DrawingTool.brush:
        return 'Fırça (F)';
      case DrawingTool.highlighter:
        return 'Fosforlu';
      case DrawingTool.bucket:
        return 'Kova (B)';
      case DrawingTool.pawStamp:
        return 'Pati İzi';
      case DrawingTool.heartStamp:
        return 'Kalp';
      case DrawingTool.eraser:
        return 'Alan Silgi';
      case DrawingTool.strokeEraser:
        return 'Çizgi Sil (E)';
      case DrawingTool.hand:
        return 'Kaydır (H)';
    }
  }

  IconData get icon {
    switch (this) {
      case DrawingTool.pen:
        return Icons.edit_rounded;
      case DrawingTool.brush:
        return Icons.brush_rounded;
      case DrawingTool.highlighter:
        return Icons.format_paint_rounded;
      case DrawingTool.bucket:
        return Icons.format_color_fill_rounded;
      case DrawingTool.pawStamp:
        return Icons.pets_rounded;
      case DrawingTool.heartStamp:
        return Icons.favorite_rounded;
      case DrawingTool.eraser:
        return Icons.auto_fix_normal_rounded;
      case DrawingTool.strokeEraser:
        return Icons.delete_sweep_rounded;
      case DrawingTool.hand:
        return Icons.pan_tool_rounded;
    }
  }
}

class DrawingPoint {
  const DrawingPoint({
    required this.x,
    required this.y,
    this.pressure = 1.0,
  });

  final double x;
  final double y;
  final double pressure;

  Offset get offset => Offset(x, y);

  Map<String, dynamic> toMap() => {
        'x': _round1(x),
        'y': _round1(y),
        if (pressure != 1.0) 'p': _round2(pressure),
      };

  factory DrawingPoint.fromMap(Map<String, dynamic> map) => DrawingPoint(
        x: (map['x'] as num).toDouble(),
        y: (map['y'] as num).toDouble(),
        pressure: (map['p'] as num?)?.toDouble() ?? 1.0,
      );

  /// Hem sıkıştırılmış düz [x0, y0, ...], hem {'pts': [...], 'p': [...]} hem de eski [{x, y, p}] formatını çözer.
  static List<DrawingPoint> decodeList(dynamic raw) {
    if (raw is Map) {
      final pts = raw['pts'];
      final pressures = raw['p'];
      if (pts is! List || pts.isEmpty) return [];
      final pList = pressures is List ? pressures : const <dynamic>[];
      final result = <DrawingPoint>[];
      int pIdx = 0;
      for (int i = 0; i + 1 < pts.length; i += 2) {
        final x = (pts[i] as num).toDouble();
        final y = (pts[i + 1] as num).toDouble();
        final pr = pIdx < pList.length ? (pList[pIdx] as num).toDouble() : 1.0;
        result.add(DrawingPoint(x: x, y: y, pressure: pr));
        pIdx++;
      }
      return result;
    }
    if (raw is! List || raw.isEmpty) return [];
    final first = raw.first;
    if (first is num) {
      final result = <DrawingPoint>[];
      for (int i = 0; i + 1 < raw.length; i += 2) {
        final x = (raw[i] as num).toDouble();
        final y = (raw[i + 1] as num).toDouble();
        result.add(DrawingPoint(x: x, y: y));
      }
      return result;
    }
    return raw
        .whereType<Map>()
        .map((m) => DrawingPoint.fromMap(m.cast<String, dynamic>()))
        .toList();
  }

  /// Tüm basınçlar 1.0 ise düz dizi [x, y, ...], değişkense {'pts': [...], 'p': [...]} üretir.
  static dynamic encodeList(List<DrawingPoint> points, {bool compact = true}) {
    if (!compact) {
      return points.map((p) => p.toMap()).toList();
    }
    final hasPressure = points.any((p) => p.pressure != 1.0);
    final flat = <double>[];
    for (final p in points) {
      flat.add(_round1(p.x));
      flat.add(_round1(p.y));
    }
    if (!hasPressure) {
      return flat;
    }
    return {
      'pts': flat,
      'p': [for (final p in points) _round2(p.pressure)],
    };
  }

  static double _round1(double v) => (v * 10).roundToDouble() / 10;
  static double _round2(double v) => (v * 100).roundToDouble() / 100;
}

class DrawingStroke {
  DrawingStroke({
    required this.id,
    required this.authorId,
    required this.authorNickname,
    required this.tool,
    required this.color,
    required this.strokeWidth,
    required this.opacity,
    this.createdAtMs = 0,
    List<DrawingPoint>? points,
  }) : points = points ?? [];

  final String id;
  final String authorId;
  final String authorNickname;
  final DrawingTool tool;
  final Color color;
  final double strokeWidth;
  final double opacity;
  final int createdAtMs;
  final List<DrawingPoint> points;

  bool get isEraser => tool == DrawingTool.eraser;
  bool get isBucketContour => tool == DrawingTool.bucket && strokeWidth >= 1.5;

  /// İki ekranda da aynı katman (z-order) sırasını garanti eden karşılaştırıcı.
  static int compareOrder(DrawingStroke a, DrawingStroke b) {
    final tsCmp = a.createdAtMs.compareTo(b.createdAtMs);
    if (tsCmp != 0) return tsCmp;
    return a.id.compareTo(b.id);
  }

  DrawingStroke copyWith({
    List<DrawingPoint>? points,
    int? createdAtMs,
  }) {
    return DrawingStroke(
      id: id,
      authorId: authorId,
      authorNickname: authorNickname,
      tool: tool,
      color: color,
      strokeWidth: strokeWidth,
      opacity: opacity,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      points: points ?? List.from(this.points),
    );
  }

  Map<String, dynamic> toMap({bool compact = true}) => {
        'id': id,
        'authorId': authorId,
        'authorNickname': authorNickname,
        'tool': tool.name,
        'color': color.toARGB32(),
        'strokeWidth': strokeWidth,
        'opacity': opacity,
        'ts': createdAtMs,
        'points': DrawingPoint.encodeList(points, compact: compact),
      };

  Map<String, dynamic> toDbRow(String roomId) => {
        'id': id,
        'room_id': roomId,
        'author_id': authorId,
        'author_nickname': authorNickname,
        'tool': tool.name,
        'color': color.toARGB32(),
        'stroke_width': strokeWidth,
        'opacity': opacity,
        'points': DrawingPoint.encodeList(points, compact: true),
        'client_ts': createdAtMs,
        'is_deleted': false,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };

  factory DrawingStroke.fromMap(Map<String, dynamic> map) {
    final toolStr = map['tool'] as String? ?? 'brush';
    final tool = DrawingTool.values.firstWhere(
      (t) => t.name == toolStr,
      orElse: () => DrawingTool.brush,
    );

    final points = DrawingPoint.decodeList(map['points']);
    final colorVal = (map['color'] as num?)?.toInt() ?? 0xFF4A403A;

    return DrawingStroke(
      id: map['id'] as String? ?? '',
      authorId: map['authorId'] as String? ?? '',
      authorNickname: map['authorNickname'] as String? ?? 'Partner',
      tool: tool,
      color: Color(colorVal),
      strokeWidth: (map['strokeWidth'] as num?)?.toDouble() ?? 4.0,
      opacity: (map['opacity'] as num?)?.toDouble() ?? 1.0,
      createdAtMs: (map['ts'] as num?)?.toInt() ?? 0,
      points: points,
    );
  }

  factory DrawingStroke.fromDbRow(Map<String, dynamic> row) {
    final toolStr = row['tool'] as String? ?? 'brush';
    final tool = DrawingTool.values.firstWhere(
      (t) => t.name == toolStr,
      orElse: () => DrawingTool.brush,
    );

    return DrawingStroke(
      id: row['id'] as String? ?? '',
      authorId: row['author_id'] as String? ?? '',
      authorNickname: row['author_nickname'] as String? ?? 'Partner',
      tool: tool,
      color: Color((row['color'] as num?)?.toInt() ?? 0xFF4A403A),
      strokeWidth: (row['stroke_width'] as num?)?.toDouble() ?? 4.0,
      opacity: (row['opacity'] as num?)?.toDouble() ?? 1.0,
      createdAtMs: (row['client_ts'] as num?)?.toInt() ?? 0,
      points: DrawingPoint.decodeList(row['points']),
    );
  }
}
