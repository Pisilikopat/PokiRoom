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
  final ValueNotifier<Offset?> _localHoverWorldPos = ValueNotifier<Offset?>(null);
  late final Ticker _cursorTicker;

  CoopCanvasSync? _sync;
  Timer? _canvasHeartbeatTimer;
  String? _resolvedPartnerNickname;

  bool _isToolbarExpanded = false;
  bool _isDrawingGesture = false;
  bool _isMiddleClickPanning = false;
  Offset? _middlePanLastPos;
  bool _isSaving = false;
  bool _isFilling = false;

  // Sıfır gecikmeli tek parmak çizim + kazara noktasız 2 parmak zoom durumu
  final Map<int, Offset> _activePointers = <int, Offset>{};
  int? _drawingPointerId;
  Offset? _lastSinglePanScreen;
  bool _multiTouchSession = false;
  bool _pendingTouchCommit = false;
  Timer? _touchGraceTimer;
  int? _pendingTouchPointerId;
  Offset? _pendingTouchDownScreen;
  final List<Offset> _pendingTouchMovePoints = <Offset>[];
  bool _hasPinchBaseline = false;
  Offset _lastPinchFocal = Offset.zero;
  double _lastPinchSpan = 0.0;
  double _pinchInitialSpan = 0.0;
  bool _isPinchZoomActive = false;

  bool _lastCanUndo = false;
  bool _lastCanRedo = false;
  bool _lastHasStrokes = false;
  CanvasPaperStyle _lastPaperStyle = CanvasPaperStyle.dots;
  CanvasPaperPreset _lastPaperPreset = CanvasPaperPreset.portrait;

  double get paperWidth => _controller.paperWidth;
  double get paperHeight => _controller.paperHeight;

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
    final paperPreset = _controller.paperPreset;
    final presetChanged = paperPreset != _lastPaperPreset;

    if (canUndo != _lastCanUndo ||
        canRedo != _lastCanRedo ||
        hasStrokes != _lastHasStrokes ||
        paperStyle != _lastPaperStyle ||
        presetChanged) {
      _lastCanUndo = canUndo;
      _lastCanRedo = canRedo;
      _lastHasStrokes = hasStrokes;
      _lastPaperStyle = paperStyle;
      _lastPaperPreset = paperPreset;
      if (mounted) {
        setState(() {});
        if (presetChanged) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _fitCanvasToScreen();
          });
        }
      }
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
    _touchGraceTimer?.cancel();
    _cursorTicker.dispose();
    _smoothedCursorPos.dispose();
    _localHoverWorldPos.dispose();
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

  void _clearPendingTouch() {
    _touchGraceTimer?.cancel();
    _touchGraceTimer = null;
    _pendingTouchCommit = false;
    _pendingTouchPointerId = null;
    _pendingTouchDownScreen = null;
    _pendingTouchMovePoints.clear();
  }

  void _cancelLocalStrokeAndSync() {
    _isDrawingGesture = false;
    _drawingPointerId = null;
    _lastSinglePanScreen = null;
    final cancelled = _controller.cancelCurrentStroke();
    if (cancelled != null && widget.isCoop) {
      _sync?.sendStrokeCancel(cancelled.id);
    }
  }

  // --- Dokunma & Çizim & Zoom Olayları (Sıfır Gecikmeli Ham Pointer Akışı) ---

  void _resetPinchBaseline() {
    if (_activePointers.length < 2) {
      _hasPinchBaseline = false;
      return;
    }
    final pts = _activePointers.values.take(2).toList(growable: false);
    _lastPinchFocal = (pts[0] + pts[1]) * 0.5;
    _lastPinchSpan = (pts[0] - pts[1]).distance;
    _pinchInitialSpan = _lastPinchSpan;
    _isPinchZoomActive = false;
    _hasPinchBaseline = true;
  }

  void _flushPendingTouchCommit() {
    if (!_pendingTouchCommit || _multiTouchSession) return;
    final pointerId = _pendingTouchPointerId;
    final downScreen = _pendingTouchDownScreen;
    final queuedMoves = List<Offset>.from(_pendingTouchMovePoints);
    _clearPendingTouch();
    if (pointerId == null || downScreen == null) return;

    _commitSinglePointerDown(pointerId, downScreen);
    for (final pos in queuedMoves) {
      _handleSinglePointerMove(pointerId, pos);
    }
  }

  void _commitSinglePointerDown(int pointerId, Offset screenPos) {
    if (_controller.selectedTool == DrawingTool.hand) {
      _drawingPointerId = pointerId;
      _lastSinglePanScreen = screenPos;
      return;
    }

    final worldPoint = _controller.toWorld(screenPos);

    // Çizgi Silgisi Modu: Dokunulan çizgiyi tamamen sil + çekmeceyi kapat
    if (_controller.selectedTool == DrawingTool.strokeEraser) {
      if (_isToolbarExpanded) {
        setState(() => _isToolbarExpanded = false);
      }
      _drawingPointerId = pointerId;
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

    // Boya Kovası (Bucket Tool): Çekmeceyi kapat ve piksel hassas konturla doldur
    if (_controller.selectedTool == DrawingTool.bucket) {
      if (_isToolbarExpanded) {
        setState(() => _isToolbarExpanded = false);
      }
      unawaited(_handleBucketFill(worldPoint));
      return;
    }

    // Normal Çizim Araçları (0px / 0ms yanıt!)
    if (_isToolbarExpanded) {
      setState(() => _isToolbarExpanded = false);
    }
    _drawingPointerId = pointerId;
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

  Future<void> _handleBucketFill(Offset worldPoint) async {
    if (_isFilling || !mounted) return;
    final pw = paperWidth;
    final ph = paperHeight;
    if (worldPoint.dx < 0 ||
        worldPoint.dx > pw ||
        worldPoint.dy < 0 ||
        worldPoint.dy > ph) {
      return;
    }

    if (_controller.strokes.isEmpty) {
      final fullStroke = _controller.fillFullPaper(
        paperWidth: pw,
        paperHeight: ph,
      );
      HapticFeedback.lightImpact();
      if (widget.isCoop) {
        _sync?.sendOneShotStroke(fullStroke);
      }
      return;
    }

    _isFilling = true;
    final startRev = _controller.strokesRevision;
    final strokeSnapshot = List<DrawingStroke>.from(_controller.strokes);
    try {
      final raster = await PokiCanvasPainter.rasterizeInkRgba(
        strokes: strokeSnapshot,
        paperWidth: pw,
        paperHeight: ph,
      );
      if (!mounted) return;
      if (_controller.strokesRevision != startRev ||
          _controller.paperWidth != pw ||
          _controller.paperHeight != ph) {
        return;
      }

      final fillStroke = raster != null
          ? _controller.fillFromRgba(
              worldPoint: worldPoint,
              rgba: raster.rgba,
              gridW: raster.width,
              gridH: raster.height,
              paperWidth: pw,
              paperHeight: ph,
            )
          : _controller.fillAt(
              worldPoint: worldPoint,
              paperWidth: pw,
              paperHeight: ph,
            );

      if (fillStroke != null) {
        HapticFeedback.lightImpact();
        if (widget.isCoop) {
          _sync?.sendOneShotStroke(fillStroke);
        }
      }
    } catch (e) {
      debugPrint('[PokiCanvas] Bucket fill fallback: $e');
      if (!mounted) return;
      final fallback = _controller.fillAt(
        worldPoint: worldPoint,
        paperWidth: pw,
        paperHeight: ph,
      );
      if (fallback != null) {
        HapticFeedback.lightImpact();
        if (widget.isCoop) {
          _sync?.sendOneShotStroke(fallback);
        }
      }
    } finally {
      _isFilling = false;
    }
  }

  void _handleSinglePointerMove(int pointerId, Offset screenPos) {
    if (_drawingPointerId != pointerId) return;

    if (_controller.selectedTool == DrawingTool.hand) {
      if (_lastSinglePanScreen != null) {
        final delta = screenPos - _lastSinglePanScreen!;
        _lastSinglePanScreen = screenPos;

        final matrix = _controller.transformController.value.clone();
        matrix.storage[12] += delta.dx;
        matrix.storage[13] += delta.dy;
        _setClampedTransform(matrix, MediaQuery.of(context).size);
      }
      return;
    }

    if (_controller.selectedTool == DrawingTool.strokeEraser) {
      _deleteStrokeAtWorld(_controller.toWorld(screenPos));
      return;
    }

    if (!_isDrawingGesture) return;

    final worldPoint = _controller.toWorld(screenPos);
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

  void _onPointerDown(PointerDownEvent event) {
    // Bilgisayarda mouse orta tuşu ile kaydırma
    if ((event.buttons & kMiddleMouseButton) != 0) {
      _isMiddleClickPanning = true;
      _middlePanLastPos = event.localPosition;
      _clearPendingTouch();
      _cancelLocalStrokeAndSync();
      setState(() {});
      return;
    }

    // Masaüstü sağ tıklamayı çizim olarak algılama
    if (event.kind == PointerDeviceKind.mouse &&
        (event.buttons & kPrimaryMouseButton) == 0) {
      return;
    }

    if (event.kind == PointerDeviceKind.touch) {
      _localHoverWorldPos.value = null;
    } else if (event.kind == PointerDeviceKind.mouse) {
      _localHoverWorldPos.value = _controller.toWorld(event.localPosition);
    }

    _activePointers[event.pointer] = event.localPosition;

    if (_activePointers.length >= 2 || _multiTouchSession) {
      _multiTouchSession = true;
      _clearPendingTouch();
      _cancelLocalStrokeAndSync();
      _resetPinchBaseline();
      return;
    }

    if (_controller.selectedTool == DrawingTool.hand) {
      _commitSinglePointerDown(event.pointer, event.localPosition);
      return;
    }

    // Touch'ta 2. parmak pinch kararını yakalamak için kısa (55ms / 8px) tampon
    // Mouse & Stylus doğrudan 0ms başlar!
    if (event.kind == PointerDeviceKind.touch) {
      _clearPendingTouch();
      _pendingTouchCommit = true;
      _pendingTouchPointerId = event.pointer;
      _pendingTouchDownScreen = event.localPosition;
      _touchGraceTimer = Timer(const Duration(milliseconds: 55), () {
        if (mounted) _flushPendingTouchCommit();
      });
    } else {
      _commitSinglePointerDown(event.pointer, event.localPosition);
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_isMiddleClickPanning && _middlePanLastPos != null) {
      final delta = event.localPosition - _middlePanLastPos!;
      _middlePanLastPos = event.localPosition;

      final matrix = _controller.transformController.value.clone();
      matrix.storage[12] += delta.dx;
      matrix.storage[13] += delta.dy;
      _setClampedTransform(matrix, MediaQuery.of(context).size);
      return;
    }

    if (event.kind == PointerDeviceKind.mouse) {
      _localHoverWorldPos.value = _controller.toWorld(event.localPosition);
    }

    if (!_activePointers.containsKey(event.pointer)) return;
    _activePointers[event.pointer] = event.localPosition;

    if (_multiTouchSession) {
      if (_activePointers.length < 2) return;
      if (!_hasPinchBaseline) {
        _resetPinchBaseline();
        return;
      }

      final pts = _activePointers.values.take(2).toList(growable: false);
      final focal = (pts[0] + pts[1]) * 0.5;
      final span = (pts[0] - pts[1]).distance;
      final delta = focal - _lastPinchFocal;
      _lastPinchFocal = focal;

      if (!_isPinchZoomActive && _pinchInitialSpan > 12.0) {
        if ((span - _pinchInitialSpan).abs() > 14.0 ||
            ((span / _pinchInitialSpan) - 1.0).abs() > 0.06) {
          _isPinchZoomActive = true;
        }
      }

      double scaleFactor = 1.0;
      if (_isPinchZoomActive && _lastPinchSpan > 12.0 && span > 12.0) {
        final rawRatio = span / _lastPinchSpan;
        if ((rawRatio - 1.0).abs() >= 0.003) {
          scaleFactor = (1.0 + (rawRatio - 1.0) * 0.85).clamp(0.5, 2.0);
        }
      }
      _lastPinchSpan = span;

      final matrix = _controller.transformController.value.clone();
      final currentScale = matrix.storage[0];
      final targetScale = (currentScale * scaleFactor).clamp(0.20, 5.0);
      final effectiveFactor = targetScale / currentScale;

      final oldTx = matrix.storage[12];
      final oldTy = matrix.storage[13];

      matrix.storage[0] = targetScale;
      matrix.storage[5] = targetScale;
      matrix.storage[12] =
          focal.dx * (1.0 - effectiveFactor) + effectiveFactor * oldTx + delta.dx;
      matrix.storage[13] =
          focal.dy * (1.0 - effectiveFactor) + effectiveFactor * oldTy + delta.dy;

      _setClampedTransform(matrix, MediaQuery.of(context).size);
      return;
    }

    if (_pendingTouchCommit && event.pointer == _pendingTouchPointerId) {
      _pendingTouchMovePoints.add(event.localPosition);
      if ((event.localPosition - _pendingTouchDownScreen!).distance >= 8.0) {
        _flushPendingTouchCommit();
      }
      return;
    }

    _handleSinglePointerMove(event.pointer, event.localPosition);
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_isMiddleClickPanning) {
      _isMiddleClickPanning = false;
      _middlePanLastPos = null;
      setState(() {});
    }

    // Hızlı tek dokunuş (0px / <55ms tap): parmak kalkarken noktayı veya kovayı hemen işle
    if (_pendingTouchCommit &&
        !_multiTouchSession &&
        event.pointer == _pendingTouchPointerId) {
      _flushPendingTouchCommit();
    }

    _activePointers.remove(event.pointer);

    if (_multiTouchSession) {
      if (_activePointers.isEmpty) {
        _multiTouchSession = false;
        _hasPinchBaseline = false;
        _isPinchZoomActive = false;
      } else {
        // Kalan parmağın çizgi veya sıçrama yapmasını engelle
        _hasPinchBaseline = false;
      }
      if (widget.isCoop && _activePointers.isEmpty) {
        _sync?.sendCursorHide();
      }
      return;
    }

    if (_drawingPointerId == event.pointer) {
      _drawingPointerId = null;
      _lastSinglePanScreen = null;
      if (_isDrawingGesture) {
        _isDrawingGesture = false;
        final finished = _controller.endStroke();
        if (finished != null && widget.isCoop) {
          _sync?.sendStrokeEnd(finished);
        }
      }
    }

    if (widget.isCoop && _activePointers.isEmpty) {
      _sync?.sendCursorHide();
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (_isMiddleClickPanning) {
      _isMiddleClickPanning = false;
      _middlePanLastPos = null;
      setState(() {});
    }

    _activePointers.remove(event.pointer);
    if (event.pointer == _pendingTouchPointerId) {
      _clearPendingTouch();
    }
    if (event.pointer == _drawingPointerId) {
      _cancelLocalStrokeAndSync();
    }

    if (_activePointers.isEmpty) {
      _multiTouchSession = false;
      _hasPinchBaseline = false;
      _isPinchZoomActive = false;
      if (widget.isCoop) {
        _sync?.sendCursorHide();
      }
    } else {
      _hasPinchBaseline = false;
    }
  }

  void _onPointerSignal(PointerSignalEvent pointerSignal) {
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

  void _syncMutation(CanvasHistoryMutation mutation) {
    if (!widget.isCoop) return;
    if (mutation.addedToCanvas) {
      _sync?.sendRedo(mutation.stroke);
    } else {
      _sync?.sendUndo(mutation.stroke.id);
    }
  }

  void _onUndo() {
    final mutation = _controller.undo();
    if (mutation != null) {
      _syncMutation(mutation);
    }
  }

  void _onRedo() {
    final mutation = _controller.redo();
    if (mutation != null) {
      _syncMutation(mutation);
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
                subtitle: Text(
                  'Tam çözünürlüklü PNG (${paperWidth.round()}×${paperHeight.round()})',
                ),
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
            // 1. Bilgisayar Mouse + Sıfır Gecikmeli Dokunmatik İnteraktif Çizim Alanı
            Positioned.fill(
              child: MouseRegion(
                cursor: _isMiddleClickPanning
                    ? SystemMouseCursors.grabbing
                    : (_controller.selectedTool == DrawingTool.hand
                        ? SystemMouseCursors.grab
                        : SystemMouseCursors.precise),
                onHover: (event) {
                  if (_isMiddleClickPanning) return;
                  if (event.kind == PointerDeviceKind.mouse) {
                    _localHoverWorldPos.value =
                        _controller.toWorld(event.localPosition);
                  }
                  if (widget.isCoop) {
                    _sync?.throttleCursor(
                      _controller.toWorld(event.localPosition),
                    );
                  }
                },
                onExit: (_) {
                  _localHoverWorldPos.value = null;
                  if (widget.isCoop) {
                    _sync?.sendCursorHide();
                  }
                },
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _onPointerDown,
                  onPointerMove: _onPointerMove,
                  onPointerUp: _onPointerUp,
                  onPointerCancel: _onPointerCancel,
                  onPointerSignal: _onPointerSignal,
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: PokiCanvasPainter(
                        controller: _controller,
                        cache: _renderCache,
                        paperWidth: paperWidth,
                        paperHeight: paperHeight,
                        smoothedCursorPos: _smoothedCursorPos,
                        hoverWorldPos: _localHoverWorldPos,
                      ),
                      size: Size.infinite,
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
                  paperPreset: _controller.paperPreset,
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
                    _controller.setPaperStyle(style, adjustContrastColor: true);
                    if (widget.isCoop) {
                      _sync?.sendPaperStyle(style);
                    }
                    setState(() {});
                  },
                  onPaperPresetChanged: (preset) {
                    if (_controller.paperPreset == preset) return;
                    _controller.setPaperPreset(preset);
                    if (widget.isCoop) {
                      _sync?.sendPaperPreset(preset);
                    }
                    setState(() {});
                  },
                ),
              ),
            ),

            // 4. Sağ Üst İnce Yakınlaştırma (%) Göstergesi (Dokununca Ekrana Sığdırır)
            Positioned(
              top: 58,
              right: 14,
              child: _buildZoomBadge(context),
            ),
          ],
        ),
      ),
      ),
    ),
    ),
    );
  }

  Widget _buildZoomBadge(BuildContext context) {
    final surface = PokiColors.surfaceOf(context);
    final text = PokiColors.textOf(context);
    return ValueListenableBuilder<Matrix4>(
      valueListenable: _controller.transformController,
      builder: (context, matrix, _) {
        final pct = (matrix.storage[0] * 100).round();
        return Tooltip(
          message: 'Yakınlaştırma (Ekrana sığdırmak için dokun)',
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: _fitCanvasToScreen,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                decoration: BoxDecoration(
                  color: surface.withValues(alpha: 0.84),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: text.withValues(alpha: 0.10),
                    width: 1,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.zoom_in_rounded,
                      size: 12,
                      color: text.withValues(alpha: 0.55),
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '%$pct',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: text.withValues(alpha: 0.72),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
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
