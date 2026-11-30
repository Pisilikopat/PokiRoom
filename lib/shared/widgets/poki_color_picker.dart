// lib/shared/widgets/poki_color_picker.dart
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/poki_theme.dart';

/// Oturum boyunca son seçilen özel renkleri hatırlar (tüm paletlerde paylaşılır).
class PokiColorPickerHistory {
  PokiColorPickerHistory._();

  static const int maxItems = 6;
  static final List<Color> _recent = <Color>[];

  static List<Color> get colors => List.unmodifiable(_recent);

  static bool isPreset(Color color, Iterable<Color> presets) {
    final target = color.toARGB32() | 0xFF000000;
    return presets.any((c) => (c.toARGB32() | 0xFF000000) == target);
  }

  /// Son seçilen özel renkleri (ve varsa aktif özel rengi) hazır paletin başına ekler.
  static List<Color> mergedPalette({
    required List<Color> presets,
    required Color activeColor,
  }) {
    final presetIds = presets.map((c) => c.toARGB32() | 0xFF000000).toSet();
    final custom = <Color>[
      for (final c in _recent)
        if (!presetIds.contains(c.toARGB32() | 0xFF000000)) c,
    ];
    final activeOpaque = Color(activeColor.toARGB32() | 0xFF000000);
    if (!presetIds.contains(activeOpaque.toARGB32()) &&
        !custom.any((c) => c.toARGB32() == activeOpaque.toARGB32())) {
      custom.insert(0, activeOpaque);
    }
    return <Color>[...custom, ...presets];
  }

  static void record(Color color, {Iterable<Color> excludePresets = const []}) {
    final opaque = Color(color.toARGB32() | 0xFF000000);
    final presetSet = excludePresets.map((c) => c.toARGB32() | 0xFF000000).toSet();
    if (presetSet.contains(opaque.toARGB32())) return;

    _recent.removeWhere((c) => c.toARGB32() == opaque.toARGB32());
    _recent.insert(0, opaque);
    if (_recent.length > maxItems) {
      _recent.removeRange(maxItems, _recent.length);
    }
  }

  @visibleForTesting
  static void clear() => _recent.clear();
}

/// Tam spektrumlu (HSV + Hue + Hex) renk seçici penceresini açar.
/// Kullanıcı "Seç" dediğinde seçilen [Color] değerini döndürür, vazgeçerse `null`.
Future<Color?> showPokiColorPicker(
  BuildContext context, {
  required Color initialColor,
  Iterable<Color> presetColors = const [],
}) {
  return showDialog<Color>(
    context: context,
    builder: (ctx) => _PokiColorPickerDialog(
      initialColor: initialColor,
      presetColors: presetColors,
    ),
  );
}

/// Palet çubuğunda her zaman görünen gökkuşağı "Özel Renk Seç" düğmesi.
class PokiColorPickerButton extends StatelessWidget {
  const PokiColorPickerButton({
    super.key,
    required this.activeColor,
    required this.isCustomActive,
    required this.onTap,
    this.size = 28,
    this.tooltip = 'İstediğin Rengi Seç 🎨',
  });

  final Color activeColor;
  final bool isCustomActive;
  final VoidCallback onTap;
  final double size;
  final String tooltip;

  static const List<Color> _spectrum = <Color>[
    Color(0xFFFF4D6D),
    Color(0xFFFFB703),
    Color(0xFF56B881),
    Color(0xFF4CC9F0),
    Color(0xFF5B8DEF),
    Color(0xFFB5179E),
    Color(0xFFFF4D6D),
  ];

  @override
  Widget build(BuildContext context) {
    final text = PokiColors.textOf(context);
    final isVeryLight = activeColor.computeLuminance() > 0.8;

    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: size,
          height: size,
          padding: EdgeInsets.all(isCustomActive ? 2.6 : 2.0),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: const SweepGradient(colors: _spectrum),
            border: Border.all(
              color: isCustomActive
                  ? text.withValues(alpha: 0.72)
                  : text.withValues(alpha: 0.16),
              width: isCustomActive ? 1.8 : 1.0,
            ),
            boxShadow: isCustomActive
                ? [
                    BoxShadow(
                      color: activeColor.withValues(alpha: 0.42),
                      blurRadius: 8,
                      spreadRadius: 1,
                    ),
                  ]
                : null,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isCustomActive
                  ? activeColor
                  : PokiColors.surfaceOf(context).withValues(alpha: 0.92),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.85),
                width: 1.2,
              ),
            ),
            child: Icon(
              Icons.colorize_rounded,
              size: size * 0.50,
              color: isCustomActive
                  ? (isVeryLight ? text : Colors.white)
                  : text.withValues(alpha: 0.85),
            ),
          ),
        ),
      ),
    );
  }
}

