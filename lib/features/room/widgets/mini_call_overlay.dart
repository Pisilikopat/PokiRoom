// lib/features/room/widgets/mini_call_overlay.dart
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/poki_theme.dart';
import '../../../data/models/poki_user.dart';
import '../screens/voice_call_screen.dart';
import '../services/call_signaling_service.dart';

/// Chat ekranında aktif veya bağlanan arama varken görünen küçük çubuk.
class MiniCallOverlay extends StatelessWidget {
  const MiniCallOverlay({
    super.key,
    required this.partner,
    required this.signaling,
    this.onOpenCallScreen,
  });

  final PokiUser partner;
  final CallSignalingService signaling;
  final VoidCallback? onOpenCallScreen;

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = PokiColors.isDark(context);
    return ListenableBuilder(
      listenable: signaling,
      builder: (context, _) {
        final visible = signaling.state == CallState.active ||
            signaling.state == CallState.connecting ||
            signaling.state == CallState.calling;
        if (!visible) return const SizedBox.shrink();

        final statusLabel = switch (signaling.state) {
          CallState.calling => '📞 Aranıyor...',
          CallState.connecting => '✨ Bağlanıyor...',
          CallState.active => '🐾 Aramada: ${_fmt(signaling.callDuration)}',
          _ => '',
        };

        return GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            if (onOpenCallScreen != null) {
              onOpenCallScreen!();
            } else {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => VoiceCallScreen(
                    partner: partner,
                    signaling: signaling,
                    isCaller: signaling.isCaller,
                  ),
                ),
              );
            }
          },
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: isDark ? PokiColors.darkSurface : PokiColors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: const Color(0xFF6BCF7F).withValues(alpha: 0.5),
                width: 1.5,
              ),
              boxShadow: PokiShadows.softOf(context),
            ),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: signaling.state == CallState.active
                        ? const Color(0xFF6BCF7F)
                        : const Color(0xFFF5B041),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    statusLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: PokiColors.textOf(context),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: () {
                    HapticFeedback.heavyImpact();
                    signaling.endCall();
                  },
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF5F5F),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      '⬛ Bitir',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
