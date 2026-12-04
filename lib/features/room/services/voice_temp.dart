// lib/features/room/services/voice_temp.dart
import 'dart:typed_data';

import 'voice_temp_stub.dart'
    if (dart.library.io) 'voice_temp_io.dart'
    if (dart.library.js_interop) 'voice_temp_web.dart' as impl;

Future<String?> createTempVoiceFilePath() => impl.createTempVoiceFilePath();
Future<Uint8List?> readAndDeleteTempVoiceFile(String? path) =>
    impl.readAndDeleteTempVoiceFile(path);
Future<void> deleteTempVoiceFile(String? path) => impl.deleteTempVoiceFile(path);
