// Poki Tuval & İki Pati Bir Tuval - v3.0.0 (Step 3: Cozy Dock, Share & Mobile Save)
// lib/features/canvas/poki_canvas_screen.dart
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/errors/poki_exception.dart';
import '../../core/theme/poki_theme.dart';
import '../../data/models/poki_notification.dart';
import '../../data/repositories/memory_repository.dart';
import '../../data/repositories/message_repository.dart';
import '../../data/repositories/notification_repository.dart';
import '../../data/repositories/sticker_repository.dart';
import '../../data/services/game_lobby_service.dart';
import '../../data/services/room_presence.dart';
import 'logic/canvas_controller.dart';
import 'logic/coop_canvas_sync.dart';
import 'models/drawing_stroke.dart';
import 'services/image_saver.dart';
import 'widgets/collapsible_toolbar.dart';
import 'widgets/poki_canvas_painter.dart';

class PokiCanvasScreen extends StatefulWidget {
  const PokiCanvasScreen({
    super.key,
    required this.roomId,
    this.isCoop = false,
    this.myNickname,
    this.partnerNickname,
  });

  final String roomId;
  final bool isCoop;
  final String? myNickname;
  final String? partnerNickname;

  @override
  State<PokiCanvasScreen> createState() => _PokiCanvasScreenState();
}

