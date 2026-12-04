// lib/features/notifications/notification_router.dart
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../app_gate.dart';
import '../../core/navigation/app_navigator.dart';
import '../../data/models/poki_notification.dart';
import '../memories/memories_screen.dart';
import '../workshop/doodle_studio_screen.dart';

/// Bildirime dokununca mevcut oturum ve aktif ekran yığınına zarar vermeden yönlendirir.
class NotificationRouter {
  NotificationRouter._();

  /// Aktif sohbet ekranının açık olup olmadığını PokiRoomScreen bildirir.
  static bool isChatScreenOpen = false;

  /// Aktif sesli arama veya oyun ekranı açıkken yanlışlıkla üstten çıkılmasını önler.
  static bool isProtectedFullscreenActive = false;

  static void open(PokiNotification n) {
    final nav = appNavigatorKey.currentState;
    if (nav == null) return;
    if (Supabase.instance.client.auth.currentUser == null) return;
    final roomId = n.roomId;

    switch (n.type) {
      case NotificationType.memoryPinned:
        if (roomId != null) {
          nav.push(MaterialPageRoute<void>(
            builder: (_) => MemoriesScreen(roomId: roomId),
          ));
        }
      case NotificationType.stickerCreated:
        if (roomId != null) {
          nav.push(MaterialPageRoute<void>(
            builder: (_) => DoodleStudioScreen(roomId: roomId),
          ));
        }
      case NotificationType.poke:
      case NotificationType.foggyRevealed:
      case NotificationType.knock:
      case NotificationType.message:
        if (isProtectedFullscreenActive) return;
        if (!isChatScreenOpen) {
          nav.push(MaterialPageRoute<void>(
            builder: (_) => const AppGate(),
          ));
        }
    }
  }
}