class _PokiColorPickerDialog extends StatefulWidget {
  const _PokiColorPickerDialog({
    required this.initialColor,
    required this.presetColors,
  });

  final Color initialColor;
  final Iterable<Color> presetColors;

  @override
  State<_PokiColorPickerDialog> createState() => _PokiColorPickerDialogState();
}

class _PokiColorPickerDialogState extends State<_PokiColorPickerDialog> {
  late final Color _initialOpaque;
  late HSVColor _hsv;
  late final TextEditingController _hexController;
  bool _hexInvalid = false;

  @override
  void initState() {
    super.initState();
    _initialOpaque = Color(widget.initialColor.toARGB32() | 0xFF000000);
    _hsv = HSVColor.fromColor(_initialOpaque);
    _hexController = TextEditingController(text: _formatHex(_initialOpaque));
  }

  @override
  void dispose() {
    _hexController.dispose();
    super.dispose();
  }

  Color get _currentColor => _hsv.toColor();

  String _formatHex(Color c) {
    final rgb = c.toARGB32() & 0x00FFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  void _updateHsv(HSVColor next) {
    setState(() {
      _hsv = next;
      _hexInvalid = false;
      final formatted = _formatHex(next.toColor());
      if (_hexController.text != formatted) {
        _hexController.text = formatted;
      }
    });
  }

  void _applyColorPreset(Color color) {
    final opaque = Color(color.toARGB32() | 0xFF000000);
    _updateHsv(HSVColor.fromColor(opaque));
  }

  void _onHexChanged(String raw) {
    final cleaned = raw.trim().replaceFirst('#', '');
    if (cleaned.length != 6) {
      if (!_hexInvalid) setState(() => _hexInvalid = true);
      return;
    }
    final parsed = int.tryParse(cleaned, radix: 16);
    if (parsed == null) {
      if (!_hexInvalid) setState(() => _hexInvalid = true);
      return;
    }
    setState(() {
      _hsv = HSVColor.fromColor(Color(0xFF000000 | parsed));
      _hexInvalid = false;
    });
  }

  void _confirm() {
    final picked = _currentColor;
    PokiColorPickerHistory.record(
      picked,
      excludePresets: widget.presetColors,
    );
    Navigator.of(context).pop(picked);
  }

  @override
  Widget build(BuildContext context) {
    final surface = PokiColors.surfaceOf(context);
    final text = PokiColors.textOf(context);
    final subtext = text.withValues(alpha: 0.65);
    final accent = PokiColors.primaryButtonOf(context);
    final selected = _currentColor;
    final recent = PokiColorPickerHistory.colors;

    return Dialog(
      backgroundColor: surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Başlık
              Row(
                children: [
                  const Text('🎨', style: TextStyle(fontSize: 18)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Renk Seçici',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: text,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    tooltip: 'Kapat',
                    visualDensity: VisualDensity.compact,
                    color: subtext,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // 1. Doygunluk & Parlaklık 2D Karesi
              _SaturationValueBox(
                hsv: _hsv,
                onChanged: (sat, val) {
                  _updateHsv(_hsv.withSaturation(sat).withValue(val));
                },
              ),
              const SizedBox(height: 12),

              // 2. Gökkuşağı Ton (Hue) Çubuğu
              _HueSliderBar(
                hue: _hsv.hue,
                onChanged: (hue) {
                  _updateHsv(_hsv.withHue(hue));
                },
              ),
              const SizedBox(height: 12),

              // 3. Önizleme (Eski -> Yeni) + HEX Kodu
              Row(
                children: [
                  // Eski ve yeni renk ikiz halkası
                  Container(
                    height: 40,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: text.withValues(alpha: 0.16),
                        width: 1.2,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Tooltip(
                          message: 'Önceki renge dön',
                          child: InkWell(
                            onTap: () => _applyColorPreset(_initialOpaque),
                            child: Container(
                              width: 34,
                              height: 40,
                              color: _initialOpaque,
                            ),
                          ),
                        ),
                        Container(
                          width: 44,
                          height: 40,
                          color: selected,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _hexController,
                      onChanged: _onHexChanged,
                      onSubmitted: (_) {
                        if (!_hexInvalid) _confirm();
                      },
                      maxLength: 7,
                      textCapitalization: TextCapitalization.characters,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[#0-9a-fA-F]')),
                      ],
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: text,
                        letterSpacing: 0.6,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        counterText: '',
                        labelText: 'HEX Kodu',
                        labelStyle: TextStyle(fontSize: 11.5, color: subtext),
                        errorText: _hexInvalid ? '6 hane girin (#RRGGBB)' : null,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        filled: true,
                        fillColor: text.withValues(alpha: 0.05),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                            color: text.withValues(alpha: 0.14),
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                            color: text.withValues(alpha: 0.14),
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: accent, width: 1.5),
                        ),
                      ),
                    ),
                  ),
                ],
              ),

              if (recent.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  'Son Özel Renkler',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: subtext,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: recent.map((c) {
                    final isCurrent = c.toARGB32() == selected.toARGB32();
                    final isVeryLight = c.computeLuminance() > 0.8;
                    return InkWell(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        _applyColorPreset(c);
                      },
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: c,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isCurrent
                                ? (isVeryLight ? text : Colors.white)
                                : text.withValues(alpha: 0.18),
                            width: isCurrent ? 2.2 : 1.0,
                          ),
                          boxShadow: isCurrent
                              ? [
                                  BoxShadow(
                                    color: c.withValues(alpha: 0.45),
                                    blurRadius: 6,
                                  ),
                                ]
                              : null,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],

              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text('Vazgeç', style: TextStyle(color: subtext)),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 10,
                      ),
                    ),
                    onPressed: _hexInvalid ? null : _confirm,
                    child: const Text(
                      'Seç 🎨',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SaturationValueBox extends StatelessWidget {
  const _SaturationValueBox({
    required this.hsv,
    required this.onChanged,
  });

  final HSVColor hsv;
  final void Function(double saturation, double value) onChanged;

  void _handleLocalOffset(Offset local, Size size) {
    final sat = (local.dx / size.width).clamp(0.0, 1.0);
    final val = 1.0 - (local.dy / size.height).clamp(0.0, 1.0);
    onChanged(sat, val);
  }

  @override
  Widget build(BuildContext context) {
    final pureHue = HSVColor.fromAHSV(1.0, hsv.hue, 1.0, 1.0).toColor();
    return SizedBox(
      height: 176,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          final thumbX = (hsv.saturation * size.width).clamp(0.0, size.width);
          final thumbY =
              ((1.0 - hsv.value) * size.height).clamp(0.0, size.height);

          return GestureDetector(
            // Üstteki SingleChildScrollView'in dikey sürüklemeyi çalmasını engelle
            onVerticalDragStart: (_) {},
            onVerticalDragUpdate: (_) {},
            onHorizontalDragStart: (_) {},
            onHorizontalDragUpdate: (_) {},
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) => _handleLocalOffset(e.localPosition, size),
              onPointerMove: (e) => _handleLocalOffset(e.localPosition, size),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.centerLeft,
                                end: Alignment.centerRight,
                                colors: [Colors.white, pureHue],
                              ),
                            ),
                          ),
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [Colors.transparent, Colors.black],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    left: thumbX - 10,
                    top: thumbY - 10,
                    child: IgnorePointer(
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: hsv.toColor(),
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2.5),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.35),
                              blurRadius: 4,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _HueSliderBar extends StatelessWidget {
  const _HueSliderBar({
    required this.hue,
    required this.onChanged,
  });

  final double hue;
  final ValueChanged<double> onChanged;

  static const List<Color> _hueColors = <Color>[
    Color(0xFFFF0000),
    Color(0xFFFFFF00),
    Color(0xFF00FF00),
    Color(0xFF00FFFF),
    Color(0xFF0000FF),
    Color(0xFFFF00FF),
    Color(0xFFFF0000),
  ];

  void _handleLocalOffset(Offset local, double width) {
    final ratio = (local.dx / width).clamp(0.0, 1.0);
    onChanged((ratio * 359.99).clamp(0.0, 359.99));
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 26,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final usable = (width - 20).clamp(1.0, width);
          final thumbLeft = (hue / 360.0).clamp(0.0, 1.0) * usable;
          final thumbColor = HSVColor.fromAHSV(1.0, hue, 1.0, 1.0).toColor();

          return GestureDetector(
            onHorizontalDragStart: (_) {},
            onHorizontalDragUpdate: (_) {},
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) => _handleLocalOffset(e.localPosition, width),
              onPointerMove: (e) => _handleLocalOffset(e.localPosition, width),
              child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                Container(
                  height: 14,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    gradient: const LinearGradient(colors: _hueColors),
                    border: Border.all(
                      color: Colors.black.withValues(alpha: 0.12),
                      width: 0.8,
                    ),
                  ),
                ),
                Positioned(
                  left: thumbLeft,
                  child: IgnorePointer(
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: thumbColor,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2.5),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.28),
                            blurRadius: 4,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          );
        },
      ),
    );
  }
}
