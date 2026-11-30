// lib/features/canvas/widgets/poki_canvas_painter.dart
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../logic/canvas_controller.dart';
import '../models/drawing_stroke.dart';

/// Kağıt dokusunu ve tamamlanmış çizgileri offscreen `ui.Picture` olarak önbellekte tutar.
/// Böylece parmak sürüklenirken 2700 nokta ve eski yüzlerce çizgi her karede yeniden çizilmez.
class CanvasRenderCache {
  ui.Picture? _paperPicture;
  double? _paperW;
  double? _paperH;
  CanvasPaperStyle? _paperStyle;

  ui.Picture? _strokesPicture;
  int _bakedRevision = -1;
  double? _strokesW;
  double? _strokesH;

  ui.Picture getPaperPicture(
    double width,
    double height,
    CanvasPaperStyle style,
  ) {
    if (_paperPicture != null &&
        _paperW == width &&
        _paperH == height &&
        _paperStyle == style) {
      return _paperPicture!;
    }

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    PokiCanvasPainter.drawPaperSheet(canvas, width, height, style);
    final next = recorder.endRecording();

    _paperPicture?.dispose();
    _paperPicture = next;
    _paperW = width;
    _paperH = height;
    _paperStyle = style;
    return next;
  }

  ui.Picture getBakedStrokesPicture(
    List<DrawingStroke> strokes,
    int revision,
    double width,
    double height,
  ) {
    if (_strokesPicture != null &&
        _bakedRevision == revision &&
        _strokesW == width &&
        _strokesH == height) {
      return _strokesPicture!;
    }

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    PokiCanvasPainter.drawInkLayer(
      canvas,
      strokes,
      Rect.fromLTWH(0, 0, width, height),
    );
    final next = recorder.endRecording();

    _strokesPicture?.dispose();
    _strokesPicture = next;
    _bakedRevision = revision;
    _strokesW = width;
    _strokesH = height;
    return next;
  }

  void dispose() {
    _paperPicture?.dispose();
    _paperPicture = null;
    _strokesPicture?.dispose();
    _strokesPicture = null;
    _bakedRevision = -1;
  }
}

class PokiCanvasPainter extends CustomPainter {
  PokiCanvasPainter({
    required this.controller,
    required this.cache,
    double? paperWidth,
    double? paperHeight,
    this.smoothedCursorPos,
    this.hoverWorldPos,
  })  : paperWidth = paperWidth ?? controller.paperWidth,
        paperHeight = paperHeight ?? controller.paperHeight,
        super(
          repaint: Listenable.merge([
            controller,
            controller.transformController,
            if (smoothedCursorPos != null) smoothedCursorPos,
            if (hoverWorldPos != null) hoverWorldPos,
          ]),
        );

  final CanvasController controller;
  final CanvasRenderCache cache;
  final double paperWidth;
  final double paperHeight;
  final ValueListenable<Offset?>? smoothedCursorPos;
  final ValueListenable<Offset?>? hoverWorldPos;

  static const Color paperBg = Color(0xFFFFFDF8);
  static const Color paperBorder = Color(0xFFEBE4D8);
  static const Color dotColor = Color(0xFFE4D8CA);
  static const Color gridLineColor = Color(0xFFEDE4D8);

  static const Color nightBg = Color(0xFF211E24);
  static const Color nightBorder = Color(0xFF3A3342);

  static Color backgroundFor(CanvasPaperStyle style) =>
      style == CanvasPaperStyle.night ? nightBg : paperBg;

