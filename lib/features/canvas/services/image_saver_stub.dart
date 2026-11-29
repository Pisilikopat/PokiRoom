// lib/features/canvas/services/image_saver_stub.dart
import 'dart:typed_data';

Future<String> saveImage(Uint8List bytes, String fileName) async {
  throw UnsupportedError('Bu platformda dosya kaydetme desteklenmiyor.');
}
