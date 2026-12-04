// lib/features/quiz/theme/quiz_palette.dart
import 'package:flutter/material.dart';

import '../../../core/theme/poki_theme.dart';

/// Quiz modülünün Açık / Koyu / Pembe tema uyumlu renkleri.
class QuizPalette {
  QuizPalette._();

  static bool isDark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;

  static Color background(BuildContext c) => PokiColors.backgroundOf(c);

  static Color surface(BuildContext c) => PokiColors.surfaceOf(c);

  static Color text(BuildContext c) => PokiColors.textOf(c);

  static Color mutedText(BuildContext c) => text(c).withValues(alpha: 0.65);

  /// Poki Pink
  static Color primary(BuildContext c) => PokiColors.primary;

  /// Buton vurgusu
  static Color accent(BuildContext c) => PokiColors.primaryButton;

  /// Adaçayı yeşili (gelen balon / doğru)
  static Color sage(BuildContext c) => PokiColors.incomingBubbleOf(c);

  static Color correct(BuildContext c) =>
      isDark(c) ? const Color(0xFF4F7A38) : const Color(0xFFB5E48C);

  static Color wrong(BuildContext c) =>
      isDark(c) ? const Color(0xFF9C5650) : const Color(0xFFF4A6A0);

  static Color lamp(BuildContext c) => PokiColors.lampOn;

  static List<BoxShadow> softShadow(BuildContext c) => PokiShadows.softOf(c);

  // ---- Yazı stilleri (renk temaya göre) ----
  static TextStyle title(BuildContext c) => Theme.of(c)
      .textTheme
      .titleLarge!
      .copyWith(color: text(c), fontWeight: FontWeight.w800);

  static TextStyle subtitle(BuildContext c) => Theme.of(c)
      .textTheme
      .titleSmall!
      .copyWith(color: text(c), fontWeight: FontWeight.w800);

  static TextStyle body(BuildContext c) =>
      Theme.of(c).textTheme.bodyMedium!.copyWith(color: text(c));

  static TextStyle caption(BuildContext c) =>
      Theme.of(c).textTheme.bodySmall!.copyWith(color: mutedText(c));
}
