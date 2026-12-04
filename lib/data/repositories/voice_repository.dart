import 'package:flutter/foundation.dart';
// lib/data/repositories/voice_repository.dart
import 'dart:convert';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/utils/uuid.dart';
import '../models/poki_voice_data.dart';

/// Ses dosyalarını Supabase Storage'a yükler, özel bucket'lar için signed URL üretir
/// veya depolama hatasında base64 fallback hazırlar.
class VoiceRepository {
  VoiceRepository([SupabaseClient? client])
      : _db = client ?? Supabase.instance.client;

  final SupabaseClient _db;
  static const String _bucket = 'voice_messages';

  /// Ses baytlarını yükler; başarılıysa DB'yi şişirmemek için yalnızca path/url saklar,
  /// depolama başarısız olursa inline base64 fallback döndürür.
  Future<PokiVoiceData> prepareVoiceData({
    required String roomId,
    required Uint8List bytes,
    required int durationMs,
    required List<int> waveform,
  }) async {
    final id = generateUuidV4();
    final ext = kIsWeb ? 'webm' : 'm4a';
    final mime = kIsWeb ? 'audio/webm' : 'audio/m4a';
    final path = '$roomId/$id.$ext';

    String? storageUrl;

    try {
      await _db.storage.from(_bucket).uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(
              contentType: mime,
              upsert: true,
            ),
          );
      storageUrl = _db.storage.from(_bucket).getPublicUrl(path);
    } catch (_) {
      storageUrl = null;
    }

    if (storageUrl != null && storageUrl.isNotEmpty) {
      return PokiVoiceData(
        url: storageUrl,
        durationMs: durationMs,
        waveform: waveform,
        storagePath: path,
      );
    }

    final base64Audio = base64Encode(bytes);
    return PokiVoiceData(
      url: 'data:$mime;base64,$base64Audio',
      durationMs: durationMs,
      waveform: waveform,
      bytesBase64: base64Audio,
    );
  }

  /// Özel veya genel `voice_messages` bucket'ından oynatılabilir URL üretir.
  Future<String> resolvePlayableUrl(PokiVoiceData voice) async {
    String? objectPath = voice.storagePath;
    if (objectPath == null || objectPath.isEmpty) {
      const marker = '/voice_messages/';
      final idx = voice.url.indexOf(marker);
      if (idx != -1) {
        final raw = voice.url.substring(idx + marker.length);
        final q = raw.indexOf('?');
        objectPath = Uri.decodeFull(q == -1 ? raw : raw.substring(0, q));
      }
    }
    if (objectPath != null && objectPath.isNotEmpty) {
      try {
        return await _db.storage
            .from(_bucket)
            .createSignedUrl(objectPath, 3600);
      } catch (_) {}
    }
    return voice.url;
  }
}
