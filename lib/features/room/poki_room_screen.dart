// lib/features/room/poki_room_screen.dart
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/errors/poki_exception.dart';
import '../../core/theme/poki_theme.dart';
import '../../data/models/poki_message.dart';
import '../../data/models/poki_notification.dart';
import '../../data/models/poki_room.dart';
import '../../data/models/poki_user.dart';
import '../../data/repositories/memory_repository.dart';
import '../../data/repositories/message_repository.dart';
import '../../data/repositories/notification_repository.dart';
import '../../data/repositories/room_repository.dart';
import '../../data/repositories/user_repository.dart';
import '../../data/repositories/voice_repository.dart';
import '../../data/services/game_lobby_service.dart';
import '../../data/services/notification_center.dart';
import '../../data/services/room_presence.dart';
import '../arcade/games_hub_screen.dart';
import '../canvas/poki_canvas_screen.dart';
import '../memories/memories_screen.dart';
import '../notifications/notification_router.dart';
import '../pet/pet_screen.dart';
import '../puzzle/puzzle_game_screen.dart';
import '../quiz/logic/quiz_deck.dart';
import '../quiz/quiz_game_screen.dart';
import '../quiz/quiz_lobby_screen.dart';
import '../workshop/doodle_studio_screen.dart';
import '../workshop/live_doodle_screen.dart';
import '../workshop/widgets/sticker_picker_sheet.dart';
import 'screens/voice_call_screen.dart';
import 'services/call_signaling_service.dart';
import 'services/voice_recorder_service.dart';
import 'widgets/bite_overlay.dart';
import 'widgets/chat_search_bar.dart';
import 'widgets/foggy_compose_sheet.dart';
import 'widgets/hearts_burst.dart';
import 'widgets/incoming_call_sheet.dart';
import 'widgets/message_bubble.dart';
import 'widgets/message_input.dart';
import 'widgets/mini_call_overlay.dart';
import 'widgets/poke_toast.dart';
import 'widgets/poki_poke_menu.dart';
import 'widgets/room_header.dart';
import 'widgets/typing_paws.dart';

/// 1'e 1 kilitli PokiRoom ana sohbet ekranı.
class PokiRoomScreen extends StatefulWidget {
  const PokiRoomScreen({super.key, required this.roomId});

  final String roomId;

  @override
  State<PokiRoomScreen> createState() => _PokiRoomScreenState();
}

