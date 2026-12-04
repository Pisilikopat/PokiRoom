// lib/features/room/services/voice_recorder_service.dart
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:record/record.dart';

import 'voice_temp.dart';

class VoiceRecordResult {
  const VoiceRecordResult({
    required this.bytes,
    required this.durationMs,
    required this.waveform,
  });

  final Uint8List bytes;
  final int durationMs;
  final List<int> waveform;
}

enum RecorderStatus { idle, recording, locked, stopped }

class VoiceRecorderState {
  const VoiceRecorderState({
    required this.status,
    required this.durationMs,
    required this.amplitude,
  });

  final RecorderStatus status;
  final int durationMs;
  final double amplitude;

  bool get isRecording =>
      status == RecorderStatus.recording || status == RecorderStatus.locked;
  bool get isLocked => status == RecorderStatus.locked;

  String get formattedDuration {
    final s = durationMs ~/ 1000;
    final m = s ~/ 60;
    final sec = s % 60;
    return '$m:${sec.toString().padLeft(2, '0')}';
  }

  static const VoiceRecorderState idle = VoiceRecorderState(
    status: RecorderStatus.idle,
    durationMs: 0,
    amplitude: 0.0,
  );
}

class VoiceRecorderService {
  VoiceRecorderService({AudioRecorder? recorder})
      : _recorder = recorder ?? AudioRecorder();

  final AudioRecorder _recorder;
  final ValueNotifier<VoiceRecorderState> state =
      ValueNotifier<VoiceRecorderState>(VoiceRecorderState.idle);

  Timer? _timer;
  final BytesBuilder _bytesBuilder = BytesBuilder(copy: false);
  StreamSubscription<Uint8List>? _streamSub;
  final List<double> _rawAmplitudes = [];
  DateTime? _startTime;
  String? _tempNativePath;
  bool _disposed = false;
  bool _starting = false;
  bool _cancelPendingStart = false;
  static void Function()? _onBeforeRecordStart;

  /// Sesli mesaj kaydı veya arama başlarken aktif oynatıcıyı durdurmak için kanca.
  static void setPlaybackPauseHook(void Function()? hook) {
    _onBeforeRecordStart = hook;
  }

  static void pauseAnyPlayback() {
    _onBeforeRecordStart?.call();
  }

  Future<bool> hasPermission() async {
    try {
      return await _recorder.hasPermission();
    } catch (e) {
      debugPrint('[VoiceRecorder] hasPermission error: $e');
      return false;
    }
  }

  Future<bool> startRecording() async {
    if (_disposed || _starting) return false;
    _starting = true;
    _cancelPendingStart = false;
    _onBeforeRecordStart?.call();
    await _cleanup();
    if (_disposed || _cancelPendingStart) {
      _starting = false;
      return false;
    }

    _bytesBuilder.clear();
    _rawAmplitudes.clear();
    _startTime = DateTime.now();

    final config = RecordConfig(
      encoder: kIsWeb ? AudioEncoder.opus : AudioEncoder.aacLc,
      sampleRate: 44100,
      bitRate: 64000,
    );

    try {
      final permitted = await hasPermission();
      if (!permitted || _disposed || _cancelPendingStart) {
        _starting = false;
        return false;
      }

      if (kIsWeb) {
        await _recorder.start(config, path: '');
      } else {
        // Gerçek MP4/M4A kapsayıcı (MuxerContainer) üretmek için dosya yolunu kullan
        _tempNativePath = await createTempVoiceFilePath();
        if (_tempNativePath != null) {
          await _recorder.start(config, path: _tempNativePath!);
        } else {
          final stream = await _recorder.startStream(config);
          _streamSub = stream.listen((chunk) {
            _bytesBuilder.add(chunk);
          });
        }
      }

      if (_disposed || _cancelPendingStart) {
        try {
          await _recorder.stop();
        } catch (_) {}
        await _cleanup();
        _starting = false;
        return false;
      }

      state.value = const VoiceRecorderState(
        status: RecorderStatus.recording,
        durationMs: 0,
        amplitude: 0.1,
      );

      _timer = Timer.periodic(const Duration(milliseconds: 100), (_) async {
        if (_disposed || !state.value.isRecording) return;

        final elapsed = DateTime.now().difference(_startTime!).inMilliseconds;
        var ampNormalized = 0.15;

        try {
          final amp = await _recorder.getAmplitude();
          if (_disposed || !state.value.isRecording) return;
          final currentDb = amp.current;
          if (currentDb > -60) {
            ampNormalized = ((currentDb + 60) / 60).clamp(0.05, 1.0);
          }
        } catch (_) {}

        if (_disposed || !state.value.isRecording) return;
        _rawAmplitudes.add(ampNormalized);

        state.value = VoiceRecorderState(
          status: state.value.status,
          durationMs: elapsed,
          amplitude: ampNormalized,
        );
      });

      _starting = false;
      return true;
    } catch (e) {
      debugPrint('[VoiceRecorder] start error: $e');
      await _cleanup();
      if (!_disposed) state.value = VoiceRecorderState.idle;
      _starting = false;
      return false;
    }
  }