class _PokiCanvasScreenState extends State<PokiCanvasScreen>
    with SingleTickerProviderStateMixin {
  late final CanvasController _controller;
  final CanvasRenderCache _renderCache = CanvasRenderCache();
  final ValueNotifier<Offset?> _smoothedCursorPos = ValueNotifier<Offset?>(null);
  late final Ticker _cursorTicker;

  CoopCanvasSync? _sync;
  Timer? _canvasHeartbeatTimer;
  String? _resolvedPartnerNickname;

  bool _isToolbarExpanded = false;
  bool _isMultiTouch = false;
  bool _isPinching = false;
  bool _isDrawingGesture = false;
  bool _isMiddleClickPanning = false;
  Offset? _middlePanLastPos;
  Offset? _lastFocalPoint;
  double _lastScale = 1.0;
  bool _isSaving = false;

  bool _lastCanUndo = false;
  bool _lastCanRedo = false;
  bool _lastHasStrokes = false;
  CanvasPaperStyle _lastPaperStyle = CanvasPaperStyle.dots;

  // Çizim kağıdı sanal boyutları (Yüksek çözünürlüklü dijital eskiz defteri)
  static const double paperWidth = 1800.0;
  static const double paperHeight = 2400.0;

  @override
  void initState() {
    super.initState();
    _cursorTicker = createTicker(_onCursorTick);
    final client = Supabase.instance.client;
    final myId = client.auth.currentUser?.id ?? 'anon';
    final initialMyNick = widget.myNickname?.trim().isNotEmpty == true
        ? widget.myNickname!.trim()
        : (client.auth.currentUser?.userMetadata?['nickname'] as String? ?? 'Poki');
    _resolvedPartnerNickname = widget.partnerNickname?.trim().isNotEmpty == true
        ? widget.partnerNickname!.trim()
        : null;

    _controller = CanvasController(
      myId: myId,
      myNickname: initialMyNick,
      isCoop: widget.isCoop,
    );
    _controller.addListener(_onCanvasUpdated);

    if (widget.isCoop) {
      _sync = CoopCanvasSync(roomId: widget.roomId, controller: _controller)
        ..addListener(_onSyncUpdated)
        ..init();
      GameLobbyService.instance.notifyInCanvas(
        active: true,
        myNickname: _controller.myNickname,
      );
      _canvasHeartbeatTimer = Timer.periodic(
        const Duration(seconds: 5),
        (_) => GameLobbyService.instance.notifyInCanvas(
          active: true,
          myNickname: _controller.myNickname,
        ),
      );
      _loadNicknames();
    }

    RoomPresence.current?.setActivity(PokiActivity.inApp);

    // İlk açılışta tuvali ekranın ortasına sığdır
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fitCanvasToScreen();
    });
  }

  Future<void> _loadNicknames() async {
    try {
      final client = Supabase.instance.client;
      final myId = client.auth.currentUser?.id;
      final roomRes = await client
          .from('rooms')
          .select('user1_id, user2_id')
          .eq('id', widget.roomId)
          .maybeSingle();
      if (roomRes == null || !mounted) return;

      final ids = [
        roomRes['user1_id'] as String?,
        roomRes['user2_id'] as String?,
      ].whereType<String>().toList();
      if (ids.isEmpty) return;

      final usersRes = await client
          .from('users')
          .select('id, nickname')
          .inFilter('id', ids);

      for (final u in usersRes) {
        final uid = u['id'] as String?;
        final nick = (u['nickname'] as String?)?.trim();
        if (uid == null || nick == null || nick.isEmpty) continue;
        if (uid == myId) {
          _controller.updateMyNickname(nick);
          _sync?.updatePresenceNickname();
        } else {
          _resolvedPartnerNickname = nick;
        }
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  void _onCursorTick(Duration _) {
    final target = _controller.partnerCursor?.position;
    if (target == null) {
      _smoothedCursorPos.value = null;
      _cursorTicker.stop();
      return;
    }
    final current = _smoothedCursorPos.value;
    if (current == null) {
      _smoothedCursorPos.value = target;
      _cursorTicker.stop();
      return;
    }
    final next = Offset.lerp(current, target, 0.34)!;
    if ((next - target).distance < 0.4) {
      _smoothedCursorPos.value = target;
      _cursorTicker.stop();
    } else {
      _smoothedCursorPos.value = next;
    }
  }

  void _onCanvasUpdated() {
    // Partner imlecini yumuşatıcıyla hedefe kaydır
    final cursorPos = _controller.partnerCursor?.position;
    if (cursorPos == null) {
      if (_cursorTicker.isActive) _cursorTicker.stop();
      if (_smoothedCursorPos.value != null) _smoothedCursorPos.value = null;
    } else if (_smoothedCursorPos.value == null) {
      _smoothedCursorPos.value = cursorPos;
    } else if ((_smoothedCursorPos.value! - cursorPos).distance >= 0.4) {
      if (!_cursorTicker.isActive) _cursorTicker.start();
    }

    // Çizim sırasında tüm widget ağacını değil yalnızca üst araç buton durumları değiştiğinde rebuild et
    final canUndo = _controller.canUndo;
    final canRedo = _controller.canRedo;
    final hasStrokes = _controller.strokes.isNotEmpty;
    final paperStyle = _controller.paperStyle;

    if (canUndo != _lastCanUndo ||
        canRedo != _lastCanRedo ||
        hasStrokes != _lastHasStrokes ||
        paperStyle != _lastPaperStyle) {
      _lastCanUndo = canUndo;
      _lastCanRedo = canRedo;
      _lastHasStrokes = hasStrokes;
      _lastPaperStyle = paperStyle;
      if (mounted) setState(() {});
    }
  }

  void _onSyncUpdated() {
    if (mounted) setState(() {});
  }

  Matrix4 _clampTransform(Matrix4 raw, Size viewport) {
    final matrix = raw.clone();
    final scale = matrix.storage[0].clamp(0.20, 5.0);
    matrix.storage[0] = scale;
    matrix.storage[5] = scale;

    final pw = paperWidth * scale;
    final ph = paperHeight * scale;
    const minVisible = 80.0;

    final minTx = minVisible - pw;
    final maxTx = viewport.width - minVisible;
    final minTy = minVisible - ph;
    final maxTy = viewport.height - minVisible;

    matrix.storage[12] = matrix.storage[12].clamp(minTx, maxTx);
    matrix.storage[13] = matrix.storage[13].clamp(minTy, maxTy);
    return matrix;
  }

  void _setClampedTransform(Matrix4 matrix, Size viewport) {
    _controller.transformController.value = _clampTransform(matrix, viewport);
  }

  void _zoomAtFocal(double factor, Offset focalScreen, Size viewport) {
    final matrix = _controller.transformController.value.clone();
    final currentScale = matrix.storage[0];
    final targetScale = (currentScale * factor).clamp(0.20, 5.0);
    final effectiveFactor = targetScale / currentScale;

    final oldTx = matrix.storage[12];
    final oldTy = matrix.storage[13];

    matrix.storage[0] = targetScale;
    matrix.storage[5] = targetScale;
    matrix.storage[12] =
        focalScreen.dx * (1.0 - effectiveFactor) + effectiveFactor * oldTx;
    matrix.storage[13] =
        focalScreen.dy * (1.0 - effectiveFactor) + effectiveFactor * oldTy;

    _setClampedTransform(matrix, viewport);
  }

  void _fitCanvasToScreen() {
    if (!mounted) return;
    final size = MediaQuery.of(context).size;
    final scaleX = (size.width - 32) / paperWidth;
    final scaleY = (size.height - 150) / paperHeight;
    final scale = (scaleX < scaleY ? scaleX : scaleY).clamp(0.15, 1.0);

    final tx = (size.width - paperWidth * scale) / 2;
    final ty = math.max(66.0, (size.height - paperHeight * scale) / 2);

    final matrix = Matrix4.identity()
      ..storage[0] = scale
      ..storage[5] = scale
      ..storage[12] = tx
      ..storage[13] = ty;

    _controller.transformController.value = matrix;
  }

  void _zoomStep(double factor) {
    final size = MediaQuery.of(context).size;
    _zoomAtFocal(factor, Offset(size.width / 2, size.height / 2), size);
  }

  @override
  void dispose() {
    _cursorTicker.dispose();
    _smoothedCursorPos.dispose();
    _renderCache.dispose();
    _canvasHeartbeatTimer?.cancel();
    if (widget.isCoop) {
      GameLobbyService.instance.notifyInCanvas(
        active: false,
        myNickname: _controller.myNickname,
      );
    }
    _sync?.removeListener(_onSyncUpdated);
    _sync?.dispose();
    _controller.removeListener(_onCanvasUpdated);
    _controller.dispose();
    super.dispose();
  }

  void _cancelLocalStrokeAndSync() {
    _isDrawingGesture = false;
    final cancelled = _controller.cancelCurrentStroke();
    if (cancelled != null && widget.isCoop) {
      _sync?.sendStrokeCancel(cancelled.id);
    }
  }

  // --- Dokunma & Çizim & Zoom Olayları ---

  void _onScaleStart(ScaleStartDetails details) {
    if (_isMiddleClickPanning) return;
    if (details.pointerCount >= 2) {
      _isMultiTouch = true;
      _isPinching = false;
      _lastFocalPoint = details.localFocalPoint;
      _lastScale = 1.0;
      _cancelLocalStrokeAndSync();
      return;
    }

    _isMultiTouch = false;
    _isPinching = false;
    _isDrawingGesture = false;
    _lastFocalPoint = details.localFocalPoint;
    _lastScale = 1.0;

    // 1. Kaydır (El) Aracı: Sadece gezinme
    if (_controller.selectedTool == DrawingTool.hand) {
      return;
    }

    final worldPoint = _controller.toWorld(details.localFocalPoint);

    // 2. Çizgi Silgisi Modu: Dokunulan çizgiyi tamamen sil
    if (_controller.selectedTool == DrawingTool.strokeEraser) {
      _deleteStrokeAtWorld(worldPoint);
      return;
    }

    // Kağıt dışındaki boş masaya değince görünmez çizgi başlatma
    if (!CanvasController.isNearPaper(
      worldPoint,
      paperWidth: paperWidth,
      paperHeight: paperHeight,
    )) {
      if (_isToolbarExpanded) {
        setState(() => _isToolbarExpanded = false);
      }
      return;
    }

    // 3. Boya Kovası (Bucket Tool): Dokunulan kapalı alanı pürüzsüz doldur
    if (_controller.selectedTool == DrawingTool.bucket) {
      final fillStroke = _controller.fillAt(
        worldPoint: worldPoint,
        paperWidth: paperWidth,
        paperHeight: paperHeight,
      );
      if (fillStroke != null) {
        HapticFeedback.lightImpact();
        if (widget.isCoop) {
          _sync?.sendOneShotStroke(fillStroke);
        }
      }
      return;
    }

    // 4. Normal Çizim Araçları
    if (_isToolbarExpanded) {
      setState(() => _isToolbarExpanded = false);
    }
    _isDrawingGesture = true;
    _controller.startStroke(
      worldPoint,
      paperWidth: paperWidth,
      paperHeight: paperHeight,
    );
    if (widget.isCoop && _controller.currentStroke != null) {
      _sync?.sendStrokeStart(_controller.currentStroke!);
    }
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    if (_isMiddleClickPanning) return;
    final viewport = MediaQuery.of(context).size;

    // 2 parmakla pinch zoom veya pan (veya çoklu dokunma devam ediyorsa)
    if (details.pointerCount >= 2 || _isMultiTouch) {
      _isMultiTouch = true;
      // İlk parmak önce değip çizgi başlatmışsa derhal hem yerelde hem partnerde iptal et
      _cancelLocalStrokeAndSync();

      if (_lastFocalPoint != null) {
        final delta = details.localFocalPoint - _lastFocalPoint!;
        _lastFocalPoint = details.localFocalPoint;

        final rawRatio = details.scale / _lastScale;
        _lastScale = details.scale;

        if (!_isPinching) {
          if ((details.scale - 1.0).abs() > 0.06) {
            _isPinching = true;
          }
        }

        double scaleFactor = 1.0;
        if (_isPinching && (rawRatio - 1.0).abs() >= 0.004) {
          scaleFactor = 1.0 + (rawRatio - 1.0) * 0.85;
        }

        final matrix = _controller.transformController.value.clone();
        final currentScale = matrix.storage[0];
        final targetScale = (currentScale * scaleFactor).clamp(0.20, 5.0);
        final effectiveFactor = targetScale / currentScale;

        final fx = details.localFocalPoint.dx;
        final fy = details.localFocalPoint.dy;
        final oldTx = matrix.storage[12];
        final oldTy = matrix.storage[13];

        matrix.storage[0] = targetScale;
        matrix.storage[5] = targetScale;
        matrix.storage[12] = fx * (1.0 - effectiveFactor) + effectiveFactor * oldTx + delta.dx;
        matrix.storage[13] = fy * (1.0 - effectiveFactor) + effectiveFactor * oldTy + delta.dy;

        _setClampedTransform(matrix, viewport);
      }
      return;
    }

    // 1. Kaydır (El) Aracı: Tek parmak / mouse sürükleme ile sayfayı taşı
    if (_controller.selectedTool == DrawingTool.hand) {
      if (_lastFocalPoint != null) {
        final delta = details.localFocalPoint - _lastFocalPoint!;
        _lastFocalPoint = details.localFocalPoint;

        final matrix = _controller.transformController.value.clone();
        matrix.storage[12] += delta.dx;
        matrix.storage[13] += delta.dy;

        _setClampedTransform(matrix, viewport);
      }
      return;
    }

    // 2. Çizgi Silgisi: Sürüklenen yoldaki tüm çizgileri sil
    if (_controller.selectedTool == DrawingTool.strokeEraser) {
      final worldPoint = _controller.toWorld(details.localFocalPoint);
      _deleteStrokeAtWorld(worldPoint);
      return;
    }

    if (!_isDrawingGesture) return;

    // 3. Normal Çizim (CustomPainter listenable olduğu için widget ağaç rebuild olmaz)
    final worldPoint = _controller.toWorld(details.localFocalPoint);
    final added = _controller.appendPoint(
      worldPoint,
      paperWidth: paperWidth,
      paperHeight: paperHeight,
    );

    if (added != null && widget.isCoop) {
      _sync?.throttlePoint(
        _controller.currentStroke?.id,
        added.offset,
        pressure: added.pressure,
      );
      _sync?.throttleCursor(added.offset);
    }
  }

  void _onScaleEnd(ScaleEndDetails details) {
    if (_isMultiTouch) {
      _isMultiTouch = false;
      _isPinching = false;
      _isDrawingGesture = false;
      _lastFocalPoint = null;
      _lastScale = 1.0;
    } else if (_controller.selectedTool == DrawingTool.hand) {
      _lastFocalPoint = null;
    } else if (_controller.selectedTool == DrawingTool.strokeEraser) {
      // Çizgi silgisi bitti
    } else if (_isDrawingGesture) {
      _isDrawingGesture = false;
      final finished = _controller.endStroke();
      if (finished != null && widget.isCoop) {
        _sync?.sendStrokeEnd(finished);
      }
    }
    if (widget.isCoop) {
      _sync?.sendCursorHide();
    }
  }

  void _deleteStrokeAtWorld(Offset worldPoint) {
    final deleted = _controller.deleteStrokeAt(worldPoint);
    if (deleted != null) {
      HapticFeedback.lightImpact();
      if (widget.isCoop) {
        _sync?.sendDeleteStroke(deleted.id);
      }
    }
  }

  void _onUndo() {
    final undone = _controller.undo();
    if (undone != null && widget.isCoop) {
      _sync?.sendUndo(undone.id);
    }
  }

  void _onRedo() {
    final redone = _controller.redo();
    if (redone != null && widget.isCoop) {
      _sync?.sendRedo(redone);
    }
  }

  void _onClear() {
    final subtextColor = PokiColors.textOf(context).withValues(alpha: 0.6);
    showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: PokiColors.surfaceOf(context),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Tuvali Temizle 🎨', style: TextStyle(fontWeight: FontWeight.bold)),
        content: const Text('Tuvaldeki tüm çizimler silinecek. Emin misin?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Vazgeç', style: TextStyle(color: subtextColor)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE88A9A),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Temizle', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    ).then((confirmed) {
      if (confirmed == true) {
        _controller.clearCanvas();
        if (widget.isCoop) {
          _sync?.sendClear();
        }
      }
    });
  }

  // --- Tuvali Yüksek Çözünürlüklü Resim Olarak Kaydetme & Paylaşma ---

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          duration: const Duration(seconds: 3),
        ),
      );
  }

  Future<void> _saveCanvasImage() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);

    try {
      final bytes = await PokiCanvasPainter.renderToPngBytes(
        strokes: _controller.strokes,
        paperStyle: _controller.paperStyle,
        paperWidth: paperWidth,
        paperHeight: paperHeight,
      );

      if (bytes != null) {
        final fileName = 'PokiTuval_${DateTime.now().millisecondsSinceEpoch}.png';
        final savedWhere = await CanvasImageSaver.save(bytes, fileName);
        _showSnack('Resim kaydedildi ($savedWhere) 🎨🐾');
      }
    } catch (e) {
      _showSnack('Kaydetme hatası: $e');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _shareCanvasToRoom({
    required bool sendToChat,
    required bool pinToMemory,
  }) async {
    if (_isSaving) return;
    setState(() => _isSaving = true);

    try {
      // Stickers bucket'ı 1 MB sınırı içinde net ve hafif PNG üret
      const candidateScales = [0.5, 0.375, 0.28];
      Uint8List? selectedBytes;
      int outW = (paperWidth * 0.5).round();
      int outH = (paperHeight * 0.5).round();

      for (final s in candidateScales) {
        final bytes = await PokiCanvasPainter.renderToPngBytes(
          strokes: _controller.strokes,
          paperStyle: _controller.paperStyle,
          paperWidth: paperWidth,
          paperHeight: paperHeight,
          scale: s,
        );
        if (bytes != null) {
          selectedBytes = bytes;
          outW = (paperWidth * s).round();
          outH = (paperHeight * s).round();
          if (bytes.length <= 950 * 1024) break;
        }
      }

      if (selectedBytes == null) {
        _showSnack('Resim hazırlanamadı, tekrar dener misin?');
        return;
      }

      final sticker = await StickerRepository.instance.uploadSticker(
        roomId: widget.roomId,
        bytes: selectedBytes,
        width: outW,
        height: outH,
      );

      NotificationRepository.instance.notifyPartner(
        roomId: widget.roomId,
        type: NotificationType.stickerCreated,
      );

      if (sendToChat) {
        await MessageRepository().sendSticker(widget.roomId, sticker.id);
      }
      if (pinToMemory) {
        await MemoryRepository().addSticker(widget.roomId, sticker.id);
      }

      if (sendToChat && pinToMemory) {
        _showSnack('Çizim hem sohbete gönderildi hem anılara iğnelendi! 💖📌');
      } else if (sendToChat) {
        _showSnack('Çizim sohbete çıkartma olarak gönderildi! 💬🐾');
      } else if (pinToMemory) {
        _showSnack('Çizim anılarınıza iğnelendi! 📌✨');
      }
    } on PokiException catch (e) {
      _showSnack(e.message);
    } catch (e) {
      _showSnack('Paylaşım hatası: $e');
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _openExportSheet() async {
    if (_controller.strokes.isEmpty || _isSaving) return;

    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: PokiColors.surfaceOf(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 18, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'Çizimi Kaydet veya Paylaş 🎨',
                  style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
              ),
              const SizedBox(height: 8),
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: const Text('Cihaza İndir / Kaydet'),
                subtitle: const Text('Tam çözünürlüklü PNG (1800×2400)'),
                onTap: () => Navigator.pop(ctx, 'download'),
              ),
              ListTile(
                leading: const Icon(Icons.send_rounded),
                title: const Text('Sohbete Gönder'),
                subtitle: const Text('Çıkartma olarak ikinizin sohbetine düşer'),
                onTap: () => Navigator.pop(ctx, 'chat'),
              ),
              ListTile(
                leading: const Icon(Icons.push_pin_rounded),
                title: const Text('Anılara İğnele'),
                subtitle: const Text('Mantar panonuza kalıcı hatıra ekler'),
                onTap: () => Navigator.pop(ctx, 'memory'),
              ),
              ListTile(
                leading: const Icon(Icons.auto_awesome_rounded),
                title: const Text('Hem Sohbete Hem Anılara Gönder'),
                onTap: () => Navigator.pop(ctx, 'both'),
              ),
            ],
          ),
        ),
      ),
    );

    if (!mounted || action == null) return;
    switch (action) {
      case 'download':
        await _saveCanvasImage();
      case 'chat':
        await _shareCanvasToRoom(sendToChat: true, pinToMemory: false);
      case 'memory':
        await _shareCanvasToRoom(sendToChat: false, pinToMemory: true);
      case 'both':
        await _shareCanvasToRoom(sendToChat: true, pinToMemory: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.isCoop ? 'İki Pati 🐾' : 'Poki Tuval 🎨';
    final fullTitle = widget.isCoop ? 'İki Pati Bir Tuval 🐾' : 'Poki Tuval 🎨';
    final textColor = PokiColors.textOf(context);
    final isWide = MediaQuery.of(context).size.width >= 640;

    final isNightPaper = _controller.paperStyle == CanvasPaperStyle.night;
    final deskColor = isNightPaper
        ? const Color(0xFF16131B)
        : (PokiColors.isDark(context)
            ? PokiColors.darkBackground
            : const Color(0xFFF7F3EC));

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        // Ctrl + Z / Cmd + Z: Geri Al
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () {
          if (_controller.canUndo) _onUndo();
        },
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): () {
          if (_controller.canUndo) _onUndo();
        },
        // Ctrl + Y: İleri Al
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): () {
          if (_controller.canRedo) _onRedo();
        },
        // Ctrl + Shift + Z / Cmd + Shift + Z: İleri Al
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true): () {
          if (_controller.canRedo) _onRedo();
        },
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true): () {
          if (_controller.canRedo) _onRedo();
        },
        // Ctrl + S / Cmd + S: Cihaza Kaydet
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          if (_controller.strokes.isNotEmpty && !_isSaving) _saveCanvasImage();
        },
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () {
          if (_controller.strokes.isNotEmpty && !_isSaving) _saveCanvasImage();
        },
        // Araç Kısayolları (F, B, E, H)
        const SingleActivator(LogicalKeyboardKey.keyF): () {
          _controller.setTool(DrawingTool.brush);
          HapticFeedback.selectionClick();
          setState(() {});
        },
        const SingleActivator(LogicalKeyboardKey.keyB): () {
          _controller.setTool(DrawingTool.bucket);
          HapticFeedback.selectionClick();
          setState(() {});
        },
        const SingleActivator(LogicalKeyboardKey.keyE): () {
          _controller.setTool(DrawingTool.strokeEraser);
          HapticFeedback.selectionClick();
          setState(() {});
        },
        const SingleActivator(LogicalKeyboardKey.keyH): () {
          _controller.setTool(DrawingTool.hand);
          HapticFeedback.selectionClick();
          setState(() {});
        },
        // Zoom Kısayolları (+, -, 0)
        const SingleActivator(LogicalKeyboardKey.equal, control: true): () => _zoomStep(1.18),
        const SingleActivator(LogicalKeyboardKey.add): () => _zoomStep(1.18),
        const SingleActivator(LogicalKeyboardKey.minus, control: true): () => _zoomStep(0.85),
        const SingleActivator(LogicalKeyboardKey.numpadSubtract): () => _zoomStep(0.85),
        const SingleActivator(LogicalKeyboardKey.digit0, control: true): _fitCanvasToScreen,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
      backgroundColor: deskColor,
      body: AnimatedContainer(
        duration: const Duration(milliseconds: 260),
        color: deskColor,
        child: SafeArea(
        child: Stack(
          children: [
            // 1. Bilgisayar Mouse Scroll + Dokunmatik İnteraktif Çizim Alanı
            Positioned.fill(
              child: Listener(
                onPointerDown: (event) {
                  // Bilgisayarda mouse orta tuşu (tekerlek tuşu / kMiddleMouseButton) ile basılı tutup kaydırma
                  if ((event.buttons & kMiddleMouseButton) != 0) {
                    _isMiddleClickPanning = true;
                    _middlePanLastPos = event.localPosition;
                    _cancelLocalStrokeAndSync();
                    setState(() {});
                  }
                },
                onPointerMove: (event) {
                  if (_isMiddleClickPanning && _middlePanLastPos != null) {
                    final delta = event.localPosition - _middlePanLastPos!;
                    _middlePanLastPos = event.localPosition;

                    final matrix = _controller.transformController.value.clone();
                    matrix.storage[12] += delta.dx;
                    matrix.storage[13] += delta.dy;
                    _setClampedTransform(matrix, MediaQuery.of(context).size);
                  }
                },
                onPointerUp: (event) {
                  if (_isMiddleClickPanning) {
                    _isMiddleClickPanning = false;
                    _middlePanLastPos = null;
                    setState(() {});
                  }
                },
                onPointerCancel: (event) {
                  if (_isMiddleClickPanning) {
                    _isMiddleClickPanning = false;
                    _middlePanLastPos = null;
                    setState(() {});
                  }
                },
                onPointerSignal: (pointerSignal) {
                  // Bilgisayarda mouse tekerleğiyle yakınlaşma / uzaklaşma
                  if (pointerSignal is PointerScrollEvent) {
                    final delta = pointerSignal.scrollDelta.dy;
                    if (delta == 0) return;

                    final factor = delta < 0 ? 1.12 : 0.89;
                    _zoomAtFocal(
                      factor,
                      pointerSignal.localPosition,
                      MediaQuery.of(context).size,
                    );
                  }
                },
                child: MouseRegion(
                  cursor: _isMiddleClickPanning
                      ? SystemMouseCursors.grabbing
                      : (_controller.selectedTool == DrawingTool.hand
                          ? SystemMouseCursors.grab
                          : SystemMouseCursors.precise),
                  onHover: widget.isCoop
                      ? (event) {
                          if (_isMiddleClickPanning) return;
                          _sync?.throttleCursor(_controller.toWorld(event.localPosition));
                        }
                      : null,
                  onExit: widget.isCoop
                      ? (_) => _sync?.sendCursorHide()
                      : null,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onScaleStart: _onScaleStart,
                    onScaleUpdate: _onScaleUpdate,
                    onScaleEnd: _onScaleEnd,
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: PokiCanvasPainter(
                          controller: _controller,
                          cache: _renderCache,
                          paperWidth: paperWidth,
                          paperHeight: paperHeight,
                          smoothedCursorPos: _smoothedCursorPos,
                        ),
                        size: Size.infinite,
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // 2. Üst Bar (Çakışmasız Responsive Sol & Sağ Kapsüller)
            Positioned(
              top: 10,
              left: 12,
              right: 12,
              child: Row(
                children: [
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        height: 42,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: PokiColors.surfaceOf(context).withValues(alpha: 0.95),
                          borderRadius: BorderRadius.circular(21),
                          border: Border.all(
                            color: PokiColors.textOf(context).withValues(alpha: 0.12),
                            width: 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.06),
                              blurRadius: 10,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 16),
                              onPressed: () => Navigator.of(context).pop(),
                              tooltip: 'Geri Dön',
                              padding: const EdgeInsets.all(6),
                              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                            ),
                            const SizedBox(width: 2),
                            Flexible(
                              child: Padding(
                                padding: const EdgeInsets.only(right: 10, left: 2),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        isWide ? fullTitle : title,
                                        overflow: TextOverflow.ellipsis,
                                        maxLines: 1,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                          color: textColor,
                                        ),
                                      ),
                                    ),
                                    if (widget.isCoop && _sync != null) ...[
                                      const SizedBox(width: 6),
                                      _buildConnectionPill(context, _sync!, isWide: isWide),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    height: 42,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: PokiColors.surfaceOf(context).withValues(alpha: 0.95),
                      borderRadius: BorderRadius.circular(21),
                      border: Border.all(
                        color: PokiColors.textOf(context).withValues(alpha: 0.12),
                        width: 1.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.06),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Geri Al (Ctrl+Z)
                        IconButton(
                          icon: const Icon(Icons.undo_rounded, size: 19),
                          tooltip: 'Geri Al (Ctrl+Z)',
                          padding: const EdgeInsets.all(6),
                          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                          color: _controller.canUndo ? textColor : Colors.grey.shade400,
                          onPressed: _controller.canUndo ? _onUndo : null,
                        ),
                        // İleri Al (Ctrl+Y)
                        IconButton(
                          icon: const Icon(Icons.redo_rounded, size: 19),
                          tooltip: 'İleri Al (Ctrl+Y)',
                          padding: const EdgeInsets.all(6),
                          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                          color: _controller.canRedo ? textColor : Colors.grey.shade400,
                          onPressed: _controller.canRedo ? _onRedo : null,
                        ),
                        if (isWide) ...[
                          // Uzaklaş (-)
                          IconButton(
                            icon: const Icon(Icons.remove_circle_outline_rounded, size: 19),
                            tooltip: 'Uzaklaş (-)',
                            padding: const EdgeInsets.all(6),
                            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                            onPressed: () => _zoomStep(0.85),
                          ),
                          // Yakınlaş (+)
                          IconButton(
                            icon: const Icon(Icons.add_circle_outline_rounded, size: 19),
                            tooltip: 'Yakınlaş (+)',
                            padding: const EdgeInsets.all(6),
                            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                            onPressed: () => _zoomStep(1.18),
                          ),
                        ],
                        // Ekrana Sığdır (Ctrl+0)
                        IconButton(
                          icon: const Icon(Icons.fit_screen_rounded, size: 19),
                          tooltip: 'Ekrana Sığdır (Ctrl+0)',
                          padding: const EdgeInsets.all(6),
                          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                          onPressed: _fitCanvasToScreen,
                        ),
                        // Kaydet & Paylaş Menüsü
                        IconButton(
                          icon: _isSaving
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.ios_share_rounded, size: 19),
                          tooltip: 'Kaydet veya Sohbete/Anılara Paylaş',
                          padding: const EdgeInsets.all(6),
                          constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                          color: PokiColors.primaryButtonOf(context),
                          onPressed: _controller.strokes.isNotEmpty && !_isSaving
                              ? _openExportSheet
                              : null,
                        ),
                        if (isWide)
                          // Temizle (Geniş ekranda doğrudan buton)
                          IconButton(
                            icon: const Icon(Icons.delete_outline_rounded, size: 19),
                            tooltip: 'Tuvali Temizle',
                            padding: const EdgeInsets.all(6),
                            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                            color: const Color(0xFFE88A9A),
                            onPressed: _controller.strokes.isNotEmpty ? _onClear : null,
                          )
                        else
                          // Mobilde Daha Fazla Menüsü (...)
                          PopupMenuButton<String>(
                            icon: const Icon(Icons.more_vert_rounded, size: 19),
                            tooltip: 'Daha Fazla',
                            padding: const EdgeInsets.all(6),
                            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            color: PokiColors.surfaceOf(context),
                            onSelected: (val) {
                              if (val == 'zoom_in') _zoomStep(1.18);
                              if (val == 'zoom_out') _zoomStep(0.85);
                              if (val == 'clear') _onClear();
                            },
                            itemBuilder: (ctx) => [
                              const PopupMenuItem(
                                value: 'zoom_in',
                                child: Row(
                                  children: [
                                    Icon(Icons.add_circle_outline_rounded, size: 18),
                                    SizedBox(width: 8),
                                    Text('Yakınlaş (+)'),
                                  ],
                                ),
                              ),
                              const PopupMenuItem(
                                value: 'zoom_out',
                                child: Row(
                                  children: [
                                    Icon(Icons.remove_circle_outline_rounded, size: 18),
                                    SizedBox(width: 8),
                                    Text('Uzaklaş (-)'),
                                  ],
                                ),
                              ),
                              const PopupMenuDivider(),
                              PopupMenuItem(
                                value: 'clear',
                                enabled: _controller.strokes.isNotEmpty,
                                child: Row(
                                  children: [
                                    const Icon(
                                      Icons.delete_outline_rounded,
                                      size: 18,
                                      color: Color(0xFFE88A9A),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      'Tuvali Temizle',
                                      style: TextStyle(
                                        color: _controller.strokes.isNotEmpty
                                            ? const Color(0xFFE88A9A)
                                            : Colors.grey,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // 3. Alt Cozy Hızlı Dock & Katlanabilir Çekmece
            Positioned(
              bottom: 14,
              left: 0,
              right: 0,
              child: Center(
                child: CollapsibleToolbar(
                  isExpanded: _isToolbarExpanded,
                  selectedTool: _controller.selectedTool,
                  selectedColor: _controller.selectedColor,
                  strokeWidth: _controller.strokeWidth,
                  opacity: _controller.opacity,
                  paperStyle: _controller.paperStyle,
                  onToggleExpanded: (val) {
                    setState(() => _isToolbarExpanded = val);
                  },
                  onToolSelected: (tool) {
                    _controller.setTool(tool);
                    setState(() {});
                  },
                  onColorSelected: (col) {
                    setState(() => _controller.selectedColor = col);
                  },
                  onWidthChanged: (w) {
                    setState(() => _controller.strokeWidth = w);
                  },
                  onOpacityChanged: (op) {
                    setState(() => _controller.opacity = op);
                  },
                  onPaperStyleChanged: (style) {
                    _controller.setPaperStyle(style);
                    if (widget.isCoop) {
                      _sync?.sendPaperStyle(style);
                    }
                    setState(() {});
                  },
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    ),
    ),
    );
  }

  Widget _buildConnectionPill(
    BuildContext context,
    CoopCanvasSync sync, {
    required bool isWide,
  }) {
    final partnerName =
        sync.partnerNickname ?? _resolvedPartnerNickname ?? 'Partner';
    final status = sync.status;
    final partnerHere = sync.partnerPresent;

    final Color dotColor;
    final String label;
    final bool canReconnect;

    switch (status) {
      case CanvasConnectionStatus.connected:
        canReconnect = false;
        if (partnerHere) {
          dotColor = const Color(0xFF34C77B);
          label = isWide ? '$partnerName • Canlı' : '$partnerName';
        } else {
          dotColor = const Color(0xFF8AB4B0);
          label = isWide ? '$partnerName bekleniyor' : 'Çevrimiçi';
        }
      case CanvasConnectionStatus.connecting:
        canReconnect = false;
        dotColor = const Color(0xFFF5B041);
        label = 'Bağlanıyor';
      case CanvasConnectionStatus.reconnecting:
        canReconnect = true;
        dotColor = const Color(0xFFE67E22);
        label = 'Yeniden...';
      case CanvasConnectionStatus.offline:
        canReconnect = true;
        dotColor = const Color(0xFFE74C3C);
        label = 'Koptu ↻';
    }

    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: dotColor.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: dotColor.withValues(alpha: 0.35), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
              boxShadow: status == CanvasConnectionStatus.connected && partnerHere
                  ? [BoxShadow(color: dotColor.withValues(alpha: 0.6), blurRadius: 5)]
                  : null,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: PokiColors.textOf(context).withValues(alpha: 0.85),
            ),
          ),
        ],
      ),
    );

    if (!canReconnect) return pill;
    return Tooltip(
      message: 'Yeniden bağlanmak için dokun',
      child: InkWell(
        onTap: () => sync.reconnectNow(),
        borderRadius: BorderRadius.circular(10),
        child: pill,
      ),
    );
  }
}
