// lib/features/room/widgets/voice_message_bubble.dart
import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/poki_theme.dart';
import '../../../data/models/poki_voice_data.dart';
import '../../../data/repositories/voice_repository.dart';
import '../services/voice_recorder_service.dart';

/// Sohbet ekranında sesli mesajları oynatan, interaktif dalga formu ve hız kontrolü
/// içeren Poki temalı ses baloncuğu bileşeni.
class VoiceMessageBubble extends StatefulWidget {
  const VoiceMessageBubble({
    super.key,
    required this.voice,
    required this.isMine,
    required this.meta,
  });

  final PokiVoiceData voice;
  final bool isMine;
  final Widget meta;

  static Future<void> pauseActivePlayer() async {
    await _VoiceMessageBubbleState.pauseActive();
  }

  @override
  State<VoiceMessageBubble> createState() => _VoiceMessageBubbleState();
}

class _VoiceMessageBubbleState extends State<VoiceMessageBubble> {
  static _VoiceMessageBubbleState? _activeBubble;

  static Future<void> pauseActive() async {
    final active = _activeBubble;
    if (active != null && active.mounted) {
      await active._pauseQuietly();
    }
  }

  AudioPlayer? _player;
  String? _resolvedUrl;

  PlayerState _playerState = PlayerState.stopped;
  Duration _position = Duration.zero;
  double _speed = 1.0;
  bool _isSeeking = false;
  bool _loadingPlay = false;

  StreamSubscription? _posSub;
  StreamSubscription? _stateSub;
  StreamSubscription? _completeSub;

  bool get _isPlaying => _playerState == PlayerState.playing;

  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;

    final player = AudioPlayer();
    _player = player;

