// lib/features/canvas/widgets/collapsible_toolbar.dart
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/poki_theme.dart';
import '../../../shared/widgets/poki_color_picker.dart';
import '../models/drawing_stroke.dart';

class CollapsibleToolbar extends StatefulWidget {
  const CollapsibleToolbar({
    super.key,
    required this.isExpanded,
    required this.selectedTool,
    required this.selectedColor,
    required this.strokeWidth,
    required this.opacity,
    required this.paperStyle,
    this.paperPreset = CanvasPaperPreset.portrait,
    required this.onToggleExpanded,
    required this.onToolSelected,
    required this.onColorSelected,
    required this.onWidthChanged,
    required this.onOpacityChanged,
    required this.onPaperStyleChanged,
    this.onPaperPresetChanged,
  });

  final bool isExpanded;
  final DrawingTool selectedTool;
  final Color selectedColor;
  final double strokeWidth;
  final double opacity;
  final CanvasPaperStyle paperStyle;
  final CanvasPaperPreset paperPreset;
  final ValueChanged<bool> onToggleExpanded;
  final ValueChanged<DrawingTool> onToolSelected;
  final ValueChanged<Color> onColorSelected;
  final ValueChanged<double> onWidthChanged;
  final ValueChanged<double> onOpacityChanged;
  final ValueChanged<CanvasPaperStyle> onPaperStyleChanged;
  final ValueChanged<CanvasPaperPreset>? onPaperPresetChanged;

  static const List<Color> palette = [
    Color(0xFF2D2725), // Kömür Kakao
    Color(0xFF8B5E3C), // Sütlü Kakao
    Color(0xFFFFFDF9), // Krem Beyaz
    Color(0xFFE88A9A), // Poki Pembesi
    Color(0xFFFF4D8D), // Şeker Pembe
    Color(0xFFE05263), // Kiraz Kırmızısı
    Color(0xFFF8A978), // Sıcak Şeftali
    Color(0xFFF6D186), // Krem Limon
    Color(0xFFFFD166), // Altın Sarı
    Color(0xFFA8D5BA), // Nane Yeşili
    Color(0xFF56B881), // Orman Nanesi
    Color(0xFF5CE1E6), // Neon Turkuaz
    Color(0xFF95B8D1), // Bebek Mavisi
    Color(0xFF5B8DEF), // Gökyüzü Mavisi
    Color(0xFFB8A9C9), // Pastel Lavanta
    Color(0xFF8E6C88), // Erik Moru
  ];

  @override
  State<CollapsibleToolbar> createState() => _CollapsibleToolbarState();
}

class _CollapsibleToolbarState extends State<CollapsibleToolbar> {
  DrawingTool _lastDrawTool = DrawingTool.pen;
  DrawingTool _lastEraserTool = DrawingTool.eraser;

  @override
  void initState() {
    super.initState();
    _syncRememberedTools(widget.selectedTool);
  }

