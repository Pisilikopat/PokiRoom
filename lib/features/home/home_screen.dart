// lib/features/home/home_screen.dart
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../app_gate.dart';
import '../../core/services/notification_service.dart';
import '../../core/theme/poki_theme.dart';
import '../../data/models/poki_user.dart';
import '../../data/repositories/notification_repository.dart';
import '../../data/repositories/room_repository.dart';
import '../../data/repositories/sticker_repository.dart';
import '../../data/repositories/user_repository.dart';
import '../../data/services/game_lobby_service.dart';
import '../../data/services/notification_center.dart';
import '../../data/services/room_presence.dart';
import '../../main.dart';
import '../../shared/widgets/poki_card.dart';
import '../../shared/widgets/poki_notification_overlay.dart';
import '../arcade/games_hub_screen.dart';
import '../memories/memories_screen.dart';
import '../notifications/widgets/activity_bell_button.dart';
import '../workshop/doodle_studio_screen.dart';
import 'widgets/avatar_picker.dart';

/// Ana ekran: Profil başlığı + özellik kartları.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _users = UserRepository();
  final _rooms = RoomRepository();
  PokiUser? _me;
  String? _avatarUrl;
  StreamSubscription<PokiUser>? _meSub;
  String? _boundRoomId;
  bool _tokenSynced = false;
  bool _signingOut = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _meSub?.cancel();
    RoomPresence.current?.removeListener(_onPresenceChanged);
    super.dispose();
  }

  void _onPresenceChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    try {
      final me = await _users.fetchMe();
      if (!mounted || _signingOut) return;
      _applyMe(me);
      await _syncRoomState(me);

      _meSub?.cancel();
      _meSub = _users.watchMe().listen(
        (updated) {
          if (!mounted || _signingOut) return;
          _applyMe(updated);
          _syncRoomState(updated);
        },
        onError: (_) {},
      );
    } catch (_) {
      // Profil yüklenemezse sessizce devam et
    }
  }

  void _applyMe(PokiUser me) {
    if (!mounted) return;
    setState(() {
      _me = me;
      _avatarUrl = me.avatarUrl;
    });
  }

  Future<void> _syncRoomState(PokiUser me) async {
    if (_signingOut) return;
    if (!kIsWeb && !_tokenSynced) {
      _tokenSynced = true;
      unawaited(NotificationService.instance.syncTokenWithSupabase());
    }

    if (me.hasRoom && me.currentRoomId != null) {
      final roomId = me.currentRoomId!;
      if (_boundRoomId == roomId) return;
      _boundRoomId = roomId;

      try {
        final room = await _rooms.fetchRoom(roomId);
        if (!mounted || _signingOut) return;
        final partnerId = room.partnerOf(me.id);
        final presence = RoomPresence.ensure(
          roomId: roomId,
          myId: me.id,
          partnerId: partnerId,
        );
        presence.removeListener(_onPresenceChanged);
        presence.addListener(_onPresenceChanged);
        presence.join();
        presence.setActivity(PokiActivity.inApp);

        final partner = await _users.fetchUser(partnerId);
        if (!mounted || _signingOut) return;
        GameLobbyService.instance.init(roomId);
        NotificationCenter.instance.bindRoom(
          roomId,
          partnerNickname: partner.nickname,
        );
      } catch (_) {
        _boundRoomId = null;
      }
    } else if (_boundRoomId != null) {
      _boundRoomId = null;
      NotificationCenter.instance.unbindRoom();
      GameLobbyService.instance.reset();
      RoomPresence.current?.dispose();
      RoomPresence.current = null;
    }
  }

  Future<void> _onAvatarPicked(Uint8List bytes) async {
    final me = _me;
    if (me == null) return;
    try {
      await _users.uploadAvatar(bytes);
      if (mounted) {
        setState(() {
          // Cache-buster ile yeniden yükle
          _avatarUrl = _users.getAvatarUrl(me.id, bust: true);
        });
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Fotoğraf yüklenemedi 🐾')),
        );
      }
    }
  }

  Future<void> _signOut() async {
    if (_signingOut) return;
    _signingOut = true;
    await _meSub?.cancel();
    _meSub = null;
    await NotificationService.instance.clearTokenFromSupabase();
    NotificationCenter.instance.stop();
    NotificationRepository.instance.reset();
    StickerRepository.instance.clearCache();
    GameLobbyService.instance.reset();
    PokiNotificationOverlay.clearPending();
    RoomPresence.current?.dispose();
    RoomPresence.current = null;
    await Supabase.instance.client.auth.signOut();
  }

  void _openChat() {
    RoomPresence.current?.setActivity(PokiActivity.chatting);
    Navigator.of(context)
        .push(
      MaterialPageRoute(builder: (_) => const AppGate()),
    )
        .then((_) {
      RoomPresence.current?.setActivity(PokiActivity.inApp);
    });
  }

  void _openWorkshop() {
    final me = _me;
    if (me == null || !me.hasRoom || me.currentRoomId == null) {
      _showNeedRoomSnackBar();
      return;
    }
    RoomPresence.current?.setActivity(PokiActivity.workshop);
    Navigator.of(context)
        .push(
      MaterialPageRoute(
        builder: (_) => DoodleStudioScreen(
          roomId: me.currentRoomId!,
          onInvitePartner: () async {
            await RoomPresence.current?.sendDoodleInvite(me.nickname);
          },
        ),
      ),
    )
        .then((_) {
      RoomPresence.current?.setActivity(PokiActivity.inApp);
    });
  }

  void _openMemories() {
    final me = _me;
    if (me == null || !me.hasRoom || me.currentRoomId == null) {
      _showNeedRoomSnackBar();
      return;
    }
    RoomPresence.current?.setActivity(PokiActivity.memories);
    Navigator.of(context)
        .push(
      MaterialPageRoute(
        builder: (_) => MemoriesScreen(roomId: me.currentRoomId!),
      ),
    )
        .then((_) {
      RoomPresence.current?.setActivity(PokiActivity.inApp);
    });
  }

  void _openArcade() {
    final me = _me;
    if (me == null || !me.hasRoom || me.currentRoomId == null) {
      _showNeedRoomSnackBar();
      return;
    }
    RoomPresence.current?.setActivity(PokiActivity.gamesHub);
    Navigator.of(context)
        .push(
      MaterialPageRoute(
        builder: (_) => GamesHubScreen(
          roomId: me.currentRoomId!,
          myNickname: me.nickname,
        ),
      ),
    )
        .then((_) {
      RoomPresence.current?.setActivity(PokiActivity.inApp);
    });
  }

  void _showNeedRoomSnackBar() {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content:
              Text('Atölye ve Anılar için önce biriyle odaya bağlanmalısın 🐾'),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final presence = RoomPresence.current;
    final partnerOnline = presence?.partnerOnline ?? false;
    final activity = presence?.partnerActivity;

    String? chatStatus;
    if (partnerOnline && activity != null) {
      chatStatus = activity.text;
    }

    String? arcadeStatus;
    if (partnerOnline &&
        (activity?.type == PokiActivityType.inQuizWaiting ||
            activity?.type == PokiActivityType.inPuzzleWaiting ||
            activity?.type == PokiActivityType.inQuizPlaying ||
            activity?.type == PokiActivityType.inPuzzlePlaying)) {
      arcadeStatus = activity?.text;
    }

    return Scaffold(
      backgroundColor: PokiColors.backgroundOf(context),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // ─── Profil & Ayarlar Üst Barı ───
              Row(
                children: [
                  AvatarPicker(
                    imageUrl: _avatarUrl,
                    onPicked: _onAvatarPicked,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Merhaba,',
                          style: textTheme.bodySmall?.copyWith(
                            color: PokiColors.textOf(context)
                                .withValues(alpha: 0.6),
                          ),
                        ),
                        Text(
                          _me?.nickname ?? 'Poki Dostu',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const ActivityBellButton(),
                  ValueListenableBuilder<PokiThemeMode>(
                    valueListenable: PokiRoomApp.themeMode,
                    builder: (context, mode, _) {
                      final IconData icon;
                      final Color? color;
                      final String tooltip;

                      switch (mode) {
                        case PokiThemeMode.light:
                          icon = Icons.light_mode_rounded;
                          color = const Color(0xFFFFA000);
                          tooltip = 'Gündüz Modu ☀️ (Dokun: Değiştir)';
                        case PokiThemeMode.dark:
                          icon = Icons.dark_mode_rounded;
                          color = PokiColors.lampOn;
                          tooltip = 'Gece Modu 🌙 (Dokun: Değiştir)';
                        case PokiThemeMode.pink:
                          icon = Icons.favorite_rounded;
                          color = const Color(0xFFFF6584);
                          tooltip = 'Pembe Mod 🌸 (Dokun: Değiştir)';
                      }

                      return IconButton(
                        tooltip: tooltip,
                        icon: Icon(icon, color: color),
                        onPressed: PokiRoomApp.cycleTheme,
                      );
                    },
                  ),
                  IconButton(
                    tooltip: 'Çıkış Yap',
                    icon: const Icon(Icons.logout_rounded),
                    onPressed: _signOut,
                  ),
                ],
              ),

              const SizedBox(height: 32),

              // ─── Özellik Kartları ───
              _FeatureCard(
                emoji: '💬',
                title: 'Patile',
                subtitle: 'Birine tıklat veya cebindeki sohbete dön',
                color: PokiColors.primary.withValues(alpha: 0.25),
                liveStatus: chatStatus,
                onTap: _openChat,
              ),

              const SizedBox(height: 16),

              _FeatureCard(
                emoji: '🎨',
                title: 'Atölye',
                subtitle: 'Doodle çiz, çıkartma yap veya canlı çiz',
                color: PokiColors.incomingBubbleOf(context)
                    .withValues(alpha: 0.5),
                onTap: _openWorkshop,
              ),

              const SizedBox(height: 16),

              _FeatureCard(
                emoji: '📸',
                title: 'Anılar',
                subtitle: 'Ortak mantar pano ve hatıralar',
                color: PokiColors.lampOn.withValues(alpha: 0.35),
                onTap: _openMemories,
              ),

              const SizedBox(height: 16),

              _FeatureCard(
                emoji: '🎮',
                title: 'Oyun Odası',
                subtitle: 'Birlikte mini oyunlar oyna, lobi kur veya katıl',
                color: PokiColors.primaryButton.withValues(alpha: 0.3),
                liveStatus: arcadeStatus,
                onTap: _openArcade,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FeatureCard extends StatelessWidget {
  const _FeatureCard({
    required this.emoji,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.onTap,
    this.liveStatus,
  });

  final String emoji;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;
  final String? liveStatus;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return GestureDetector(
      onTap: onTap,
      child: PokiCard(
        color: color,
        child: Row(
          children: [
            Text(emoji, style: const TextStyle(fontSize: 36)),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: textTheme.bodySmall?.copyWith(
                      color: PokiColors.textOf(context).withValues(alpha: 0.68),
                    ),
                  ),
                  if (liveStatus != null) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                            color: Color(0xFF81C784),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            liveStatus!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: isDark
                                  ? const Color(0xFFA5D6A7)
                                  : const Color(0xFF2E7D32),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const Icon(Icons.arrow_forward_ios_rounded, size: 18),
          ],
        ),
      ),
    );
  }
}
