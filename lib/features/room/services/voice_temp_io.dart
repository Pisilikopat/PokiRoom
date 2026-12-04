// lib/features/room/services/voice_temp_io.dart
import 'dart:io';
import 'dart:typed_data';

Future<String?> createTempVoiceFilePath() async {
  try {
    final ts = DateTime.now().microsecondsSinceEpoch;
    return '${Directory.systemTemp.path}${Platform.pathSeparator}poki_voice_$ts.m4a';
  } catch (_) {
    return null;
  }
}

Future<Uint8List?> readAndDeleteTempVoiceFile(String? path) async {
  if (path == null || path.isEmpty) return null;
  final file = File(path);
  try {
    if (!await file.exists()) return null;
    final bytes = await file.readAsBytes();
    return bytes;
  } catch (_) {
    return null;
  } finally {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}

Future<void> deleteTempVoiceFile(String? path) async {
  if (path == null || path.isEmpty) return;
  try {
    final file = File(path);
    if (await file.exists()) await file.delete();
  } catch (_) {}
}