  @override
  void didUpdateWidget(covariant CollapsibleToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedTool != widget.selectedTool) {
      _syncRememberedTools(widget.selectedTool);
    }
  }

  void _syncRememberedTools(DrawingTool tool) {
    if (tool.isAnyEraser) {
      _lastEraserTool = tool;
    } else if (!tool.isHand) {
      _lastDrawTool = tool;
    }
  }

  String _shortLabel(DrawingTool tool) {
    switch (tool) {
      case DrawingTool.pen:
        return 'Kalem';
      case DrawingTool.brush:
        return 'Fırça';
      case DrawingTool.highlighter:
        return 'Fosforlu';
      case DrawingTool.bucket:
        return 'Kova';
      case DrawingTool.pawStamp:
        return 'Pati';
      case DrawingTool.heartStamp:
        return 'Kalp';
      case DrawingTool.eraser:
        return 'Alan Sil';
      case DrawingTool.strokeEraser:
        return 'Çizgi Sil';
      case DrawingTool.hand:
        return 'Kaydır';
    }
  }

  String _paperEmoji(CanvasPaperStyle style) {
    switch (style) {
      case CanvasPaperStyle.dots:
        return '⠁';
      case CanvasPaperStyle.grid:
        return '▦';
      case CanvasPaperStyle.plain:
        return '▭';
      case CanvasPaperStyle.night:
        return '🌙';
    }
  }

  Future<void> _openColorPicker() async {
    HapticFeedback.selectionClick();
    final picked = await showPokiColorPicker(
      context,
      initialColor: widget.selectedColor,
      presetColors: CollapsibleToolbar.palette,
    );
    if (!mounted || picked == null) return;
    HapticFeedback.selectionClick();
    widget.onColorSelected(picked);
  }

  List<Color> _paletteColors() => PokiColorPickerHistory.mergedPalette(
        presets: CollapsibleToolbar.palette,
        activeColor: widget.selectedColor,
      );

  Widget _buildColorSwatch(Color color, Color text) {
    final isSelected = widget.selectedColor.toARGB32() == color.toARGB32();
    final isVeryLight = color.computeLuminance() > 0.8;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onColorSelected(color);
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(
              color: isSelected
                  ? (isVeryLight ? text : Colors.white)
                  : text.withValues(alpha: 0.16),
              width: isSelected ? 2.5 : 1,
            ),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color:
                          (isVeryLight ? text : color).withValues(alpha: 0.45),
                      blurRadius: 8,
                      spreadRadius: 1,
                    ),
                  ]
                : null,
          ),
          child: isSelected
              ? Icon(
                  Icons.check_rounded,
                  size: 15,
                  color: isVeryLight ? text : Colors.white,
                )
              : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 460),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              child: widget.isExpanded
                  ? Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _buildExpandedDrawer(context),
                    )
                  : const SizedBox.shrink(),
            ),
            _buildQuickDock(context),
          ],
        ),
      ),
    );
  }

  /// Altta her zaman tek dokunuşla erişilebilen hafif ve zarif hızlı dock.
  Widget _buildQuickDock(BuildContext context) {
    final surface = PokiColors.surfaceOf(context);
    final text = PokiColors.textOf(context);
    final accent = PokiColors.primaryButtonOf(context);

    final isDrawingActive =
        !widget.selectedTool.isAnyEraser && !widget.selectedTool.isHand;
    final isEraserActive = widget.selectedTool.isAnyEraser;
    final isHandActive = widget.selectedTool.isHand;

    return Container(
      height: 54,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: surface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(
          color: text.withValues(alpha: 0.12),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 1. Çizim Aracı Hızlı Geçişi
          _QuickDockButton(
            tooltip: _shortLabel(_lastDrawTool),
            active: isDrawingActive,
            accentColor: isDrawingActive ? widget.selectedColor : accent,
            onTap: () {
              HapticFeedback.selectionClick();
              if (!isDrawingActive) {
                widget.onToolSelected(_lastDrawTool);
              } else {
                widget.onToggleExpanded(!widget.isExpanded);
              }
            },
            child: Icon(
              _lastDrawTool.icon,
              size: 20,
              color: isDrawingActive
                  ? widget.selectedColor
                  : text.withValues(alpha: 0.72),
            ),
          ),
          const SizedBox(width: 4),

          // 2. Silgi Hızlı Geçişi
          _QuickDockButton(
            tooltip: _shortLabel(_lastEraserTool),
            active: isEraserActive,
            accentColor: accent,
            onTap: () {
              HapticFeedback.selectionClick();
              if (!isEraserActive) {
                widget.onToolSelected(_lastEraserTool);
              } else {
                widget.onToggleExpanded(!widget.isExpanded);
              }
            },
            child: Icon(
              _lastEraserTool.icon,
              size: 20,
              color: isEraserActive ? accent : text.withValues(alpha: 0.72),
            ),
          ),
          const SizedBox(width: 4),

          // 3. El / Kaydır Hızlı Geçişi
          _QuickDockButton(
            tooltip: 'Kaydır (H)',
            active: isHandActive,
            accentColor: accent,
            onTap: () {
              HapticFeedback.selectionClick();
              if (!isHandActive) {
                widget.onToolSelected(DrawingTool.hand);
              } else {
                widget.onToolSelected(_lastDrawTool);
              }
            },
            child: Icon(
              Icons.pan_tool_rounded,
              size: 19,
              color: isHandActive ? accent : text.withValues(alpha: 0.72),
            ),
          ),

          Container(
            width: 1,
            height: 24,
            margin: const EdgeInsets.symmetric(horizontal: 6),
            color: text.withValues(alpha: 0.12),
          ),

          // 4. Renk + Boyut + Opaklık Önizleme Topu (Dokun: Çekmece, Basılı Tut: Renk Seçici)
          InkWell(
            onTap: () {
              HapticFeedback.selectionClick();
              widget.onToggleExpanded(!widget.isExpanded);
            },
            onLongPress: _openColorPicker,
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: text.withValues(alpha: 0.06),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: text.withValues(alpha: 0.14),
                        width: 1,
                      ),
                    ),
                    child: Container(
                      width: (widget.strokeWidth * 0.65).clamp(5.0, 20.0),
                      height: (widget.strokeWidth * 0.65).clamp(5.0, 20.0),
                      decoration: BoxDecoration(
                        color: widget.selectedColor.withValues(alpha: widget.opacity),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.black.withValues(alpha: 0.15),
                          width: 0.8,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '${widget.strokeWidth.round()}px',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: text.withValues(alpha: 0.78),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    widget.isExpanded
                        ? Icons.keyboard_arrow_down_rounded
                        : Icons.keyboard_arrow_up_rounded,
                    size: 20,
                    color: accent,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Tüm fırçalar, 16 renk paleti, kağıt stili, boyut ve saydamlık çekmecesi.
  Widget _buildExpandedDrawer(BuildContext context) {
    final surface = PokiColors.surfaceOf(context);
    final text = PokiColors.textOf(context);
    final subtext = text.withValues(alpha: 0.65);
    final accent = PokiColors.primaryButtonOf(context);

    final showPalette =
        !widget.selectedTool.isAnyEraser && !widget.selectedTool.isHand;
    final showWidthSlider =
        !widget.selectedTool.isHand && !widget.selectedTool.isBucket;
    final showOpacity = showPalette;
    final showSliders = showWidthSlider || showOpacity;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: surface.withValues(alpha: 0.98),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: text.withValues(alpha: 0.12),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 22,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. Satır: Araçlar (Temiz kısa Türkçe etiketler)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: DrawingTool.values.map((tool) {
                final isSelected = widget.selectedTool == tool;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Tooltip(
                    message: tool.label,
                    child: InkWell(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        widget.onToolSelected(tool);
                      },
                      borderRadius: BorderRadius.circular(14),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? accent.withValues(alpha: 0.18)
                              : text.withValues(alpha: 0.04),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isSelected
                                ? accent
                                : Colors.transparent,
                            width: 1.4,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              tool.icon,
                              size: 16,
                              color: isSelected ? accent : subtext,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              _shortLabel(tool),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: isSelected
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                color: isSelected ? accent : subtext,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),

          if (showPalette) ...[
            const SizedBox(height: 10),
            // 2. Satır: Sabit Renk Seçici + Özel Renkler + 16 Cozy Palet
            Row(
              children: [
                PokiColorPickerButton(
                  activeColor: widget.selectedColor,
                  isCustomActive: !PokiColorPickerHistory.isPreset(
                    widget.selectedColor,
                    CollapsibleToolbar.palette,
                  ),
                  onTap: _openColorPicker,
                ),
                Container(
                  width: 1,
                  height: 20,
                  margin: const EdgeInsets.symmetric(horizontal: 6),
                  color: text.withValues(alpha: 0.14),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      children: _paletteColors()
                          .map((c) => _buildColorSwatch(c, text))
                          .toList(),
                    ),
                  ),
                ),
              ],
            ),
          ],

          if (showSliders) ...[
            const SizedBox(height: 8),
            if (showWidthSlider)
              // 3. Satır: Fırça Boyutu Slider
              Row(
              children: [
                SizedBox(
                  width: 28,
                  height: 24,
                  child: Center(
                    child: Container(
                      width: (widget.strokeWidth * 0.72).clamp(4.0, 22.0),
                      height: (widget.strokeWidth * 0.72).clamp(4.0, 22.0),
                      decoration: BoxDecoration(
                        color: showPalette ? widget.selectedColor : subtext,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: text.withValues(alpha: 0.18),
                          width: 0.8,
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape:
                          const RoundSliderThumbShape(enabledThumbRadius: 6.5),
                      overlayShape:
                          const RoundSliderOverlayShape(overlayRadius: 12),
                      activeTrackColor: accent,
                      inactiveTrackColor: text.withValues(alpha: 0.12),
                      thumbColor: accent,
                    ),
                    child: Slider(
                      value: widget.strokeWidth.clamp(1.5, 32.0),
                      min: 1.5,
                      max: 32.0,
                      onChanged: widget.onWidthChanged,
                    ),
                  ),
                ),
                SizedBox(
                  width: 38,
                  child: Text(
                    '${widget.strokeWidth.round()} px',
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: subtext,
                    ),
                  ),
                ),
              ],
            ),

            if (showOpacity)
              // 4. Satır: Gerçek Saydamlık (Opacity) Slider
              Row(
                children: [
                  SizedBox(
                    width: 28,
                    height: 24,
                    child: Icon(
                      Icons.opacity_rounded,
                      size: 16,
                      color: subtext,
                    ),
                  ),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        thumbShape:
                            const RoundSliderThumbShape(enabledThumbRadius: 6.5),
                        overlayShape:
                            const RoundSliderOverlayShape(overlayRadius: 12),
                        activeTrackColor: accent.withValues(alpha: 0.85),
                        inactiveTrackColor: text.withValues(alpha: 0.12),
                        thumbColor: accent,
                      ),
                      child: Slider(
                        value: widget.opacity.clamp(0.15, 1.0),
                        min: 0.15,
                        max: 1.0,
                        onChanged: widget.onOpacityChanged,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 38,
                    child: Text(
                      '%${(widget.opacity * 100).round()}',
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: subtext,
                      ),
                    ),
                  ),
                ],
              ),
          ] else ...[
            const SizedBox(height: 8),
            Text(
              '💡 Tek parmağınla kaydır, iki parmağınla yakınlaş.',
              style: TextStyle(fontSize: 11.5, color: subtext),
              textAlign: TextAlign.center,
            ),
          ],

          const SizedBox(height: 8),
          // 5. Satır: Kağıt Dokusu Seçici
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                'Kağıt:',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: subtext,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: CanvasPaperStyle.values.map((style) {
                    final selected = widget.paperStyle == style;
                    return InkWell(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        widget.onPaperStyleChanged(style);
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: selected
                              ? accent.withValues(alpha: 0.16)
                              : text.withValues(alpha: 0.04),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: selected
                                ? accent
                                : text.withValues(alpha: 0.10),
                            width: 1.2,
                          ),
                        ),
                        child: Text(
                          '${_paperEmoji(style)} ${style.label}',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: selected
                                ? FontWeight.w800
                                : FontWeight.w600,
                            color: selected ? accent : subtext,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),

          if (widget.onPaperPresetChanged != null) ...[
            const SizedBox(height: 6),
            // 6. Satır: Kağıt Boyutu / Yönü Seçici
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(
                  'Boyut:',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: subtext,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: CanvasPaperPreset.values.map((preset) {
                      final selected = widget.paperPreset == preset;
                      return InkWell(
                        onTap: () {
                          HapticFeedback.selectionClick();
                          widget.onPaperPresetChanged!(preset);
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: selected
                                ? accent.withValues(alpha: 0.16)
                                : text.withValues(alpha: 0.04),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: selected
                                  ? accent
                                  : text.withValues(alpha: 0.10),
                              width: 1.2,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _PaperAspectIcon(
                                preset: preset,
                                color: selected ? accent : subtext,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                preset.label,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: selected
                                      ? FontWeight.w800
                                      : FontWeight.w600,
                                  color: selected ? accent : subtext,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _PaperAspectIcon extends StatelessWidget {
  const _PaperAspectIcon({
    required this.preset,
    required this.color,
  });

  final CanvasPaperPreset preset;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final Size size = switch (preset) {
      CanvasPaperPreset.portrait => const Size(9, 13),
      CanvasPaperPreset.landscape => const Size(13, 9),
      CanvasPaperPreset.square => const Size(11, 11),
      CanvasPaperPreset.wide => const Size(15, 8.5),
    };
    return SizedBox(
      width: 15,
      height: 13,
      child: Center(
        child: Container(
          width: size.width,
          height: size.height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(2),
            border: Border.all(color: color, width: 1.4),
          ),
        ),
      ),
    );
  }
}

class _QuickDockButton extends StatelessWidget {
  const _QuickDockButton({
    required this.tooltip,
    required this.active,
    required this.accentColor,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final bool active;
  final Color accentColor;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 38,
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? accentColor.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: active
                  ? accentColor.withValues(alpha: 0.55)
                  : Colors.transparent,
              width: 1.4,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}