  @override
  void paint(Canvas canvas, Size size) {
    final matrix = controller.transformController.value;
    canvas.save();
    canvas.transform(matrix.storage);

    final paperRect = Rect.fromLTWH(0, 0, paperWidth, paperHeight);
    final paperRRect = RRect.fromRectAndRadius(paperRect, const Radius.circular(16));

    // 1. Önbelleğe Alınmış Kağıt & Doku Katmanı
    final paperPic = cache.getPaperPicture(
      paperWidth,
      paperHeight,
      controller.paperStyle,
    );
    canvas.drawPicture(paperPic);

    // 2. Kağıt Sınırlarına Kırpılmış Mürekkep Katmanı
    canvas.save();
    canvas.clipRRect(paperRRect);

    final bakedPic = cache.getBakedStrokesPicture(
      controller.strokes,
      controller.strokesRevision,
      paperWidth,
      paperHeight,
    );

    final activeMine = controller.currentStroke;
    final activePartner = controller.partnerActiveStrokes.values;
    final anyActiveEraser = (activeMine?.isEraser ?? false) ||
        activePartner.any((s) => s.isEraser);

    // Aktif silgi varsa yalnızca mürekkep katmanını silmesi için saveLayer kullan
    if (anyActiveEraser) {
      canvas.saveLayer(paperRect, Paint());
    }

    canvas.drawPicture(bakedPic);

    if (activeMine != null) {
      drawStrokeDirect(canvas, activeMine, isActive: true);
    }

    for (final partnerStroke in activePartner) {
      drawStrokeDirect(canvas, partnerStroke, isActive: true);
    }

    if (anyActiveEraser) {
      canvas.restore();
    }

    // 3. Partner Canlı İmleci (Yumuşatılmış konum varsa onu kullan)
    final partnerCursor = controller.partnerCursor;
    if (partnerCursor != null) {
      final pos = smoothedCursorPos?.value ?? partnerCursor.position;
      _drawPartnerCursor(
        canvas,
        PartnerCursor(
          position: pos,
          nickname: partnerCursor.nickname,
          color: partnerCursor.color,
        ),
      );
    }

    canvas.restore(); // clip

    // 4. Masaüstü fare üzerine gelince fırça/silgi çap önizleme halkası
    final hoverPos = hoverWorldPos?.value;
    if (hoverPos != null &&
        CanvasController.isNearPaper(
          hoverPos,
          paperWidth: paperWidth,
          paperHeight: paperHeight,
          margin: 24.0,
        )) {
      _drawHoverBrushPreview(canvas, hoverPos, matrix.storage[0]);
    }

    canvas.restore(); // transform
  }

  void _drawHoverBrushPreview(
    Canvas canvas,
    Offset worldPos,
    double zoomScale,
  ) {
    final tool = controller.selectedTool;
    if (tool == DrawingTool.hand) return;

    final invScale = (1.0 / (zoomScale <= 0 ? 1.0 : zoomScale)).clamp(0.15, 4.0);
    final isBucket = tool == DrawingTool.bucket;
    final radius = isBucket
        ? (6.0 * invScale)
        : (controller.strokeWidth * 0.5).clamp(2.0, 48.0);
    final isEraser =
        tool == DrawingTool.eraser || tool == DrawingTool.strokeEraser;
    final isNight = controller.paperStyle == CanvasPaperStyle.night;

    final outerColor = isNight
        ? Colors.black.withValues(alpha: 0.55)
        : Colors.white.withValues(alpha: 0.80);
    final innerColor = isBucket
        ? controller.selectedColor.withValues(alpha: 0.92)
        : (isEraser
            ? const Color(0xFFE05263).withValues(alpha: 0.88)
            : (isNight
                ? Colors.white.withValues(alpha: 0.88)
                : const Color(0xFF2D2725).withValues(alpha: 0.75)));

    canvas.drawCircle(
      worldPos,
      radius,
      Paint()
        ..color = outerColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6 * invScale,
    );
    canvas.drawCircle(
      worldPos,
      radius,
      Paint()
        ..color = innerColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3 * invScale,
    );
    if (isBucket) {
      canvas.drawCircle(
        worldPos,
        2.2 * invScale,
        Paint()
          ..color = innerColor
          ..style = PaintingStyle.fill,
      );
    }
  }

