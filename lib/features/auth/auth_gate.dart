// lib/features/auth/auth_gate.dart
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/navigation/app_navigator.dart';
import '../../core/services/notification_service.dart';
import '../../core/theme/poki_theme.dart';
import '../../data/repositories/notification_repository.dart';
import '../../data/repositories/sticker_repository.dart';
import '../../data/services/game_lobby_service.dart';
import '../../data/services/notification_center.dart';
import '../../data/services/room_presence.dart';
import '../../shared/widgets/poki_notification_overlay.dart';
import '../home/home_screen.dart';
import 'login_screen.dart';

/// Oturum durumuna göre LoginScreen veya HomeScreen gösterir.
/// Giriş/çıkışta tüm tekil servisleri, önbellekleri ve rota yığınını temizler.
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  late final StreamSubscription<AuthState> _authSub;
  bool _ready = false;
  bool _loggedIn = false;

  @override
  void initState() {
    super.initState();
    final session = Supabase.instance.client.auth.currentSession;
    _loggedIn = session != null;
    _ready = true;

    if (_loggedIn) {
      NotificationCenter.instance.start();
      if (!kIsWeb) {
        NotificationService.instance.syncTokenWithSupabase();
      }
    }

    _authSub = Supabase.instance.client.auth.onAuthStateChange.listen((data) {
      if (data.event == AuthChangeEvent.passwordRecovery) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showPasswordRecoveryDialog();
        });
      }

      final hasSession = data.session != null;
      if (hasSession && !_loggedIn) {
        NotificationCenter.instance.start();
        if (!kIsWeb) {
          NotificationService.instance.syncTokenWithSupabase();
        }
      } else if (!hasSession && _loggedIn) {
        _cleanupSessionState();
      }
      if (mounted && hasSession != _loggedIn) {
        setState(() => _loggedIn = hasSession);
      }
    });
  }

  void _cleanupSessionState() {
    NotificationCenter.instance.stop();
    NotificationRepository.instance.reset();
    StickerRepository.instance.clearCache();
    GameLobbyService.instance.reset();
    RoomPresence.current?.dispose();
    RoomPresence.current = null;
    PokiNotificationOverlay.clearPending();
    appNavigatorKey.currentState?.popUntil((route) => route.isFirst);
  }

  Future<void> _showPasswordRecoveryDialog() async {
    final pwCtrl = TextEditingController();
    var saving = false;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: PokiColors.surfaceOf(ctx),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          title: const Text('Yeni Şifre Belirle 🔑'),
          content: TextField(
            controller: pwCtrl,
            obscureText: true,
            decoration: const InputDecoration(hintText: 'En az 6 karakter'),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(ctx).pop(),
              child: const Text('Kapat'),
            ),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      final pw = pwCtrl.text.trim();
                      if (pw.length < 6) return;
                      setDialogState(() => saving = true);
                      try {
                        await Supabase.instance.client.auth
                            .updateUser(UserAttributes(password: pw));
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Şifren güncellendi! 🐾')),
                          );
                        }
                      } catch (_) {
                        if (ctx.mounted) {
                          setDialogState(() => saving = false);
                        }
                      }
                    },
              child: saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Kaydet'),
            ),
          ],
        ),
      ),
    ).whenComplete(() {
      WidgetsBinding.instance.addPostFrameCallback((_) => pwCtrl.dispose());
    });
  }

  @override
  void dispose() {
    _authSub.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(color: PokiColors.primary),
        ),
      );
    }

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 400),
      child: _loggedIn
          ? const HomeScreen(key: ValueKey('home'))
          : const LoginScreen(key: ValueKey('login')),
    );
  }
}
