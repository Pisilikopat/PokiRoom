// lib/features/room/widgets/foggy_bubble.dart
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/poki_theme.dart';
import '../../../core/utils/time_format.dart';
import '../../../data/models/poki_message.dart';

/// Alıcı tarafında buğulu mesaj: parmakla silince (scratch/wipe) açılır.
/// Silme oranı eşiği geçince [onRevealed] çağrılır (mesaj okundu olur).
class FoggyBubble extends StatefulWidget {
  const FoggyBubble({
    super.key,
    required this.message,
    required this.onRevealed,
  });

  final PokiMessage message;
  final VoidCallback onRevealed;

  @override
  State<FoggyBubble> createState() => _FoggyBubbleState();
}

class _FoggyBubbleState extends State<FoggyBubble> {
  static const double _cell = 14;
  static const double _brush = 22;
  static const double _revealThreshold = 0.55;

  /// Yüzde [0..1] normalize edilmiş koordinatlarla çizimler (ekran dönse de bozulmaz).
  final List<List<Offset>> _relStrokes = [];
  final Set<int> _covered = {};
  Size _size = Size.zero;
  int _version = 0;
  late bool _revealed = widget.message.isRead;

  @override
  void didUpdateWidget(covariant FoggyBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message.id != oldWidget.message.id) {
      _relStrokes.clear();
      _covered.clear();
      _revealed = widget.message.isRead;
      _version++;
    } else if (widget.message.isRead && !_revealed) {
      _revealed = true;
      _version++;
    }
  }

  Offset _toRelative(Offset p) {
    if (_size.isEmpty) return Offset.zero;
    return Offset(
      (p.dx / _size.width).clamp(0.0, 1.0),
      (p.dy / _size.height).clamp(0.0, 1.0),
    );
  }

  void _onDown(Offset p) {
    if (_revealed || _size.isEmpty) return;
    _relStrokes.add([_toRelative(p)]);
    _mark(p);
    setState(() => _version++);
  }

  void _onMove(Offset p) {
    if (_revealed || _relStrokes.isEmpty || _size.isEmpty) return;
    _relStrokes.last.add(_toRelative(p));
    _mark(p);
    _checkReveal();
    setState(() => _version++);
  }

  void _mark(Offset p) {
    if (_size.isEmpty) return;
    final cols = (_size.width / _cell).ceil().clamp(1, 500);
    final rows = (_size.height / _cell).ceil().clamp(1, 500);
    final minC = ((p.dx - _brush) / _cell).floor().clamp(0, cols - 1);
    final maxC = ((p.dx + _brush) / _cell).floor().clamp(0, cols - 1);
    final minR = ((p.dy - _brush) / _cell).floor().clamp(0, rows - 1);
    final maxR = ((p.dy + _brush) / _cell).floor().clamp(0, rows - 1);
    for (var r = minR; r <= maxR; r++) {
      for (var c = minC; c <= maxC; c++) {
        final center = Offset((c + 0.5) * _cell, (r + 0.5) * _cell);
        if ((center - p).distance <= _brush) _covered.add(r * cols + c);
      }
    }
  }

  void _checkReveal() {
    if (_size.isEmpty) return;
    final cols = (_size.width / _cell).ceil().clamp(1, 500);
    final rows = (_size.height / _cell).ceil().clamp(1, 500);
    final total = cols * rows;
    if (_covered.length / total >= _revealThreshold) {
      _revealed = true;
      HapticFeedback.lightImpact();
      widget.onRevealed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final maxWidth = MediaQuery.of(context).size.width * 0.75;
    final surfaceColor = PokiColors.surfaceOf(context);
    final bgColor = PokiColors.backgroundOf(context);
    final textColor = PokiColors.textOf(context);

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(minWidth: 150, maxWidth: maxWidth),
        margin: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: PokiColors.incomingBubbleOf(context),
          borderRadius: PokiRadius.all,
          boxShadow: PokiShadows.softOf(context),
        ),
        child: ClipRRect(
          borderRadius: PokiRadius.all,
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '🌫️ Buğulu mesaj',
                        style: textTheme.labelSmall?.copyWith(
                          color: textColor.withValues(alpha: 0.75),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        widget.message.content,
                        style: textTheme.bodyLarge?.copyWith(color: textColor),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      formatClock(widget.message.createdAt),
                      style: textTheme.labelSmall?.copyWith(
                        color: textColor.withValues(alpha: 0.6),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned.fill(
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 500),
                  opacity: _revealed ? 0 : 1,
                  child: IgnorePointer(
                    ignoring: _revealed,
                    child: LayoutBuilder(
                      builder: (context, box) {
                        _size = Size(box.maxWidth, box.maxHeight);
                        // Eager: liste kaydırmasıyla yarışmadan parmak hareketini al.
                        return RawGestureDetector(
                          gestures: {
                            EagerGestureRecognizer:
                                GestureRecognizerFactoryWithHandlers<
                                    EagerGestureRecognizer>(
                              () => EagerGestureRecognizer(),
                              (_) {},
                            ),
                          },
                          child: Listener(
                            onPointerDown: (e) => _onDown(e.localPosition),
                            onPointerMove: (e) => _onMove(e.localPosition),
                            child: RepaintBoundary(
                              child: CustomPaint(
                                painter: _FogPainter(
                                  _relStrokes,
                                  _version,
                                  _brush,
                                  surfaceColor,
                                  bgColor,
                                ),
                                child: const SizedBox.expand(),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FogPainter extends CustomPainter {
  _FogPainter(
    this.relStrokes,
    this.version,
    this.brush,
    this.surfaceColor,
    this.bgColor,
  );

  final List<List<Offset>> relStrokes;
  final int version;
  final double brush;
  final Color surfaceColor;
  final Color bgColor;

  Offset _scale(Offset rel, Size size) =>
      Offset(rel.dx * size.width, rel.dy * size.height);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    canvas.saveLayer(rect, Paint());

    // Buğu katmanı
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [surfaceColor, bgColor],
        ).createShader(rect),
    );

    // Parmakla silinen yerler
    final eraser = Paint()
      ..blendMode = BlendMode.clear
      ..style = PaintingStyle.stroke
      ..strokeWidth = brush * 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final dot = Paint()..blendMode = BlendMode.clear;

    for (final stroke in relStrokes) {
      if (stroke.isEmpty) continue;
      if (stroke.length == 1) {
        canvas.drawCircle(_scale(stroke.first, size), brush, dot);
      } else {
        final first = _scale(stroke.first, size);
        final path = Path()..moveTo(first.dx, first.dy);
        for (final rel in stroke.skip(1)) {
          final p = _scale(rel, size);
          path.lineTo(p.dx, p.dy);
        }
        canvas.drawPath(path, eraser);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _FogPainter old) =>
      old.version != version ||
      old.surfaceColor != surfaceColor ||
      old.bgColor != bgColor;
}