  /// Kağıt zeminini, gölgesini ve kılavuz dokusunu çizer (ekran & PNG export paylaşır).
  static void drawPaperSheet(
    Canvas canvas,
    double width,
    double height,
    CanvasPaperStyle style, {
    bool includeShadow = true,
  }) {
    final paperRect = Rect.fromLTWH(0, 0, width, height);
    final paperRRect = RRect.fromRectAndRadius(paperRect, const Radius.circular(16));
    final isNight = style == CanvasPaperStyle.night;

    if (includeShadow) {
      final shadowPaint = Paint()
        ..color = Colors.black.withValues(alpha: 0.06)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14);
      canvas.drawRRect(paperRRect.shift(const Offset(0, 5)), shadowPaint);
    }

    canvas.drawRRect(
      paperRRect,
      Paint()..color = isNight ? nightBg : paperBg,
    );

    canvas.drawRRect(
      paperRRect,
      Paint()
        ..color = isNight ? nightBorder : paperBorder
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );

    canvas.save();
    canvas.clipRRect(paperRRect);

    switch (style) {
      case CanvasPaperStyle.dots:
        final points = <Offset>[];
        const double step = 40.0;
        for (double x = step; x < width; x += step) {
          for (double y = step; y < height; y += step) {
            points.add(Offset(x, y));
          }
        }
        final dotPaint = Paint()
          ..color = dotColor
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round;
        canvas.drawPoints(ui.PointMode.points, points, dotPaint);
      case CanvasPaperStyle.grid:
        final linePaint = Paint()
          ..color = gridLineColor
          ..strokeWidth = 1.0;
        const double step = 40.0;
        for (double x = step; x < width; x += step) {
          canvas.drawLine(Offset(x, 0), Offset(x, height), linePaint);
        }
        for (double y = step; y < height; y += step) {
          canvas.drawLine(Offset(0, y), Offset(width, y), linePaint);
        }
      case CanvasPaperStyle.night:
        final starPoints = <Offset>[];
        const double step = 80.0;
        for (double x = step * 0.5; x < width; x += step) {
          for (double y = step * 0.5; y < height; y += step) {
            starPoints.add(Offset(x, y));
          }
        }
        final starPaint = Paint()
          ..color = Colors.white.withValues(alpha: 0.14)
          ..strokeWidth = 2.0
          ..strokeCap = StrokeCap.round;
        canvas.drawPoints(ui.PointMode.points, starPoints, starPaint);
      case CanvasPaperStyle.plain:
        break;
    }