  void lockRecording() {
    if (_disposed) return;
    if (state.value.status == RecorderStatus.recording) {
      state.value = VoiceRecorderState(
        status: RecorderStatus.locked,
        durationMs: state.value.durationMs,
        amplitude: state.value.amplitude,
      );
    }
  }

  Future<VoiceRecordResult?> stopRecording() async {
    if (_starting) {
      _cancelPendingStart = true;
    }
    if (_disposed || !state.value.isRecording) return null;

    final duration =
        DateTime.now().difference(_startTime ?? DateTime.now()).inMilliseconds;
    final amplitudesCopy = List<double>.from(_rawAmplitudes);
    final savedTempPath = _tempNativePath;
    _tempNativePath = null;

    _timer?.cancel();
    _timer = null;

    String? recordPath;
    try {
      recordPath = await _recorder.stop();
    } catch (e) {
      debugPrint('[VoiceRecorder] stop error: $e');
    }

    await _streamSub?.cancel();
    _streamSub = null;

    if (!_disposed) {
      state.value = VoiceRecorderState.idle;
    }

    if (duration < 600) {
      await deleteTempVoiceFile(savedTempPath ?? recordPath);
      _bytesBuilder.clear();
      _rawAmplitudes.clear();
      return null;
    }

    Uint8List? bytes;
    if (kIsWeb) {
      if (recordPath != null && recordPath.isNotEmpty) {
        try {
          final res = await http.get(Uri.parse(recordPath));
          bytes = res.bodyBytes;
        } catch (e) {
          debugPrint('[VoiceRecorder] web fetch blob error: $e');
        }
      }
    } else if (savedTempPath != null || (recordPath != null && recordPath.isNotEmpty)) {
      bytes = await readAndDeleteTempVoiceFile(savedTempPath ?? recordPath);
    } else {
      bytes = _bytesBuilder.toBytes();
    }

    _bytesBuilder.clear();
    _rawAmplitudes.clear();

    if (bytes == null || bytes.isEmpty) {
      return null;
    }

    final waveform = _generateWaveform(amplitudesCopy, targetBars: 24);

    return VoiceRecordResult(
      bytes: bytes,
      durationMs: duration,
      waveform: waveform,
    );
  }

  Future<void> cancelRecording() async {
    if (_starting) {
      _cancelPendingStart = true;
    }
    try {
      await _recorder.stop();
    } catch (_) {}
    await _cleanup();
    if (!_disposed) {
      state.value = VoiceRecorderState.idle;
    }
  }

  Future<void> _cleanup() async {
    _timer?.cancel();
    _timer = null;
    await _streamSub?.cancel();
    _streamSub = null;
    await deleteTempVoiceFile(_tempNativePath);
    _tempNativePath = null;
    _bytesBuilder.clear();
    _rawAmplitudes.clear();
  }

  List<int> _generateWaveform(List<double> samples, {int targetBars = 24}) {
    if (samples.isEmpty) {
      return List<int>.filled(targetBars, 12);
    }

    if (samples.length <= targetBars) {
      return samples
          .map((v) => (v * 100).round().clamp(6, 100))
          .toList()
        ..addAll(List<int>.filled(
            targetBars - samples.length,
            (samples.last * 100).round().clamp(6, 100)));
    }

    final result = <int>[];
    final chunkSize = samples.length / targetBars;

    for (var i = 0; i < targetBars; i++) {
      final start = (i * chunkSize).floor();
      final end = math.min(((i + 1) * chunkSize).ceil(), samples.length);
      if (start >= end) {
        result.add(12);
        continue;
      }

      var maxAmp = 0.0;
      for (var j = start; j < end; j++) {
        if (samples[j] > maxAmp) maxAmp = samples[j];
      }

      final scaled = (maxAmp * 100).round().clamp(6, 100);
      result.add(scaled);
    }

    return result;
  }

  void dispose() {
    _disposed = true;
    _cancelPendingStart = true;
    if (state.value.isRecording) {
      _recorder.stop().catchError((_) => null);
    }
    _cleanup();
    _recorder.dispose();
    state.dispose();
  }
}