class _PokiRoomScreenState extends State<PokiRoomScreen>
    with WidgetsBindingObserver {
  static const _pokeCooldown = Duration(seconds: 3);
  static const _biteCooldown = Duration(milliseconds: 1200);

  final _users = UserRepository();
  final _rooms = RoomRepository();
  final _messages = MessageRepository();
  final _memories = MemoryRepository();

  String? get _myIdOrNull => Supabase.instance.client.auth.currentUser?.id;
  String get _myId => _myIdOrNull ?? '';

  PokiUser? _me;
  PokiUser? _partner;
  PokiRoom? _room;
  List<PokiMessage> _list = const [];
  RoomPresence? _presence;

  // Sayfalama (Pagination) durumu
  late final ScrollController _scrollController;
  final TextEditingController _searchController = TextEditingController();

  List<PokiMessage> _streamMessages = const [];
  final List<PokiMessage> _olderMessages = [];
  bool _loadingOlder = false;
  bool _hasMoreOlder = true;
  bool _hasMoreOlderInitialized = false;

  // Arama & Filtreleme durumu
  bool _isSearchActive = false;
  bool _isSearchingRunning = false;
  String _selectedSearchFilter = 'all';
  List<PokiMessage>? _searchResults;
  int _searchMatchIndex = -1;
  String? _highlightedMessageId;
  Timer? _highlightTimer;
  Timer? _searchDebounceTimer;
  int _searchSeq = 0;
  int _scrollSeq = 0;
  final Map<String, GlobalKey> _messageKeys = {};

  final List<StreamSubscription<dynamic>> _subs = [];
  bool _foreground = true;
  bool _loading = true;
  String? _error;

  // Poki-Poke / bildirim durumu
  int? _burstId;
  int _burstCounter = 0;
  BiteEvent? _incomingBite;
  int? _biteBurstId;
  int _biteCounter = 0;
  String? _toast;
  VoidCallback? _toastOnTap;
  Timer? _toastTimer;
  DateTime? _lastPokeSent;
  DateTime? _lastBiteSent;
  PokiMessage? _replyingTo;
  final FocusNode _inputFocusNode = FocusNode();

  // ───────────── Sesli Arama ─────────────
  CallSignalingService? _callSignaling;
  StreamSubscription<IncomingCallEvent>? _incomingCallSub;
  StreamSubscription<CallEndReason>? _callEndedSub;
  bool _callScreenOpen = false;
  bool _incomingSheetOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NotificationCenter.instance.isChatVisible = true;
    NotificationRouter.isChatScreenOpen = true;
    _scrollController = ScrollController();
    _scrollController.addListener(_onScroll);
    _init();
  }

  void _onPresenceChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NotificationCenter.instance.isChatVisible = false;
    NotificationRouter.isChatScreenOpen = false;
    _toastTimer?.cancel();
    _highlightTimer?.cancel();
    _searchDebounceTimer?.cancel();
    _scrollController.dispose();
    _searchController.dispose();
    _inputFocusNode.dispose();
    for (final s in _subs) {
      s.cancel();
    }
    _incomingCallSub?.cancel();
    _callEndedSub?.cancel();
    _callSignaling?.dispose();
    _presence?.removeListener(_onPresenceChanged);
    if (RoomPresence.current == _presence) {
      _presence?.setActivity(PokiActivity.inApp);
    }
    super.dispose();
  }

  void _listen<T>(Stream<T> stream, void Function(T) onData) {
    _subs.add(stream.listen(onData, onError: (_) {}));
  }

  Future<void> _init() async {
    try {
      final myId = _myIdOrNull;
      if (myId == null) {
        if (mounted) {
          setState(() {
            _loading = false;
            _error = 'Oturum bulunamadı, lütfen tekrar giriş yapın 🐾';
          });
        }
        return;
      }

      final room = await _rooms.fetchRoom(widget.roomId);
      final partnerId = room.partnerOf(myId);
      final me = await _users.fetchMe();
      final partner = await _users.fetchUser(partnerId);
      if (!mounted) return;

      final presence = RoomPresence.ensure(
        roomId: widget.roomId,
        myId: myId,
        partnerId: partnerId,
      );
      presence.removeListener(_onPresenceChanged);
      presence.addListener(_onPresenceChanged);
      presence.join();
      presence.setActivity(PokiActivity.chatting);

      NotificationCenter.instance.bindRoom(
        widget.roomId,
        partnerNickname: partner.nickname,
      );

      // Sesli arama servisini başlat
      final signaling = CallSignalingService(
        roomId: widget.roomId,
        myId: myId,
        partnerId: partnerId,
      );
      await signaling.init();
      if (!mounted) {
        signaling.dispose();
        return;
      }

      _incomingCallSub = signaling.onIncomingCall.listen(_onIncomingCall);
      _callEndedSub = signaling.onCallEnded.listen(_onCallEnded);

      setState(() {
        _room = room;
        _me = me;
        _partner = partner;
        _presence = presence;
        _callSignaling = signaling;
        _loading = false;
      });

      _listen(presence.pokes, _onPoke);
      _listen(presence.bites, _onBite);
      _listen(presence.doodleInvites, _onDoodleInvite);
      GameLobbyService.instance.init(widget.roomId);
      _listen(GameLobbyService.instance.onQuizInvite, _onQuizInvite);
      _listen(GameLobbyService.instance.onPuzzleInvite, _onPuzzleInvite);
      _listen(GameLobbyService.instance.onCanvasInvite, _onCanvasInvite);
      _listen(_users.watchMe(), (u) => _setState(() => _me = u));
      _listen(_users.watchUser(partnerId), (u) => _setState(() => _partner = u));
      _listen(_rooms.watchRoom(widget.roomId), (r) => _setState(() => _room = r));
      _listen(_messages.watchMessages(widget.roomId, limit: 40), (list) {
        if (!mounted) return;
        final liveIds = {for (final m in list) m.id};
        // Canlı 40 mesajlık pencereden düşen eski mesajları arşivde tut.
        final dropped =
            _streamMessages.where((m) => !liveIds.contains(m.id)).toList();
        if (dropped.isNotEmpty) {
          _mergeOlder(dropped);
        }
        if (!_hasMoreOlderInitialized) {
          _hasMoreOlderInitialized = true;
          if (list.length < 40 && _olderMessages.isEmpty) {
            _hasMoreOlder = false;
          }
        }
        _streamMessages = list;
        _rebuildMergedList();
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Oda yüklenemedi, tekrar dener misin?';
        });
      }
    }
  }

  void _mergeOlder(List<PokiMessage> incoming) {
    if (incoming.isEmpty) return;
    final seen = {for (final m in _olderMessages) m.id};
    for (final m in incoming) {
      if (seen.add(m.id)) {
        _olderMessages.add(m);
      }
    }
  }

  void _rebuildMergedList() {
    final map = <String, PokiMessage>{};
    for (final m in _olderMessages) {
      map[m.id] = m;
    }
    for (final m in _streamMessages) {
      map[m.id] = m;
    }
    final merged = map.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _messageKeys.removeWhere((id, _) => !map.containsKey(id));
    _setState(() => _list = merged);
    _maybeMarkRead();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final max = _scrollController.position.maxScrollExtent;
    final current = _scrollController.position.pixels;
    if (max > 0 &&
        current >= max - 200 &&
        !_loadingOlder &&
        _hasMoreOlder &&
        _list.isNotEmpty) {
      _loadOlderMessages();
    }
  }

  Future<void> _loadOlderMessages() async {
    if (_loadingOlder || !_hasMoreOlder || _list.isEmpty) return;
    setState(() {
      _loadingOlder = true;
    });

    try {
      final oldest = _list.last;
      final older = await _messages.fetchOlderMessages(
        widget.roomId,
        before: oldest.createdAt,
        limit: 40,
      );

      if (!mounted) return;
      final existingIds = {for (final m in _list) m.id};
      final newlyFetched =
          older.where((m) => !existingIds.contains(m.id)).toList();

      setState(() {
        if (older.length < 40 || newlyFetched.isEmpty) {
          _hasMoreOlder = false;
        }
        _mergeOlder(newlyFetched);
        _loadingOlder = false;
      });
      _rebuildMergedList();
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingOlder = false;
        });
      }
    }
  }

  void _toggleSearch() {
    _searchDebounceTimer?.cancel();
    _searchSeq++;
    setState(() {
      _isSearchActive = !_isSearchActive;
      if (!_isSearchActive) {
        _searchController.clear();
        _selectedSearchFilter = 'all';
        _searchResults = null;
        _searchMatchIndex = -1;
        _isSearchingRunning = false;
        _highlightedMessageId = null;
        _highlightTimer?.cancel();
      }
    });
  }

  void _onSearchQueryChanged(String query) {
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = Timer(const Duration(milliseconds: 320), () {
      _runSearch();
    });
  }

  void _onSearchFilterChanged(String filter) {
    _searchDebounceTimer?.cancel();
    setState(() {
      _selectedSearchFilter = filter;
    });
    _runSearch();
  }

  Future<void> _runSearch() async {
    final seq = ++_searchSeq;
    final q = _searchController.text.trim();
    if (q.isEmpty && _selectedSearchFilter == 'all') {
      if (!mounted) return;
      setState(() {
        _searchResults = null;
        _searchMatchIndex = -1;
        _isSearchingRunning = false;
      });
      return;
    }

    setState(() {
      _isSearchingRunning = true;
    });

    try {
      final results = await _messages.searchMessages(
        widget.roomId,
        query: q.isEmpty ? null : q,
        messageType:
            _selectedSearchFilter == 'all' ? null : _selectedSearchFilter,
        limit: 80,
      );

      if (!mounted || !_isSearchActive || seq != _searchSeq) return;
      setState(() {
        _searchResults = results;
        _searchMatchIndex = results.isNotEmpty ? 0 : -1;
        _isSearchingRunning = false;
      });

      if (results.isNotEmpty) {
        _jumpToMessage(results.first);
      }
    } catch (_) {
      if (mounted && seq == _searchSeq) {
        setState(() {
          _isSearchingRunning = false;
        });
      }
    }
  }

  // ListView(reverse: true) üzerinde yukarı ok = daha eski mesaj (daha yüksek index).
  void _onPrevMatch() {
    final results = _searchResults;
    if (results == null || results.isEmpty) return;
    setState(() {
      _searchMatchIndex = (_searchMatchIndex + 1) % results.length;
    });
    _jumpToMessage(results[_searchMatchIndex]);
  }

  // ListView(reverse: true) üzerinde aşağı ok = daha yeni mesaj (daha düşük index).
  void _onNextMatch() {
    final results = _searchResults;
    if (results == null || results.isEmpty) return;
    setState(() {
      _searchMatchIndex =
          (_searchMatchIndex - 1 + results.length) % results.length;
    });
    _jumpToMessage(results[_searchMatchIndex]);
  }

  void _jumpToMessage(PokiMessage target) => _scrollToMessage(target);

  void _onReplyTap(String replyMessageId) {
    if (replyMessageId.isEmpty) return;
    _scrollToMessageId(replyMessageId);
  }

  Future<bool> _ensureMessageLoaded(String messageId) async {
    if (_list.any((m) => m.id == messageId)) return true;

    try {
      if (mounted) {
        setState(() => _loadingOlder = true);
      }

      int batches = 6;
      while (
          !_list.any((m) => m.id == messageId) && _hasMoreOlder && batches > 0) {
        batches--;
        final oldest = _list.isNotEmpty ? _list.last : null;
        if (oldest == null) break;

        final batch = await _messages.fetchOlderMessages(
          widget.roomId,
          before: oldest.createdAt,
          limit: 40,
        );
        if (!mounted) return false;
        final existingIds = {for (final m in _list) m.id};
        final newlyFetched =
            batch.where((m) => !existingIds.contains(m.id)).toList();

        if (batch.length < 40 || newlyFetched.isEmpty) {
          _hasMoreOlder = false;
        }
        _mergeOlder(newlyFetched);
        _rebuildMergedList();
        await WidgetsBinding.instance.endOfFrame;
        if (!_hasMoreOlder) break;
      }

      if (!_list.any((m) => m.id == messageId)) {
        final single = await _messages.fetchSingleMessage(messageId);
        if (!mounted) return false;
        if (single != null) {
          _mergeOlder([single]);
          _rebuildMergedList();
        }
      }

      return _list.any((m) => m.id == messageId);
    } catch (_) {
      return false;
    } finally {
      if (mounted) {
        setState(() => _loadingOlder = false);
      }
    }
  }

  Future<void> _scrollToMessageId(String messageId) async {
    final existing = _list.where((m) => m.id == messageId).firstOrNull;
    if (existing != null) {
      await _scrollToMessage(existing);
      return;
    }

    _showToast('🐾 Yanıtlanan mesaj aranıyor...');
    final loaded = await _ensureMessageLoaded(messageId);
    if (!loaded || !mounted) {
      if (mounted) {
        _showToast('Yanıtlanan mesaj bulunamadı veya silinmiş 🐾');
      }
      return;
    }

    final target = _list.where((m) => m.id == messageId).firstOrNull;
    if (target != null) {
      await _scrollToMessage(target);
    }
  }

  Future<void> _scrollToMessage(PokiMessage target) async {
    final scrollSeq = ++_scrollSeq;
    if (!_list.any((m) => m.id == target.id)) {
      final loaded = await _ensureMessageLoaded(target.id);
      if (!loaded || !mounted || scrollSeq != _scrollSeq) return;
    }

    final idx = _list.indexWhere((m) => m.id == target.id);
    if (idx == -1 || !_scrollController.hasClients) return;

    final key = _messageKeys.putIfAbsent(target.id, () => GlobalKey());

    if (key.currentContext != null) {
      await Scrollable.ensureVisible(
        key.currentContext!,
        alignment: 0.5,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeInOutCubic,
      );
    } else {
      final max = _scrollController.position.maxScrollExtent;
      final avgHeight = max > 0 && _list.length > 1
          ? (max / (_list.length - 1)).clamp(65.0, 180.0)
          : 90.0;
      final targetOffset = (idx * avgHeight).clamp(0.0, max);
      _scrollController.jumpTo(targetOffset);

      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || scrollSeq != _scrollSeq) return;

      final ctx = _messageKeys[target.id]?.currentContext;
      if (ctx != null) {
        await Scrollable.ensureVisible(
          ctx,
          alignment: 0.5,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      } else {
        final newMax = _scrollController.position.maxScrollExtent;
        final newAvg = newMax > 0 && _list.length > 1
            ? newMax / (_list.length - 1)
            : avgHeight;
        _scrollController.jumpTo((idx * newAvg).clamp(0.0, newMax));
        await WidgetsBinding.instance.endOfFrame;
        if (mounted &&
            scrollSeq == _scrollSeq &&
            _messageKeys[target.id]?.currentContext != null) {
          await Scrollable.ensureVisible(
            _messageKeys[target.id]!.currentContext!,
            alignment: 0.5,
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
          );
        }
      }
    }

    if (mounted && scrollSeq == _scrollSeq) {
      setState(() {
        _highlightedMessageId = target.id;
      });
      _highlightTimer?.cancel();
      _highlightTimer = Timer(const Duration(milliseconds: 2800), () {
        if (mounted && _highlightedMessageId == target.id) {
          setState(() {
            _highlightedMessageId = null;
          });
        }
      });
    }
  }

  void _setState(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  // ---------------------------------------------------------------- okundu

  void _maybeMarkRead() {
    if (!_foreground || _myId.isEmpty) return;
    final hasUnread = _list.any(
      (m) => m.senderId != _myId && !m.isRead && m.type != 'foggy',
    );
    if (hasUnread) {
      _messages.markRead(widget.roomId).catchError((_) {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final isForeground = state == AppLifecycleState.resumed;
    if (isForeground == _foreground) return;
    _foreground = isForeground;
    if (isForeground) {
      _presence?.resume();
      _maybeMarkRead();
    } else {
      _presence?.pause();
    }
  }

  // ------------------------------------------------------------ bildirimler

  void _showToast(
    String text, {
    VoidCallback? onTap,
    Duration duration = const Duration(seconds: 4),
  }) {
    if (!mounted) return;
    _toastTimer?.cancel();
    setState(() {
      _toast = text;
      _toastOnTap = onTap;
    });
    _toastTimer = Timer(duration, _hideToast);
  }

  void _hideToast() {
    if (!mounted) return;
    setState(() {
      _toast = null;
      _toastOnTap = null;
    });
  }

  void _pushRoomSubroute(
    Widget page, {
    bool protectedFullscreen = false,
    PokiActivity? activity,
  }) {
    NotificationCenter.instance.isChatVisible = false;
    if (protectedFullscreen) {
      NotificationRouter.isProtectedFullscreenActive = true;
    }
    if (activity != null) {
      _presence?.setActivity(activity);
    }
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page))
        .then((_) {
      NotificationCenter.instance.isChatVisible = true;
      if (protectedFullscreen) {
        NotificationRouter.isProtectedFullscreenActive = false;
      }
      if (mounted && activity != null) {
        _presence?.setActivity(PokiActivity.chatting);
      }
    });
  }

  void _onPoke(PokeEvent event) {
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    setState(() => _burstId = ++_burstCounter);
    _showToast('Pıt! 🐾 ${event.nickname} şu an seni düşünüyor');
  }

  void _onBite(BiteEvent event) {
    if (!mounted) return;
    HapticFeedback.heavyImpact();
    setState(() {
      _incomingBite = event;
      _biteBurstId = ++_biteCounter;
    });
    final title = event.title ?? 'Tatlı Isırık';
    final emoji = event.emoji ?? '🦷';
    _showToast('$emoji ${event.nickname} seni ısırdı: $title! 🩹');
  }

  void _onDoodleInvite(PokeEvent event) {
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    _showToast(
      '🎨 ${event.nickname} birlikte çizmeye çağırıyor • Katıl',
      duration: const Duration(seconds: 12),
      onTap: () {
        _hideToast();
        _openLive(invite: false);
      },
    );
  }

  void _onQuizInvite(QuizInvite invite) {
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    _showToast(
      '🐾 ${invite.hostNickname} seni Poki Quiz\'e çağırıyor 💖 Katıl',
      duration: const Duration(seconds: 15),
      onTap: () {
        _hideToast();
        GameLobbyService.instance.clearQuizInvite();
        _pushRoomSubroute(
          QuizGameScreen(
            roomId: widget.roomId,
            config: invite.config,
            deck: QuizDeck(invite.questions),
            isHost: false,
          ),
          protectedFullscreen: true,
        );
      },
    );
  }

  void _onCanvasInvite(CanvasInvite invite) {
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    _showToast(
      '🐾 ${invite.hostNickname} seni İki Pati Bir Tuval\'e çağırıyor 🎨 Katıl',
      duration: const Duration(seconds: 15),
      onTap: () {
        _hideToast();
        GameLobbyService.instance.clearCanvasInvite();
        _pushRoomSubroute(
          PokiCanvasScreen(
            roomId: widget.roomId,
            isCoop: true,
            myNickname: _me?.nickname,
            partnerNickname: _partner?.nickname ?? invite.hostNickname,
          ),
          protectedFullscreen: true,
        );
      },
    );
  }

  void _onPuzzleInvite(PuzzleInvite invite) {
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    _showToast(
      '🧩 ${invite.hostNickname} seni Poki Puzzle\'a çağırıyor 💖 Katıl',
      duration: const Duration(seconds: 15),
      onTap: () {
        _hideToast();
        GameLobbyService.instance.clearPuzzleInvite();
        _pushRoomSubroute(
          PuzzleGameScreen(
            roomId: widget.roomId,
            config: invite.config,
            isHost: false,
          ),
          protectedFullscreen: true,
        );
      },
    );
  }

  void _handleQuickAction(String actionType) {
    HapticFeedback.mediumImpact();
    if (actionType == 'doodle') {
      _openLive(invite: false);
    } else if (actionType == 'quiz') {
      final invite = GameLobbyService.instance.activeQuizInvite;
      if (invite != null) {
        GameLobbyService.instance.clearQuizInvite();
        _pushRoomSubroute(
          QuizGameScreen(
            roomId: widget.roomId,
            config: invite.config,
            deck: QuizDeck(invite.questions),
            isHost: false,
          ),
          protectedFullscreen: true,
        );
      } else {
        _pushRoomSubroute(
          QuizLobbyScreen(roomId: widget.roomId),
          activity: PokiActivity.gamesHub,
        );
      }
    } else if (actionType == 'puzzle') {
      final invite = GameLobbyService.instance.activePuzzleInvite;
      if (invite != null) {
        GameLobbyService.instance.clearPuzzleInvite();
        _pushRoomSubroute(
          PuzzleGameScreen(
            roomId: widget.roomId,
            config: invite.config,
            isHost: false,
          ),
          protectedFullscreen: true,
        );
      } else {
        _pushRoomSubroute(
          GamesHubScreen(
            roomId: widget.roomId,
            myNickname: _me?.nickname,
            partnerNickname: _partner?.nickname,
          ),
          activity: PokiActivity.gamesHub,
        );
      }
    }
  }

  // ------------------------------------------------------------ Poki-Poke

  Future<void> _openMenu() async {
    final action = await PokiPokeMenu.show(context);
    if (!mounted) return;
    switch (action) {
      case PokiPokeAction.thinkingOfYou:
        await _sendPoke();
      case PokiPokeAction.sweetBite:
        await _sendBite();
      case PokiPokeAction.voiceCall:
        await _startVoiceCall();
      case PokiPokeAction.foggyMessage:
        await _composeFoggy();
      case PokiPokeAction.sticker:
        await _openStickerPicker();
      case PokiPokeAction.liveDoodle:
        _openLive();
      case PokiPokeAction.workshop:
        _openWorkshop();
      case PokiPokeAction.memories:
        _openMemories();
      case PokiPokeAction.arcade:
        _openArcade();
      case null:
        break;
    }
  }

  void _openArcade() {
    _pushRoomSubroute(
      GamesHubScreen(
        roomId: widget.roomId,
        myNickname: _me?.nickname,
        partnerNickname: _partner?.nickname,
      ),
      activity: PokiActivity.gamesHub,
    );
  }

  Future<void> _sendPoke() async {
    final now = DateTime.now();
    final last = _lastPokeSent;
    if (last != null && now.difference(last) < _pokeCooldown) {
      _snack('Biraz yavaş, kedi nefes alsın 🐾');
      return;
    }
    _lastPokeSent = now;
    try {
      await _presence?.sendPoke(_me?.nickname ?? 'Biri');
      NotificationRepository.instance.notifyPartner(
        roomId: widget.roomId,
        type: NotificationType.poke,
      );
      final partnerName = _partner?.nickname ?? 'Karşı taraf';
      _snack(
        (_presence?.partnerOnline ?? false)
            ? 'Poki-Poke gönderildi 🐾'
            : '$partnerName şu an uyuyor, Poki-Poke\'u görmeyebilir 💤',
      );
    } catch (_) {
      _snack('Poki-Poke gönderilemedi, tekrar dener misin?');
    }
  }

  Future<void> _sendBite({String? spot}) async {
    final now = DateTime.now();
    final last = _lastBiteSent;
    if (last != null && now.difference(last) < _biteCooldown) {
      _snack('Biraz yavaş, kedi nefes alsın 🐾');
      return;
    }
    _lastBiteSent = now;
    final scenario = PokiBiteScenario.getRandom();
    final finalSpot = spot ?? scenario.spot;
    final myNick = _me?.nickname ?? 'Biri';
    final partnerNick = _partner?.nickname ?? 'Karşı taraf';
    try {
      await _messages.sendBite(
        widget.roomId,
        spot: finalSpot,
        bittenName: partnerNick,
        senderName: myNick,
        title: scenario.title,
        phrase: scenario.phrase,
        emoji: scenario.emoji,
      );
      await _presence?.sendBite(
        myNick,
        spot: finalSpot,
        title: scenario.title,
        phrase: scenario.phrase,
        emoji: scenario.emoji,
      );
      NotificationRepository.instance.notifyPartner(
        roomId: widget.roomId,
        type: NotificationType.poke,
      );
      _snack('${scenario.emoji} ${scenario.title} yapıldı! 🐾');
    } on PokiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('Isırık gönderilemedi, tekrar dener misin?');
    }
  }

  Future<void> _composeFoggy() async {
    final text = await FoggyComposeSheet.show(context);
    if (text == null) return;
    try {
      await _messages.sendFoggy(widget.roomId, text);
    } on PokiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('Buğulu mesaj gönderilemedi 🐾');
    }
  }

  // ----------------------------------------------- Atölye / Anılar / Canlı

  Future<void> _openStickerPicker() {
    return StickerPickerSheet.show(
      context,
      roomId: widget.roomId,
      onOpenWorkshop: _openWorkshop,
      onPick: (sticker) async {
        try {
          await _messages.sendSticker(widget.roomId, sticker.id);
        } on PokiException catch (e) {
          _snack(e.message);
        } catch (_) {
          _snack('Çıkartma gönderilemedi 🐾');
        }
      },
    );
  }

  Future<void> _inviteToDoodle() async {
    try {
      await _presence?.sendDoodleInvite(_me?.nickname ?? 'Biri');
    } catch (_) {}
  }

  void _openWorkshop() {
    _pushRoomSubroute(
      DoodleStudioScreen(
        roomId: widget.roomId,
        onInvitePartner: _inviteToDoodle,
      ),
      activity: PokiActivity.workshop,
    );
  }

  void _openLive({bool invite = true}) {
    _pushRoomSubroute(
      LiveDoodleScreen(
        roomId: widget.roomId,
        onInvitePartner: invite ? _inviteToDoodle : null,
      ),
      protectedFullscreen: true,
      activity: PokiActivity.inLiveDoodle,
    );
  }

  void _openMemories() {
    _pushRoomSubroute(
      MemoriesScreen(roomId: widget.roomId),
      activity: PokiActivity.memories,
    );
  }

  Future<void> _onMessageLongPress(PokiMessage m, bool mine) async {
    final pinnable =
        m.type == 'text' || m.type == 'sticker' || m.type == 'foggy';
    final hidden = m.type == 'foggy' && !mine && !m.isRead;
    if (!pinnable || hidden) return;

    final pin = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: PokiColors.backgroundOf(context),
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(PokiRadius.card)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
          child: ListTile(
            leading: const Icon(Icons.push_pin_rounded),
            title: const Text('Anılara İğnele'),
            onTap: () => Navigator.of(ctx).pop(true),
          ),
        ),
      ),
    );
    if (pin != true || !mounted) return;
    try {
      await _memories.addFromMessage(m);
      _snack('Anılara iğnelendi 📌');
    } on PokiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('Anılara eklenemedi 🐾');
    }
  }

  // ------------------------------------------------------------- mesajlar

  Future<void> _onFoggyRevealed(String messageId) async {
    try {
      await _messages.markMessageRead(messageId);
    } catch (_) {}
    NotificationRepository.instance.notifyPartner(
      roomId: widget.roomId,
      type: NotificationType.foggyRevealed,
    );
  }

  void _startReply(PokiMessage m) {
    setState(() => _replyingTo = m);
    _inputFocusNode.requestFocus();
  }

  PokiReplyInfo? get _currentReplyInfo {
    final m = _replyingTo;
    if (m == null) return null;
    final senderName = m.senderId == _myId
        ? (_me?.nickname ?? 'Sen')
        : (_partner?.nickname ?? 'Partnerin');
    final snippet = m.displaySnippet;
    return PokiReplyInfo(
      messageId: m.id,
      senderNickname: senderName,
      snippet: snippet,
    );
  }

  Future<void> _send(String text) async {
    final originalReply = _replyingTo;
    final replyInfo = _currentReplyInfo;
    setState(() => _replyingTo = null);

    try {
      await _messages.sendText(widget.roomId, text, reply: replyInfo);
    } on PokiException catch (e) {
      if (mounted && _replyingTo == null && originalReply != null) {
        setState(() => _replyingTo = originalReply);
      }
      _snack(e.message);
    } catch (_) {
      if (mounted && _replyingTo == null && originalReply != null) {
        setState(() => _replyingTo = originalReply);
      }
      _snack('Mesaj gönderilemedi 🐾');
    }
  }

  Future<void> _sendVoice(VoiceRecordResult result) async {
    final originalReply = _replyingTo;
    final replyInfo = _currentReplyInfo;
    setState(() => _replyingTo = null);

    try {
      final voiceRepo = VoiceRepository();
      final voiceData = await voiceRepo.prepareVoiceData(
        roomId: widget.roomId,
        bytes: result.bytes,
        durationMs: result.durationMs,
        waveform: result.waveform,
      );

      await _messages.sendVoice(widget.roomId, voiceData, reply: replyInfo);
    } on PokiException catch (e) {
      if (mounted && _replyingTo == null && originalReply != null) {
        setState(() => _replyingTo = originalReply);
      }
      _snack(e.message);
    } catch (_) {
      if (mounted && _replyingTo == null && originalReply != null) {
        setState(() => _replyingTo = originalReply);
      }
      _snack('Sesli mesaj gönderilemedi 🐾');
    }
  }

  // ─────────────────────── SESLİ ARAMA ───────────────────────

  Future<void> _startVoiceCall() async {
    final signaling = _callSignaling;
    final partner = _partner;
    if (signaling == null || partner == null) return;

    if (signaling.state != CallState.idle) {
      _snack('Zaten bir arama devam ediyor 📞');
      return;
    }

    HapticFeedback.mediumImpact();
    await signaling.startCall();

    if (!mounted || signaling.state == CallState.idle) return;
    _openCallScreen(signaling, partner);
  }

  void _onIncomingCall(IncomingCallEvent event) {
    final signaling = _callSignaling;
    final partner = _partner;
    if (signaling == null || partner == null || !mounted) return;
    if (_incomingSheetOpen || _callScreenOpen) return;

    _incomingSheetOpen = true;
    HapticFeedback.heavyImpact();

    IncomingCallSheet.show(
      context,
      caller: partner,
      onAccept: () async {
        _incomingSheetOpen = false;
        Navigator.of(context).pop();
        await signaling.acceptCall();
        if (!mounted || signaling.state == CallState.idle) return;
        _openCallScreen(signaling, partner);
      },
      onReject: () {
        _incomingSheetOpen = false;
        Navigator.of(context).pop();
        signaling.rejectCall();
      },
    ).whenComplete(() {
      _incomingSheetOpen = false;
    });
  }

  void _onCallEnded(CallEndReason reason) {
    if (!mounted) return;
    if (_incomingSheetOpen) {
      _incomingSheetOpen = false;
      Navigator.of(context).maybePop();
    }
    setState(() {
      _callScreenOpen = false;
    });

    switch (reason) {
      case CallEndReason.rejected:
        _showToast('Arama reddedildi 📵');
      case CallEndReason.noAnswer:
        _showToast('Cevap yok 📵');
      case CallEndReason.connectionLost:
        _showToast('Bağlantı kesildi ⚠️');
      case CallEndReason.ended:
        break;
    }
  }

  void _openCallScreen(CallSignalingService signaling, PokiUser partner) {
    if (_callScreenOpen || signaling.state == CallState.idle) return;
    NotificationRouter.isProtectedFullscreenActive = true;
    setState(() => _callScreenOpen = true);
    Navigator.of(context)
        .push(
      MaterialPageRoute<void>(
        builder: (_) => VoiceCallScreen(
          partner: partner,
          signaling: signaling,
          isCaller: signaling.isCaller,
        ),
      ),
    )
        .then((_) {
      NotificationRouter.isProtectedFullscreenActive = false;
      if (mounted) {
        setState(() => _callScreenOpen = false);
      }
    });
  }

  // ─────────────────────────────────────────────────────────────

  Future<void> _confirmClosePocket() async {
    final partnerName = _partner?.nickname ?? 'karşı taraf';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Row(
          children: [
            Text('🐾', style: TextStyle(fontSize: 24)),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Cebi kapatalım mı?',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: Text(
          '$partnerName ile olan mevcut odanız sonlandırılacak. Başka biriyle eşleşebilmek veya odayı sıfırlamak için bu gereklidir.\n\nEmin misin?',
          style: const TextStyle(fontSize: 14, height: 1.4),
        ),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Vazgeç', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red.shade400,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Evet, Cebi Kapat'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _rooms.closeRoom();
      NotificationCenter.instance.unbindRoom();
      GameLobbyService.instance.reset();
      RoomPresence.current?.dispose();
      RoomPresence.current = null;
    } on PokiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('Cep kapatılamadı 🐾');
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  // ----------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body:
            Center(child: CircularProgressIndicator(color: PokiColors.primary)),
      );
    }
    if (_error != null) {
      return Scaffold(body: Center(child: Text(_error!)));
    }

    final presence = _presence;
    final signaling = _callSignaling;
    final partner = _partner;
    final isInCall = signaling != null && signaling.state != CallState.idle;

    return Scaffold(
      body: Stack(
        children: [
          Column(
            children: [
              RoomHeader(
                me: _me,
                partner: _partner,
                partnerOnline: presence?.partnerOnline ?? false,
                partnerActivity:
                    presence?.partnerActivity ?? PokiActivity.offline,
                streak: _room?.streakCount ?? 1,
                onClosePocket: _confirmClosePocket,
                onPetTap: () {
                  _pushRoomSubroute(
                    PetScreen(
                      roomId: widget.roomId,
                      myNickname: _me?.nickname ?? 'Sen',
                      partnerNickname: _partner?.nickname ?? 'Partnerin',
                    ),
                    protectedFullscreen: true,
                  );
                },
                onQuickAction: _handleQuickAction,
                onSearchTap: _toggleSearch,
                isSearching: _isSearchActive,
                onVoiceCallTap: _startVoiceCall,
                onBitePartner: () => _sendBite(),
                partnerHasBandage: presence?.partnerHasBandage ?? false,
                myHasBandage: presence?.myHasBandage ?? false,
                onBandageTap: () => presence?.healPartnerBandage(),
                onMyBandageTap: () => presence?.healMyBandage(),
              ),
              if (_isSearchActive)
                ChatSearchBar(
                  controller: _searchController,
                  selectedFilter: _selectedSearchFilter,
                  onFilterChanged: _onSearchFilterChanged,
                  onQueryChanged: _onSearchQueryChanged,
                  onClose: _toggleSearch,
                  totalMatches: _searchResults?.length ?? 0,
                  currentMatchIndex: _searchMatchIndex,
                  onPrevMatch: _onPrevMatch,
                  onNextMatch: _onNextMatch,
                  isLoading: _isSearchingRunning,
                ),
              Expanded(child: _buildMessages()),
              if (presence?.partnerTyping ?? false)
                TypingPaws(name: _partner?.nickname ?? 'Karşı taraf'),
              if (signaling != null &&
                  partner != null &&
                  !_callScreenOpen &&
                  signaling.state != CallState.idle &&
                  signaling.state != CallState.ringing)
                MiniCallOverlay(
                  partner: partner,
                  signaling: signaling,
                  onOpenCallScreen: () => _openCallScreen(signaling, partner),
                ),
              MessageInput(
                onSend: _send,
                onSendVoice: _sendVoice,
                onTypingChanged: (typing) => presence?.setTyping(typing),
                onOpenMenu: _openMenu,
                replyInfo: _currentReplyInfo,
                onCancelReply: () => setState(() => _replyingTo = null),
                focusNode: _inputFocusNode,
                isInCall: isInCall,
              ),
            ],
          ),
          if (_burstId != null)
            Positioned.fill(
              child: HeartsBurst(
                key: ValueKey(_burstId),
                onDone: () => _setState(() => _burstId = null),
              ),
            ),
          if (_incomingBite != null && _biteBurstId != null)
            Positioned.fill(
              child: BiteOverlay(
                key: ValueKey('bite_$_biteBurstId'),
                senderName: _incomingBite!.nickname,
                spot: _incomingBite!.spot,
                title: _incomingBite!.title,
                phrase: _incomingBite!.phrase,
                emoji: _incomingBite!.emoji,
                onDone: () => _setState(() => _incomingBite = null),
              ),
            ),
          Positioned(
            top: 0,
            left: 16,
            right: 16,
            child: SafeArea(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                transitionBuilder: (child, animation) => SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, -0.6),
                    end: Offset.zero,
                  ).animate(animation),
                  child: FadeTransition(opacity: animation, child: child),
                ),
                child: _toast == null
                    ? const SizedBox.shrink(key: ValueKey('no-toast'))
                    : Padding(
                        key: ValueKey(_toast),
                        padding: const EdgeInsets.only(top: 8),
                        child: PokeToast(text: _toast!, onTap: _toastOnTap),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMessages() {
    if (_list.isEmpty) {
      return Center(
        child: Text(
          'Cebin sessiz... ilk mesajı sen bırak 🐾',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      );
    }

    final showTopIndicator = _loadingOlder || !_hasMoreOlder;
    final totalCount = _list.length + (showTopIndicator ? 1 : 0);

    return ListView.builder(
      controller: _scrollController,
      reverse: true,
      cacheExtent: 600.0,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      itemCount: totalCount,
      itemBuilder: (context, index) {
        if (index == _list.length) {
          if (_loadingOlder) {
            return Container(
              padding: const EdgeInsets.symmetric(vertical: 14),
              alignment: Alignment.center,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: PokiColors.primaryButton,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '🐾 Eski anılar getiriliyor...',
                    style: TextStyle(
                      fontSize: 12,
                      color: PokiColors.textOf(context).withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
            );
          }
          if (!_hasMoreOlder && _list.isNotEmpty) {
            return Container(
              padding: const EdgeInsets.symmetric(vertical: 16),
              alignment: Alignment.center,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text('💖', style: TextStyle(fontSize: 16)),
                  const SizedBox(width: 6),
                  Text(
                    'İkinizin ilk anısı burada başladı 🐾',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: PokiColors.textOf(context).withValues(alpha: 0.55),
                    ),
                  ),
                ],
              ),
            );
          }
          return const SizedBox.shrink();
        }

        final m = _list[index];
        final mine = m.senderId == _myId;
        return MessageBubble(
          key: _messageKeys.putIfAbsent(m.id, () => GlobalKey()),
          message: m,
          isMine: mine,
          isHighlighted: m.id == _highlightedMessageId,
          onFoggyRevealed: () => _onFoggyRevealed(m.id),
          onLongPress: () => _onMessageLongPress(m, mine),
          onSwipeReply: _startReply,
          onReplyTap: _onReplyTap,
          onBiteBack: () => _sendBite(),
          partnerNickname: _partner?.nickname ?? 'Partnerin',
        );
      },
    );
  }
}