    _stateSub = player.onPlayerStateChanged.listen((state) {
      if (mounted) setState(() => _playerState = state);
    });
    _posSub = player.onPositionChanged.listen((pos) {
      if (mounted && !_isSeeking) {
        setState(() => _position = pos);
      }
    });
    _completeSub = player.onPlayerComplete.listen((_) {
      if (_activeBubble == this) {
        _activeBubble = null;
      }
      if (mounted) {
        setState(() {
          _playerState = PlayerState.completed;
          _position = Duration.zero;
        });
      }
    });
    return player;
  }

  Future<void> _pauseQuietly() async {
    try {
      await _player?.pause();
    } catch (_) {}
    if (_activeBubble == this) {
      _activeBubble = null;
    }
  }

  @override
  void dispose() {
    if (_activeBubble == this) {
      _activeBubble = null;
    }
    _posSub?.cancel();
    _stateSub?.cancel();
    _completeSub?.cancel();
    _player?.dispose();
    _player = null;
    super.dispose();
  }

  Future<Source> _buildSource() async {
    // 1. Önce doğrudan gömülü bayt varsa Android'de güvenli BytesSource kullan
    if (!kIsWeb) {
      final rawBytes = widget.voice.bytes;
      if (rawBytes != null && rawBytes.isNotEmpty && widget.voice.url.startsWith('data:')) {
        return BytesSource(rawBytes, mimeType: 'audio/m4a');
      }
    }

    // 2. Özel Supabase bucket için signed URL çöz
    _resolvedUrl ??= await VoiceRepository().resolvePlayableUrl(widget.voice);
    return UrlSource(_resolvedUrl!);
  }

  Future<void> _togglePlay() async {
    if (_loadingPlay) return;
    HapticFeedback.selectionClick();

    if (_isPlaying) {
      await _pauseQuietly();
      return;
    }

    setState(() => _loadingPlay = true);
    try {
      // Diğer tüm çalan sesli mesajları duraklat ve kayıt/arama hook'unu güncelle
      if (_activeBubble != null && _activeBubble != this) {
        await _activeBubble!._pauseQuietly();
      }
      _activeBubble = this;
      VoiceRecorderService.setPlaybackPauseHook(() {
        unawaited(VoiceMessageBubble.pauseActivePlayer());
      });

      final player = _ensurePlayer();

      if (_playerState == PlayerState.paused &&
          _position > Duration.zero &&
          _position < widget.voice.duration) {
        await player.setPlaybackRate(_speed);
        await player.resume();
        return;
      }

      // Completed veya stopped durumda asla seek(0) ile 30sn bekletme; doğrudan yeni play başlat
      final source = await _buildSource();
      if (!mounted) return;
      await player.setPlaybackRate(_speed);
      await player.play(source, position: Duration.zero);
    } catch (e) {
      debugPrint('[VoiceBubble] playback error: $e');
      _resolvedUrl = null;
      if (_activeBubble == this) _activeBubble = null;
      if (mounted) {
        setState(() {
          _playerState = PlayerState.stopped;
          _position = Duration.zero;
        });
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Sesli mesaj oynatılamadı 🐾'),
              duration: Duration(seconds: 2),
            ),
          );
      }
    } finally {
      if (mounted) setState(() => _loadingPlay = false);
    }
  }

  void _cycleSpeed() {
    HapticFeedback.lightImpact();
    setState(() {
      if (_speed == 1.0) {
        _speed = 1.5;
      } else if (_speed == 1.5) {
        _speed = 2.0;
      } else {
        _speed = 1.0;
      }
    });
    if (_isPlaying && _player != null) {
      _player!.setPlaybackRate(_speed).catchError((_) {});
    }
  }

  void _seekToProgress(double progress) {
    final targetMs = (widget.voice.durationMs * progress).round();
    final target = Duration(milliseconds: targetMs);
    setState(() => _position = target);
    if (_player != null &&
        (_playerState == PlayerState.playing || _playerState == PlayerState.paused)) {
      _player!.seek(target).catchError((_) {});
    }
  }

  String _formatTime(Duration d) {
    final s = d.inSeconds;
    final m = s ~/ 60;
    final sec = s % 60;
    return '$m:${sec.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final totalMs = widget.voice.durationMs <= 0 ? 1 : widget.voice.durationMs;
    final currentMs = _position.inMilliseconds.clamp(0, totalMs);
    final progress = currentMs / totalMs;

    final rawBars = widget.voice.waveform.isEmpty
        ? List.generate(24, (i) => 25 + (i % 4) * 18)
        : widget.voice.waveform;
    final bars = rawBars.length > 24 ? rawBars.sublist(0, 24) : rawBars;

    final activeColor = PokiColors.primaryButtonOf(context);
    final textCol = PokiColors.textOf(context);
    final inactiveColor = textCol.withValues(alpha: 0.22);

    return Container(
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 280),
      padding: const EdgeInsets.fromLTRB(10, 8, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              // 1. Oynat / Duraklat Butonu
              Material(
                color: activeColor,
                shape: const CircleBorder(),
                elevation: 1,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: _togglePlay,
                  child: Padding(
                    padding: const EdgeInsets.all(9),
                    child: _loadingPlay
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: Colors.white,
                            ),
                          )
                        : Icon(
                            _isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            size: 24,
                            color: Colors.white,
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 10),

              // 2. İnteraktif Ses Dalgası (Kendi LayoutBuilder genişliği ile hassas sarma)
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final waveWidth =
                        constraints.maxWidth <= 0 ? 1.0 : constraints.maxWidth;
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragStart: (_) => _isSeeking = true,
                      onHorizontalDragUpdate: (details) {
                        final p =
                            (details.localPosition.dx / waveWidth).clamp(0.0, 1.0);
                        _seekToProgress(p);
                      },
                      onHorizontalDragEnd: (_) => _isSeeking = false,
                      onHorizontalDragCancel: () => _isSeeking = false,
                      onTapDown: (details) {
                        final p =
                            (details.localPosition.dx / waveWidth).clamp(0.0, 1.0);
                        _seekToProgress(p);
                      },
                      child: SizedBox(
                        height: 38,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            for (var i = 0; i < bars.length; i++)
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 1.0),
                                  child: _WaveformBar(
                                    heightFraction:
                                        (bars[i] / 100).clamp(0.18, 1.0),
                                    isActive: (i / bars.length) <= progress,
                                    activeColor: activeColor,
                                    inactiveColor: inactiveColor,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),

              const SizedBox(width: 8),

              // 3. Hız Değiştirme Butonu (1x / 1.5x / 2x)
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: _cycleSpeed,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                  decoration: BoxDecoration(
                    color: textCol.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${_speed == 1.0 ? '1' : _speed.toString()}x',
                    style: textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      fontSize: 10,
                      color: textCol.withValues(alpha: 0.8),
                    ),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 4),

          // Alt Çubuk: Süre & Meta
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _isPlaying || _position > Duration.zero
                    ? '${_formatTime(_position)} / ${widget.voice.formattedDuration}'
                    : widget.voice.formattedDuration,
                style: textTheme.labelSmall?.copyWith(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: textCol.withValues(alpha: 0.65),
                ),
              ),
              widget.meta,
            ],
          ),
        ],
      ),
    );
  }
}

class _WaveformBar extends StatelessWidget {
  const _WaveformBar({
    required this.heightFraction,
    required this.isActive,
    required this.activeColor,
    required this.inactiveColor,
  });

  final double heightFraction;
  final bool isActive;
  final Color activeColor;
  final Color inactiveColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 34 * heightFraction,
      decoration: BoxDecoration(
        color: isActive ? activeColor : inactiveColor,
        borderRadius: BorderRadius.circular(3),
      ),
    );
  }
}
