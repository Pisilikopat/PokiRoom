// lib/features/canvas/services/image_saver_io.dart
import 'dart:io';
import 'dart:typed_data';

Future<String> saveImage(Uint8List bytes, String fileName) async {
  final candidates = <Directory>[];

  if (Platform.isAndroid) {
    candidates.addAll([
      Directory('/storage/emulated/0/Pictures/PokiRoom'),
      Directory('/storage/emulated/0/Download/PokiRoom'),
      Directory('/storage/emulated/0/Download'),
    ]);
  } else {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      candidates.addAll([
        Directory('$home${Platform.pathSeparator}Pictures${Platform.pathSeparator}PokiRoom'),
        Directory('$home${Platform.pathSeparator}Downloads'),
      ]);
    }
  }
  if (!Platform.isAndroid) {
    candidates.add(Directory.systemTemp);
  }

  Object? lastError;
  for (final dir in candidates) {
    try {
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final sep = Platform.pathSeparator;
      final file = File('${dir.path}$sep$fileName');
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    } catch (e) {
      lastError = e;
    }
  }

  if (Platform.isAndroid) {
    throw FileSystemException(
      'Android depolama erişimi kısıtlı olduğu için doğrudan kaydedilemedi; '
      '"Sohbete Gönder" veya "Anılara İğnele" seçeneğini kullanabilirsin 🐾',
      lastError?.toString() ?? '',
    );
  }
  throw FileSystemException('Resim cihaza kaydedilemedi: $lastError');
}
