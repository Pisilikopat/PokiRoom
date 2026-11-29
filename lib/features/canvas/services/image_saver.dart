// lib/features/canvas/services/image_saver.dart
import 'dart:typed_data';

import 'image_saver_stub.dart'
    if (dart.library.io) 'image_saver_io.dart'
    if (dart.library.js_interop) 'image_saver_web.dart' as saver;

class CanvasImageSaver {
  CanvasImageSaver._();

  /// Resmi cihaza kaydeder ve okunabilir kayıt yerini döner.
  static Future<String> save(Uint8List bytes, String fileName) async {
    return saver.saveImage(bytes, fileName);
  }
}
