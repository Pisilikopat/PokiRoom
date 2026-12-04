// lib/features/workshop/sticker_exporter.dart
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'doodle_controller.dart';

typedef ExportedSticker = ({Uint8List bytes, int width, int height});

/// RepaintBoundary'yi şeffaf arka planlı PNG baytlarına çevirir ve çizime göre kırpar.
/// dart:io kullanmaz; web + mobil uyumludur.
class StickerExporter {
  StickerExporter._();

  static const double _pixelRatio = 3;
  static const int _maxPngBytes = 950 * 1024;

  static Future<ExportedSticker?> capture(
    GlobalKey boundaryKey,
    DoodleController controller,
  ) async {
    final bounds = controller.contentBounds;
    if (bounds == null) return null;

    final boundary =
        boundaryKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;

    if (kDebugMode && boundary.debugNeedsPaint) {
      await WidgetsBinding.instance.endOfFrame;
    }

    final ui.Image full = await boundary.toImage(pixelRatio: _pixelRatio);
    try {
      final src = ui.Rect.fromLTRB(
        bounds.left * full.width,
        bounds.top * full.height,
        bounds.right * full.width,
        bounds.bottom * full.height,
      );
      var w = src.width.round().clamp(1, full.width).toInt();
      var h = src.height.round().clamp(1, full.height).toInt();

      for (final scale in const [1.0, 0.7, 0.45]) {
        final targetW = (w * scale).round().clamp(1, full.width).toInt();
        final targetH = (h * scale).round().clamp(1, full.height).toInt();
        final png = await _cropToPng(full, src, targetW, targetH);
        if (png == null) return null;
        if (png.lengthInBytes <= _maxPngBytes || scale == 0.45) {
          return (bytes: png, width: targetW, height: targetH);
        }
      }
      return null;
    } finally {
      full.dispose();
    }
  }

  static Future<Uint8List?> _cropToPng(
    ui.Image full,
    ui.Rect src,
    int targetW,
    int targetH,
  ) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(
      full,
      src,
      ui.Rect.fromLTWH(0, 0, targetW.toDouble(), targetH.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );
    final picture = recorder.endRecording();
    ui.Image? cropped;
    try {
      cropped = await picture.toImage(targetW, targetH);
      final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      cropped?.dispose();
      picture.dispose();
    }
  }
}