    canvas.restore();
  }

  /// Tüm tamamlanmış çizgileri silgilerle uyumlu katmana çizer.
  static void drawInkLayer(
    Canvas canvas,
    List<DrawingStroke> strokes,
    Rect bounds,
  ) {
    final hasEraser = strokes.any((s) => s.isEraser);
    if (hasEraser) {
      canvas.saveLayer(bounds, Paint());
    }
    for (final stroke in strokes) {
      drawStrokeDirect(canvas, stroke, isActive: false);
    }
    if (hasEraser) {
      canvas.restore();
    }
  }

  /// Tamamlanmış çizimleri şeffaf arka planlı RGBA tampona rasterize eder (piksel hassas kova dolgu için).
  static Future<({Uint8List rgba, int width, int height})?> rasterizeInkRgba({
    required List<DrawingStroke> strokes,
    required double paperWidth,
    required double paperHeight,
    int maxDimension = 1200,
  }) async {
    final longSide = math.max(paperWidth, paperHeight);
    if (longSide <= 0) return null;
    final double scale = (maxDimension / longSide).clamp(0.25, 1.0);
    final int outW = math.max(1, (paperWidth * scale).round());
    final int outH = math.max(1, (paperHeight * scale).round());

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    if (scale != 1.0) {
      canvas.scale(scale, scale);
    }
    final paperRect = Rect.fromLTWH(0, 0, paperWidth, paperHeight);
    canvas.clipRect(paperRect);
    drawInkLayer(canvas, strokes, paperRect);

    final picture = recorder.endRecording();
    ui.Image? image;
    try {
      image = await picture.toImage(outW, outH);
      final byteData =
          await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (byteData == null) return null;
      return (
        rgba: byteData.buffer.asUint8List(),
        width: outW,
        height: outH,
      );
    } finally {
      image?.dispose();
      picture.dispose();
    }
  }

  /// PNG dışa aktarma için yüksek çözünürlüklü tam tuval oluşturur (`scale` ile boyut küçültülebilir).
  static Future<Uint8List?> renderToPngBytes({
    required List<DrawingStroke> strokes,
    required CanvasPaperStyle paperStyle,
    required double paperWidth,
    required double paperHeight,
    double scale = 1.0,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    if (scale != 1.0) {
      canvas.scale(scale, scale);
    }
    final paperRect = Rect.fromLTWH(0, 0, paperWidth, paperHeight);
    final paperRRect = RRect.fromRectAndRadius(paperRect, const Radius.circular(16));

    drawPaperSheet(canvas, paperWidth, paperHeight, paperStyle, includeShadow: false);

    canvas.save();
    canvas.clipRRect(paperRRect);
    drawInkLayer(canvas, strokes, paperRect);
    canvas.restore();

    final outW = math.max(1, (paperWidth * scale).round());
    final outH = math.max(1, (paperHeight * scale).round());

    final picture = recorder.endRecording();
    final image = await picture.toImage(outW, outH);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    return byteData?.buffer.asUint8List();
  }

  static void drawStrokeDirect(
    Canvas canvas,
    DrawingStroke stroke, {
    bool isActive = false,
  }) {
    if (stroke.points.isEmpty) return;

    if (stroke.tool == DrawingTool.bucket) {
      final path = Path();
      if (stroke.isBucketContour) {
        path.fillType = PathFillType.evenOdd;
        bool inSubpath = false;
        for (int i = 0; i < stroke.points.length; i++) {
          final p = stroke.points[i];
          if (p.pressure <= 0.05 || !inSubpath) {
            if (inSubpath) path.close();
            path.moveTo(p.x, p.y);
            inSubpath = true;
          } else {
            path.lineTo(p.x, p.y);
          }
        }
        if (inSubpath) path.close();
      } else {
        for (int i = 0; i < stroke.points.length - 1; i += 2) {
          final p1 = stroke.points[i];
          final p2 = stroke.points[i + 1];
          // Eski kova dikdörtgenleri için hafif dikiş bindirmesi
          path.addRect(
            Rect.fromLTRB(p1.x - 0.15, p1.y - 0.15, p2.x + 0.15, p2.y + 0.15),
          );
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.fill
          ..color = stroke.color.withValues(alpha: stroke.opacity.clamp(0.04, 1.0))
          ..isAntiAlias = true,
      );
      return;
    }

    if (stroke.tool == DrawingTool.pawStamp) {
      _drawPawStamps(canvas, stroke);
      return;
    }

    if (stroke.tool == DrawingTool.heartStamp) {
      _drawHeartStamps(canvas, stroke);
      return;
    }

    if (stroke.isEraser) {
      _drawUniformPath(
        canvas,
        stroke,
        paint: Paint()
          ..blendMode = BlendMode.clear
          ..strokeWidth = stroke.strokeWidth * 2.2
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke
          ..isAntiAlias = true,
        singlePointRadius: stroke.strokeWidth * 1.1,
      );
      return;
    }

    if (stroke.tool == DrawingTool.highlighter) {
      _drawUniformPath(
        canvas,
        stroke,
        paint: Paint()
          ..color = stroke.color.withValues(alpha: (stroke.opacity * 0.40).clamp(0.05, 0.7))
          ..strokeWidth = stroke.strokeWidth * 2.0
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke
          ..isAntiAlias = true,
        singlePointRadius: stroke.strokeWidth,
      );
      return;
    }

    // Kalem ve Fırça: hız/basınç duyarlı pürüzsüz çizgi + uç incelmesi
    _drawVariableStroke(
      canvas,
      stroke,
      isBrush: stroke.tool == DrawingTool.brush,
      isActive: isActive,
    );
  }

  static void _drawUniformPath(
    Canvas canvas,
    DrawingStroke stroke, {
    required Paint paint,
    required double singlePointRadius,
  }) {
    if (stroke.points.length == 1) {
      final p = stroke.points[0];
      canvas.drawCircle(
        p.offset,
        singlePointRadius,
        Paint()
          ..blendMode = paint.blendMode
          ..color = paint.color
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      );
      return;
    }

    final path = _buildSmoothPath(stroke.points);
    canvas.drawPath(path, paint);
  }

  static Path _buildSmoothPath(List<DrawingPoint> pts) {
    final path = Path()..moveTo(pts[0].x, pts[0].y);
    for (int i = 0; i < pts.length - 1; i++) {
      final p0 = pts[i];
      final p1 = pts[i + 1];
      final midX = (p0.x + p1.x) * 0.5;
      final midY = (p0.y + p1.y) * 0.5;
      path.quadraticBezierTo(p0.x, p0.y, midX, midY);
    }
    path.lineTo(pts.last.x, pts.last.y);
    return path;
  }

  static void _drawVariableStroke(
    Canvas canvas,
    DrawingStroke stroke, {
    required bool isBrush,
    required bool isActive,
  }) {
    final pts = stroke.points;
    final effectiveAlpha = stroke.opacity.clamp(0.04, 1.0);

    if (pts.length == 1) {
      final radius = stroke.strokeWidth * 0.5 * pts[0].pressure;
      if (isBrush) {
        canvas.drawCircle(
          pts[0].offset,
          radius * 1.45,
          Paint()
            ..color = stroke.color.withValues(alpha: effectiveAlpha * 0.22)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, stroke.strokeWidth * 0.26)
            ..style = PaintingStyle.fill,
        );
      }
      canvas.drawCircle(
        pts[0].offset,
        radius,
        Paint()
          ..color = stroke.color.withValues(alpha: effectiveAlpha)
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      );
      return;
    }

    // Yalnızca kullanıcı saydamlığı düşürdüğünde saveLayer ile katman opaklığı uygula
    final useLayer = effectiveAlpha < 0.99;
    Rect? layerBounds;
    if (useLayer) {
      double minX = double.infinity, minY = double.infinity;
      double maxX = -double.infinity, maxY = -double.infinity;
      for (final p in pts) {
        if (p.x < minX) minX = p.x;
        if (p.y < minY) minY = p.y;
        if (p.x > maxX) maxX = p.x;
        if (p.y > maxY) maxY = p.y;
      }
      final pad = stroke.strokeWidth * 1.6 + 6;
      layerBounds = Rect.fromLTRB(minX - pad, minY - pad, maxX + pad, maxY + pad);
    }

    // Fırça için yumuşak pastel suluboya dış hale (tek Path -> kendi üstünde koyulaşmaz)
    if (isBrush && pts.length >= 2) {
      final haloPath = _buildSmoothPath(pts);
      canvas.drawPath(
        haloPath,
        Paint()
          ..color = stroke.color.withValues(alpha: effectiveAlpha * 0.18)
          ..strokeWidth = stroke.strokeWidth * 1.5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, stroke.strokeWidth * 0.25)
          ..isAntiAlias = true,
      );
    }

    // Yarı saydamlıkta segment birleşme lekelerini sıfırlamak için katman opaklığı
    if (useLayer && layerBounds != null) {
      canvas.saveLayer(
        layerBounds,
        Paint()..color = Color.fromARGB((effectiveAlpha * 255).round().clamp(1, 255), 255, 255, 255),
      );
    }

    final segPaint = Paint()
      ..color = useLayer ? stroke.color.withValues(alpha: 1.0) : stroke.color
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;

    // Kuadratik alt bölme + başlangıç/bitiş zarif incelme (taper)
    final samples = _sampleSmoothRibbon(pts, isBrush: isBrush, isActive: isActive);
    for (int i = 0; i < samples.length - 1; i++) {
      final a = samples[i];
      final b = samples[i + 1];
      segPaint.strokeWidth =
          (stroke.strokeWidth * ((a.weight + b.weight) * 0.5)).clamp(0.8, 64.0);
      canvas.drawLine(a.pos, b.pos, segPaint);
    }

    if (useLayer && layerBounds != null) {
      canvas.restore();
    }
  }

  static List<({Offset pos, double weight})> _sampleSmoothRibbon(
    List<DrawingPoint> pts, {
    required bool isBrush,
    required bool isActive,
  }) {
    final out = <({Offset pos, double weight})>[];

    void addSample(Offset p, double pressure) {
      out.add((pos: p, weight: pressure));
    }

    if (pts.length == 2) {
      addSample(pts[0].offset, pts[0].pressure * 0.80);
      addSample(
        Offset((pts[0].x + pts[1].x) * 0.5, (pts[0].y + pts[1].y) * 0.5),
        (pts[0].pressure + pts[1].pressure) * 0.5,
      );
      addSample(pts[1].offset, pts[1].pressure * (isActive ? 0.92 : 0.72));
      return out;
    }

    addSample(pts[0].offset, pts[0].pressure * 0.72);

    Offset prevAnchor = pts[0].offset;
    double prevP = pts[0].pressure;

    for (int i = 0; i < pts.length - 1; i++) {
      final p0 = pts[i];
      final p1 = pts[i + 1];
      final mid = Offset((p0.x + p1.x) * 0.5, (p0.y + p1.y) * 0.5);
      final midP = (p0.pressure + p1.pressure) * 0.5;
      final ctrl = p0.offset;

      final segLen = (mid - prevAnchor).distance;
      final steps = segLen > 18 ? 3 : (segLen > 7 ? 2 : 1);

      for (int s = 1; s <= steps; s++) {
        final t = s / steps;
        final mt = 1.0 - t;
        final x = mt * mt * prevAnchor.dx + 2 * mt * t * ctrl.dx + t * t * mid.dx;
        final y = mt * mt * prevAnchor.dy + 2 * mt * t * ctrl.dy + t * t * mid.dy;
        final wp = prevP + (midP - prevP) * t;
        addSample(Offset(x, y), wp);
      }

      prevAnchor = mid;
      prevP = midP;
    }

    addSample(pts.last.offset, pts.last.pressure);

    // Başlangıç ve bitiş noktalarına hafif kaligrafi incelmesi uygula
    final int n = out.length;
    final int headTaper = math.min(3, n ~/ 3);
    for (int i = 0; i < headTaper; i++) {
      final factor = 0.68 + 0.32 * ((i + 1) / (headTaper + 1));
      out[i] = (pos: out[i].pos, weight: out[i].weight * factor);
    }
    if (!isActive && n >= 4) {
      final int tailTaper = math.min(isBrush ? 5 : 4, n ~/ 3);
      for (int j = 0; j < tailTaper; j++) {
        final idx = n - 1 - j;
        final factor = (isBrush ? 0.50 : 0.62) + (1.0 - (isBrush ? 0.50 : 0.62)) * ((j + 1) / (tailTaper + 1));
        out[idx] = (pos: out[idx].pos, weight: out[idx].weight * factor);
      }
    }

    return out;
  }

  static void _drawPawStamps(Canvas canvas, DrawingStroke stroke) {
    final paint = Paint()
      ..color = stroke.color.withValues(alpha: stroke.opacity * 0.9)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final double minSpacing = math.max(24.0, stroke.strokeWidth * 3.1);
    Offset? lastDrawn;
    int stepIndex = 0;

    for (final p in stroke.points) {
      double angle = 0.0;
      if (lastDrawn != null) {
        final delta = p.offset - lastDrawn;
        if (delta.distance < minSpacing) continue;
        // Çizgi yönüne dön + kedi yürüyüşü gibi hafif sağ/sol adım salınımı
        final wobble = (stepIndex.isEven ? 1 : -1) * 0.14;
        angle = math.atan2(delta.dy, delta.dx) + math.pi / 2 + wobble;
      }
      lastDrawn = p.offset;
      stepIndex++;

      final s = stroke.strokeWidth * 1.55;
      canvas.save();
      canvas.translate(p.x, p.y);
      canvas.rotate(angle);

      // Ana pati tabanı
      canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: s * 1.25, height: s * 0.95),
        paint,
      );
      // 4 parmak pedi
      canvas.drawCircle(Offset(-s * 0.55, -s * 0.55), s * 0.26, paint);
      canvas.drawCircle(Offset(-s * 0.19, -s * 0.85), s * 0.27, paint);
      canvas.drawCircle(Offset(s * 0.19, -s * 0.85), s * 0.27, paint);
      canvas.drawCircle(Offset(s * 0.55, -s * 0.55), s * 0.26, paint);

      canvas.restore();
    }
  }

  static void _drawHeartStamps(Canvas canvas, DrawingStroke stroke) {
    final paint = Paint()
      ..color = stroke.color.withValues(alpha: stroke.opacity * 0.9)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final double minSpacing = math.max(22.0, stroke.strokeWidth * 2.9);
    Offset? lastDrawn;
    int stepIndex = 0;

    for (final p in stroke.points) {
      double angle = 0.0;
      if (lastDrawn != null) {
        final delta = p.offset - lastDrawn;
        if (delta.distance < minSpacing) continue;
        // Yöne doğru nazik yatış
        angle = (math.atan2(delta.dy, delta.dx) + math.pi / 2) * 0.25 +
            (stepIndex.isEven ? 0.08 : -0.08);
      }
      lastDrawn = p.offset;
      stepIndex++;

      final s = stroke.strokeWidth * (stepIndex.isEven ? 1.42 : 1.26);
      canvas.save();
      canvas.translate(p.x, p.y);
      canvas.rotate(angle);

      final path = Path()
        ..moveTo(0, s * 0.6)
        ..cubicTo(-s * 1.0, -s * 0.2, -s * 0.6, -s * 0.9, 0, -s * 0.4)
        ..cubicTo(s * 0.6, -s * 0.9, s * 1.0, -s * 0.2, 0, s * 0.6)
        ..close();
      canvas.drawPath(path, paint);

      canvas.restore();
    }
  }

  void _drawPartnerCursor(Canvas canvas, PartnerCursor cursor) {
    final p = cursor.position;

    canvas.drawCircle(
      p,
      11.0,
      Paint()
        ..color = cursor.color.withValues(alpha: 0.25)
        ..style = PaintingStyle.fill,
    );

    canvas.drawCircle(
      p,
      4.5,
      Paint()
        ..color = cursor.color
        ..style = PaintingStyle.fill,
    );

    final label = '🐾 ${cursor.nickname}';
    final textPainter = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    final pillWidth = textPainter.width + 16;
    final pillHeight = textPainter.height + 8;
    final pillRect = Rect.fromLTWH(p.dx + 12, p.dy - pillHeight - 4, pillWidth, pillHeight);
    final pillRRect = RRect.fromRectAndRadius(pillRect, const Radius.circular(12));

    canvas.drawRRect(
      pillRRect,
      Paint()..color = cursor.color.withValues(alpha: 0.92),
    );

    textPainter.paint(canvas, Offset(p.dx + 20, p.dy - pillHeight));
  }

  @override
  bool shouldRepaint(covariant PokiCanvasPainter oldDelegate) {
    return oldDelegate.controller != controller ||
        oldDelegate.cache != cache ||
        oldDelegate.paperWidth != paperWidth ||
        oldDelegate.paperHeight != paperHeight ||
        oldDelegate.smoothedCursorPos != smoothedCursorPos ||
        oldDelegate.hoverWorldPos != hoverWorldPos;
  }
}
