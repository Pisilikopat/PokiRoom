import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poki_room/features/canvas/logic/canvas_controller.dart';
import 'package:poki_room/features/canvas/models/drawing_stroke.dart';
import 'package:poki_room/features/canvas/widgets/collapsible_toolbar.dart';
import 'package:poki_room/features/canvas/widgets/poki_canvas_painter.dart';
import 'package:poki_room/features/workshop/doodle_controller.dart';
import 'package:poki_room/features/workshop/widgets/doodle_toolbar.dart';
import 'package:poki_room/shared/widgets/poki_color_picker.dart';

void main() {
  group('DrawingStroke & DrawingPoint', () {
    test('compact flat points roundtrip and legacy map compatibility', () {
      final stroke = DrawingStroke(
        id: 'u1_100_1',
        authorId: 'u1',
        authorNickname: 'Arda',
        tool: DrawingTool.pen,
        color: const Color(0xFFE88A9A),
        strokeWidth: 4.5,
        opacity: 0.85,
        createdAtMs: 1000,
        points: const [
          DrawingPoint(x: 10.14, y: 20.26),
          DrawingPoint(x: 35.89, y: 42.11),
        ],
      );

      final compactMap = stroke.toMap(compact: true);
      expect(compactMap['points'], isA<List<double>>());

      final decoded = DrawingStroke.fromMap(compactMap);
      expect(decoded.id, 'u1_100_1');
      expect(decoded.createdAtMs, 1000);
      expect(decoded.points.length, 2);
      expect(decoded.points.first.x, 10.1);
      expect(decoded.points.first.y, 20.3);

      // Değişken basınç içeren çizgiler {'pts': [...], 'p': [...]} paketine sıkışmalı
      final variableStroke = DrawingStroke(
        id: 'u1_101_2',
        authorId: 'u1',
        authorNickname: 'Arda',
        tool: DrawingTool.brush,
        color: const Color(0xFF95B8D1),
        strokeWidth: 8.0,
        opacity: 1.0,
        createdAtMs: 1001,
        points: const [
          DrawingPoint(x: 10.0, y: 20.0, pressure: 0.65),
          DrawingPoint(x: 30.0, y: 40.0, pressure: 1.08),
        ],
      );
      final packedMap = variableStroke.toMap(compact: true);
      expect(packedMap['points'], isA<Map>());
      final packedDecoded = DrawingStroke.fromMap(packedMap);
      expect(packedDecoded.points.length, 2);
      expect(packedDecoded.points[0].pressure, 0.65);
      expect(packedDecoded.points[1].pressure, 1.08);

      // Eski map formatını da sorunsuz çözebilmeli
      final legacyDecoded = DrawingStroke.fromMap({
        'id': 'legacy_1',
        'authorId': 'u2',
        'tool': 'brush',
        'color': 0xFFE88A9A,
        'strokeWidth': 6.0,
        'opacity': 1.0,
        'points': [
          {'x': 5.0, 'y': 10.0, 'p': 0.5},
        ],
      });
      expect(legacyDecoded.points.length, 1);
      expect(legacyDecoded.points.first.pressure, 0.5);
    });

    test('deterministic z-order comparison sorts by timestamp then id', () {
      final a = DrawingStroke(
        id: 'b_2',
        authorId: 'u2',
        authorNickname: 'Yuna',
        tool: DrawingTool.pen,
        color: Colors.pink,
        strokeWidth: 3,
        opacity: 1,
        createdAtMs: 200,
      );
      final b = DrawingStroke(
        id: 'a_1',
        authorId: 'u1',
        authorNickname: 'Arda',
        tool: DrawingTool.pen,
        color: Colors.blue,
        strokeWidth: 3,
        opacity: 1,
        createdAtMs: 100,
      );
      final c = DrawingStroke(
        id: 'a_0',
        authorId: 'u1',
        authorNickname: 'Arda',
        tool: DrawingTool.pen,
        color: Colors.green,
        strokeWidth: 3,
        opacity: 1,
        createdAtMs: 100,
      );

      final list = [a, b, c]..sort(DrawingStroke.compareOrder);
      expect(list.map((s) => s.id).toList(), ['a_0', 'a_1', 'b_2']);
    });
  });

  group('CanvasController Step 1 & 2 behavior', () {
    test('cancelCurrentStroke returns active stroke without adding to strokes', () {
      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
        isCoop: true,
      );
      addTearDown(controller.dispose);

      controller.startStroke(const Offset(50, 50));
      expect(controller.currentStroke, isNotNull);

      final cancelled = controller.cancelCurrentStroke();
      expect(cancelled, isNotNull);
      expect(controller.currentStroke, isNull);
      expect(controller.strokes, isEmpty);
    });

    test('mergeRemoteSync preserves local strokes and applies deletedIds cleanly', () {
      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
        isCoop: true,
      );
      addTearDown(controller.dispose);

      // Yerelde kendi çizgisini tamamla
      controller.startStroke(const Offset(10, 10));
      controller.appendPoint(const Offset(30, 30));
      final localStroke = controller.endStroke()!;

      final remoteEarly = DrawingStroke(
        id: 'u2_early',
        authorId: 'u2',
        authorNickname: 'Yuna',
        tool: DrawingTool.brush,
        color: Colors.pink,
        strokeWidth: 5,
        opacity: 1,
        createdAtMs: localStroke.createdAtMs - 500,
        points: const [DrawingPoint(x: 5, y: 5), DrawingPoint(x: 15, y: 15)],
      );

      final remoteToDelete = DrawingStroke(
        id: 'u2_old_deleted',
        authorId: 'u2',
        authorNickname: 'Yuna',
        tool: DrawingTool.pen,
        color: Colors.black,
        strokeWidth: 3,
        opacity: 1,
        createdAtMs: 1,
        points: const [DrawingPoint(x: 1, y: 1)],
      );

      controller.applyRemoteStroke(remoteToDelete);
      expect(controller.strokes.length, 2);

      // Reconnect sonrası gelen merge yerel çizgiyi silmemeli, deletedId'yi çıkarmalı
      controller.mergeRemoteSync(
        strokes: [remoteEarly],
        deletedIds: {'u2_old_deleted'},
        remotePaperStyle: CanvasPaperStyle.grid,
      );

      expect(controller.paperStyle, CanvasPaperStyle.grid);
      expect(controller.strokes.map((s) => s.id).toList(), [
        'u2_early',
        localStroke.id,
      ]);
    });

    test('undo and redo maintain deterministic stroke ordering and bump strokesRevision', () {
      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
        isCoop: true,
      );
      addTearDown(controller.dispose);

      final rev0 = controller.strokesRevision;
      controller.startStroke(const Offset(10, 10));
      final s1 = controller.endStroke()!;
      expect(controller.strokesRevision, greaterThan(rev0));

      final sPartner = DrawingStroke(
        id: 'u2_mid',
        authorId: 'u2',
        authorNickname: 'Yuna',
        tool: DrawingTool.pen,
        color: Colors.blue,
        strokeWidth: 4,
        opacity: 1,
        createdAtMs: s1.createdAtMs + 50,
        points: const [DrawingPoint(x: 40, y: 40)],
      );
      controller.onPartnerStrokeEnd(sPartner);

      final undone = controller.undo();
      expect(undone?.addedToCanvas, isFalse);
      expect(undone?.stroke.id, s1.id);
      expect(controller.strokes.map((s) => s.id).toList(), ['u2_mid']);

      final redone = controller.redo();
      expect(redone?.addedToCanvas, isTrue);
      expect(redone?.stroke.id, s1.id);
      expect(controller.strokes.map((s) => s.id).toList(), [s1.id, 'u2_mid']);
    });

    test('onPartnerStrokeCancel clears both active and raced strokes', () {
      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
        isCoop: true,
      );
      addTearDown(controller.dispose);

      final s = DrawingStroke(
        id: 'u2_ghost',
        authorId: 'u2',
        authorNickname: 'Yuna',
        tool: DrawingTool.pen,
        color: Colors.red,
        strokeWidth: 4,
        opacity: 1,
        createdAtMs: 500,
        points: const [DrawingPoint(x: 10, y: 10)],
      );
      controller.onPartnerStrokeStart(s);
      expect(controller.partnerActiveStrokes.containsKey('u2'), isTrue);

      controller.onPartnerStrokeCancel('u2_ghost');
      expect(controller.partnerActiveStrokes, isEmpty);
    });

    test('isNearPaper rejects off-paper touches and fillAt respects eraser openings', () {
      expect(CanvasController.isNearPaper(const Offset(100, 100)), isTrue);
      expect(CanvasController.isNearPaper(const Offset(-100, 100)), isFalse);
      expect(CanvasController.isNearPaper(const Offset(2000, 500)), isFalse);

      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
      );
      addTearDown(controller.dispose);

      // Kapalı bir dikdörtgen çiz (100,100) -> (400,400)
      controller.selectedTool = DrawingTool.pen;
      controller.strokeWidth = 10.0;
      controller.startStroke(const Offset(100, 100));
      controller.appendPoint(const Offset(400, 100));
      controller.appendPoint(const Offset(400, 400));
      controller.appendPoint(const Offset(100, 400));
      controller.appendPoint(const Offset(100, 100));
      controller.endStroke();

      // Kapalı kutu içinde kova dolmalı ve dışarı taşmamalı (sol üst köşe boş kalmalı)
      controller.selectedTool = DrawingTool.bucket;
      final insideFill = controller.fillAt(
        worldPoint: const Offset(250, 250),
        paperWidth: 600,
        paperHeight: 800,
      );
      expect(insideFill, isNotNull);
      // En üst satır (y=0) kapalı kutunun dışında olduğu için dolgu içinde yer almamalı
      expect(insideFill!.points.any((p) => p.y < 10.0), isFalse);

      // Dolguyu geri al, sonra duvarı Alan Silgisiyle aç
      controller.undo();
      controller.selectedTool = DrawingTool.eraser;
      controller.strokeWidth = 20.0;
      controller.startStroke(const Offset(250, 80));
      controller.appendPoint(const Offset(250, 130));
      controller.endStroke();

      // Şimdi kova o delikten dışarı taşabilmeli (y < 10.0 noktalarına ulaşmalı)
      controller.selectedTool = DrawingTool.bucket;
      final spilledFill = controller.fillAt(
        worldPoint: const Offset(250, 250),
        paperWidth: 600,
        paperHeight: 800,
      );
      expect(spilledFill, isNotNull);
      expect(spilledFill!.points.any((p) => p.y < 10.0), isTrue);
    });
  });

  group('PokiCanvasPainter & PNG Export Step 2 smoke test', () {
    testWidgets('paints all paper styles and tools cleanly via CanvasRenderCache', (tester) async {
      final controller = CanvasController(myId: 'u1', myNickname: 'Arda');
      final cache = CanvasRenderCache();
      addTearDown(() {
        cache.dispose();
        controller.dispose();
      });

      for (final tool in [
        DrawingTool.pen,
        DrawingTool.brush,
        DrawingTool.highlighter,
        DrawingTool.pawStamp,
        DrawingTool.heartStamp,
        DrawingTool.eraser,
      ]) {
        controller.setTool(tool);
        controller.startStroke(const Offset(100, 100));
        controller.appendPoint(const Offset(220, 180));
        controller.appendPoint(const Offset(340, 260));
        controller.endStroke();
      }
      controller.onPartnerCursor(
        const Offset(300, 300),
        'Yuna',
        const Color(0xFFE88A9A),
      );

      for (final style in CanvasPaperStyle.values) {
        controller.setPaperStyle(style);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CustomPaint(
                painter: PokiCanvasPainter(
                  controller: controller,
                  cache: cache,
                  paperWidth: 600,
                  paperHeight: 800,
                ),
                size: const Size(400, 600),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
      }

      // 2.5 sn hareketsizlik sonrasında partner imleci otomatik gizlenmeli
      await tester.pump(const Duration(seconds: 3));
      expect(controller.partnerCursor, isNull);
    });

    test('renderToPngBytes outputs valid PNG bytes', () async {
      final controller = CanvasController(myId: 'u1', myNickname: 'Arda');
      addTearDown(controller.dispose);

      controller.setTool(DrawingTool.brush);
      controller.startStroke(const Offset(40, 40));
      controller.appendPoint(const Offset(120, 140));
      controller.endStroke();

      final pngBytes = await PokiCanvasPainter.renderToPngBytes(
        strokes: controller.strokes,
        paperStyle: CanvasPaperStyle.night,
        paperWidth: 200,
        paperHeight: 200,
        scale: 0.5,
      );

      expect(pngBytes, isNotNull);
      expect(pngBytes!.length, greaterThan(20));
      // PNG magic header: 0x89 0x50 0x4E 0x47
      expect(pngBytes.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
    });
  });

  group('CollapsibleToolbar Step 3 UI test', () {
    testWidgets('renders collapsed quick dock and expanded drawer with zero overflow on narrow screens', (tester) async {
      DrawingTool selectedTool = DrawingTool.pen;
      Color selectedColor = CollapsibleToolbar.palette.first;
      double strokeWidth = 4.0;
      double opacity = 1.0;
      CanvasPaperStyle paperStyle = CanvasPaperStyle.dots;
      CanvasPaperPreset paperPreset = CanvasPaperPreset.portrait;
      bool expanded = false;

      Widget buildHarness(StateSetter setState) {
        return MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 340,
                height: 640,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: CollapsibleToolbar(
                    isExpanded: expanded,
                    selectedTool: selectedTool,
                    selectedColor: selectedColor,
                    strokeWidth: strokeWidth,
                    opacity: opacity,
                    paperStyle: paperStyle,
                    paperPreset: paperPreset,
                    onToggleExpanded: (v) => setState(() => expanded = v),
                    onToolSelected: (t) => setState(() => selectedTool = t),
                    onColorSelected: (c) => setState(() => selectedColor = c),
                    onWidthChanged: (w) => setState(() => strokeWidth = w),
                    onOpacityChanged: (o) => setState(() => opacity = o),
                    onPaperStyleChanged: (p) => setState(() => paperStyle = p),
                    onPaperPresetChanged: (pr) =>
                        setState(() => paperPreset = pr),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(StatefulBuilder(builder: (_, setState) => buildHarness(setState)));
      expect(tester.takeException(), isNull);

      // Tek dokunuşla Silgi'ye geç (quick dock)
      await tester.tap(find.byTooltip('Alan Sil'));
      await tester.pumpAndSettle();
      expect(selectedTool, DrawingTool.eraser);

      // Tek dokunuşla Kalem'e geri dön
      await tester.tap(find.byTooltip('Kalem'));
      await tester.pumpAndSettle();
      expect(selectedTool, DrawingTool.pen);

      // Çekmeceyi aç ve Gece kağıt stili + Yatay boyut seç
      await tester.tap(find.text('4px'));
      await tester.pumpAndSettle();
      expect(expanded, isTrue);

      await tester.tap(find.textContaining('Gece'));
      await tester.pumpAndSettle();
      expect(paperStyle, CanvasPaperStyle.night);

      await tester.tap(find.text('Yatay'));
      await tester.pumpAndSettle();
      expect(paperPreset, CanvasPaperPreset.landscape);
      expect(tester.takeException(), isNull);
    });
  });

  group('Step 4 features & regression guards', () {
    test('deleteStrokeAt is unified with undo and redo history', () {
      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
        isCoop: true,
      );
      addTearDown(controller.dispose);

      controller.startStroke(const Offset(100, 100));
      controller.appendPoint(const Offset(220, 220));
      final drawn = controller.endStroke()!;
      expect(controller.strokes.length, 1);

      final deleted = controller.deleteStrokeAt(const Offset(150, 150));
      expect(deleted?.id, drawn.id);
      expect(controller.strokes, isEmpty);
      expect(controller.canUndo, isTrue);

      // Silinen çizgiyi Geri Al ile geri getir
      final undoneDelete = controller.undo();
      expect(undoneDelete?.addedToCanvas, isTrue);
      expect(undoneDelete?.stroke.id, drawn.id);
      expect(controller.strokes.map((s) => s.id).toList(), [drawn.id]);

      // İleri Al ile tekrar sil
      final redoneDelete = controller.redo();
      expect(redoneDelete?.addedToCanvas, isFalse);
      expect(redoneDelete?.stroke.id, drawn.id);
      expect(controller.strokes, isEmpty);
    });

    test('mergeRemoteSync respects clearedBeforeMs and remotePaperPreset', () {
      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
        isCoop: true,
      );
      addTearDown(controller.dispose);

      final preClear = DrawingStroke(
        id: 'u1_old',
        authorId: 'u1',
        authorNickname: 'Arda',
        tool: DrawingTool.pen,
        color: Colors.black,
        strokeWidth: 4,
        opacity: 1,
        createdAtMs: 1000,
        points: const [DrawingPoint(x: 20, y: 20)],
      );
      final postClear = DrawingStroke(
        id: 'u2_new',
        authorId: 'u2',
        authorNickname: 'Yuna',
        tool: DrawingTool.pen,
        color: Colors.pink,
        strokeWidth: 4,
        opacity: 1,
        createdAtMs: 3000,
        points: const [DrawingPoint(x: 60, y: 60)],
      );

      controller.onPartnerStrokeEnd(preClear);
      controller.mergeRemoteSync(
        strokes: [postClear],
        remotePaperPreset: CanvasPaperPreset.square,
        clearedBeforeMs: 2000,
      );

      expect(controller.paperPreset, CanvasPaperPreset.square);
      expect(controller.paperWidth, 2000.0);
      expect(controller.paperHeight, 2000.0);
      expect(controller.strokes.map((s) => s.id).toList(), ['u2_new']);
    });

    test('setPaperStyle with adjustContrastColor toggles dark and light ink automatically', () {
      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
      );
      addTearDown(controller.dispose);

      controller.selectedColor = const Color(0xFF2D2725);
      controller.setPaperStyle(
        CanvasPaperStyle.night,
        adjustContrastColor: true,
      );
      expect(controller.selectedColor, const Color(0xFFFFFDF9));

      controller.setPaperStyle(
        CanvasPaperStyle.dots,
        adjustContrastColor: true,
      );
      expect(controller.selectedColor, const Color(0xFF2D2725));
    });

    test('CanvasPaperPreset adapts bounds dynamically across orientations', () {
      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
      );
      addTearDown(controller.dispose);

      expect(
        CanvasController.isNearPaper(
          const Offset(2100, 500),
          paperWidth: controller.paperWidth,
          paperHeight: controller.paperHeight,
        ),
        isFalse,
      );

      controller.setPaperPreset(CanvasPaperPreset.landscape);
      expect(controller.paperWidth, 2400.0);
      expect(controller.paperHeight, 1800.0);
      expect(
        CanvasController.isNearPaper(
          const Offset(2100, 500),
          paperWidth: controller.paperWidth,
          paperHeight: controller.paperHeight,
        ),
        isTrue,
      );

      final fillStroke = controller.fillAt(
        worldPoint: const Offset(2100, 500),
      );
      expect(fillStroke, isNotNull);
    });
  });

  group('PokiColorPicker & all-palette integration', () {
    setUp(() {
      PokiColorPickerHistory.clear();
    });

    test('PokiColorPickerHistory records unique custom colors and merges presets', () {
      const preset = Color(0xFFE88A9A);
      const custom1 = Color(0xFF12AB34);
      const custom2 = Color(0xFFFE9810);

      PokiColorPickerHistory.record(preset, excludePresets: [preset]);
      expect(PokiColorPickerHistory.colors, isEmpty);

      PokiColorPickerHistory.record(custom1, excludePresets: [preset]);
      PokiColorPickerHistory.record(custom2, excludePresets: [preset]);
      PokiColorPickerHistory.record(custom1, excludePresets: [preset]);

      expect(PokiColorPickerHistory.colors, [custom1, custom2]);

      final merged = PokiColorPickerHistory.mergedPalette(
        presets: const [preset],
        activeColor: const Color(0xFF556677),
      );
      expect(
        merged,
        [const Color(0xFF556677), custom1, custom2, preset],
      );
    });

    testWidgets('CollapsibleToolbar opens full-spectrum picker and selects custom hex color', (tester) async {
      Color selectedColor = CollapsibleToolbar.palette.first;
      bool expanded = true;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, setState) => Align(
                alignment: Alignment.bottomCenter,
                child: CollapsibleToolbar(
                  isExpanded: expanded,
                  selectedTool: DrawingTool.pen,
                  selectedColor: selectedColor,
                  strokeWidth: 4,
                  opacity: 1,
                  paperStyle: CanvasPaperStyle.dots,
                  onToggleExpanded: (v) => setState(() => expanded = v),
                  onToolSelected: (_) {},
                  onColorSelected: (c) => setState(() => selectedColor = c),
                  onWidthChanged: (_) {},
                  onOpacityChanged: (_) {},
                  onPaperStyleChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byType(PokiColorPickerButton));
      await tester.pumpAndSettle();
      expect(find.text('Renk Seçici'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '#11AA99');
      await tester.pump();
      await tester.tap(find.text('Seç 🎨'));
      await tester.pumpAndSettle();

      expect(selectedColor, const Color(0xFF11AA99));
      expect(PokiColorPickerHistory.colors, contains(const Color(0xFF11AA99)));
      expect(tester.takeException(), isNull);
    });

    testWidgets('DoodleToolbar opens color picker and applies custom color to controller', (tester) async {
      final controller = DoodleController(ownerId: 'u1');
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: DoodleToolbar(controller: controller),
            ),
          ),
        ),
      );

      await tester.tap(find.byType(PokiColorPickerButton));
      await tester.pumpAndSettle();
      expect(find.text('Renk Seçici'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '#FF5500');
      await tester.pump();
      await tester.tap(find.text('Seç 🎨'));
      await tester.pumpAndSettle();

      expect(controller.color, const Color(0xFFFF5500));
      expect(tester.takeException(), isNull);
    });
  });

  group('Upgraded Bucket Tool (Vector Contours, Recolor & RGBA Fill)', () {
    test('contour bucket stroke roundtrips subpath moveTo markers cleanly', () {
      final stroke = DrawingStroke(
        id: 'u1_bucket_1',
        authorId: 'u1',
        authorNickname: 'Arda',
        tool: DrawingTool.bucket,
        color: const Color(0xFFE88A9A),
        strokeWidth: 2.0,
        opacity: 0.9,
        createdAtMs: 2500,
        points: const [
          DrawingPoint(x: 10, y: 10, pressure: 0.0),
          DrawingPoint(x: 100, y: 10, pressure: 1.0),
          DrawingPoint(x: 100, y: 100, pressure: 1.0),
          DrawingPoint(x: 10, y: 100, pressure: 1.0),
          // İç boşluk alt-yolu (hole subpath)
          DrawingPoint(x: 40, y: 40, pressure: 0.0),
          DrawingPoint(x: 40, y: 60, pressure: 1.0),
          DrawingPoint(x: 60, y: 60, pressure: 1.0),
          DrawingPoint(x: 60, y: 40, pressure: 1.0),
        ],
      );

      final decoded = DrawingStroke.fromMap(stroke.toMap(compact: true));
      expect(decoded.isBucketContour, isTrue);
      expect(decoded.points.length, 8);
      expect(decoded.points[0].pressure, 0.0);
      expect(decoded.points[4].pressure, 0.0);
    });

    test('bucket supports recoloring existing fills and strokeEraser hit testing', () {
      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
      );
      addTearDown(controller.dispose);

      // Kapalı çerçeve çiz (100,100)-(400,400)
      controller.selectedTool = DrawingTool.pen;
      controller.strokeWidth = 10.0;
      controller.startStroke(const Offset(100, 100), paperWidth: 600, paperHeight: 800);
      controller.appendPoint(const Offset(400, 100), paperWidth: 600, paperHeight: 800);
      controller.appendPoint(const Offset(400, 400), paperWidth: 600, paperHeight: 800);
      controller.appendPoint(const Offset(100, 400), paperWidth: 600, paperHeight: 800);
      controller.appendPoint(const Offset(100, 100), paperWidth: 600, paperHeight: 800);
      controller.endStroke();

      // 1. Kırmızı doldur
      controller.selectedTool = DrawingTool.bucket;
      controller.selectedColor = const Color(0xFFFF0000);
      final redFill = controller.fillAt(
        worldPoint: const Offset(250, 250),
        paperWidth: 600,
        paperHeight: 800,
      );
      expect(redFill, isNotNull);
      expect(redFill!.isBucketContour, isTrue);
      expect(redFill.points.any((p) => p.y < 10.0), isFalse);

      // 2. Aynı renkle tekrar basınca gereksiz katman eklememeli
      final sameColorNoOp = controller.fillAt(
        worldPoint: const Offset(250, 250),
        paperWidth: 600,
        paperHeight: 800,
      );
      expect(sameColorNoOp, isNull);

      // 3. Mavi ile üstünü yeniden boya (recolor!)
      controller.selectedColor = const Color(0xFF0055FF);
      final blueFill = controller.fillAt(
        worldPoint: const Offset(250, 250),
        paperWidth: 600,
        paperHeight: 800,
      );
      expect(blueFill, isNotNull);
      expect(blueFill!.color, const Color(0xFF0055FF));
      expect(blueFill.points.any((p) => p.y < 10.0), isFalse);

      // 4. Çizgi Sil (deleteStrokeAt) kontur kovayı hedefleyip silebilmeli
      final deleted = controller.deleteStrokeAt(const Offset(250, 250));
      expect(deleted?.id, blueFill.id);
    });

    test('rasterizeInkRgba + fillFromRgba fills curved closed path without leaks and exports PNG', () async {
      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
      );
      addTearDown(controller.dispose);

      // Düzgün eğri bir çember çiz (250,250 merkez, r=90)
      controller.selectedTool = DrawingTool.pen;
      controller.selectedColor = const Color(0xFF2D2725);
      controller.strokeWidth = 4.0;
      controller.startStroke(const Offset(340, 250), paperWidth: 500, paperHeight: 500);
      for (int step = 1; step <= 24; step++) {
        final angle = step * math.pi * 2 / 24;
        controller.appendPoint(
          Offset(250 + 90 * math.cos(angle), 250 + 90 * math.sin(angle)),
          paperWidth: 500,
          paperHeight: 500,
        );
      }
      controller.endStroke();

      controller.selectedTool = DrawingTool.bucket;
      controller.selectedColor = const Color(0xFFE88A9A);

      final raster = await PokiCanvasPainter.rasterizeInkRgba(
        strokes: controller.strokes,
        paperWidth: 500,
        paperHeight: 500,
      );
      expect(raster, isNotNull);

      final insideFill = controller.fillFromRgba(
        worldPoint: const Offset(250, 250),
        rgba: raster!.rgba,
        gridW: raster.width,
        gridH: raster.height,
        paperWidth: 500,
        paperHeight: 500,
      );
      expect(insideFill, isNotNull);
      expect(insideFill!.isBucketContour, isTrue);
      // Çember dışına taşmamalı
      expect(insideFill.points.any((p) => p.x < 140 || p.x > 360 || p.y < 140 || p.y > 360), isFalse);

      // Recolor via RGBA render + export PNG smoke check
      final raster2 = await PokiCanvasPainter.rasterizeInkRgba(
        strokes: controller.strokes,
        paperWidth: 500,
        paperHeight: 500,
      );
      controller.selectedColor = const Color(0xFF56B881);
      final recolored = controller.fillFromRgba(
        worldPoint: const Offset(250, 250),
        rgba: raster2!.rgba,
        gridW: raster2.width,
        gridH: raster2.height,
        paperWidth: 500,
        paperHeight: 500,
      );
      expect(recolored, isNotNull);

      final png = await PokiCanvasPainter.renderToPngBytes(
        strokes: controller.strokes,
        paperStyle: CanvasPaperStyle.dots,
        paperWidth: 500,
        paperHeight: 500,
        scale: 0.5,
      );
      expect(png, isNotNull);
      expect(png!.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
    });

    testWidgets('CollapsibleToolbar shows opacity slider when bucket tool is active', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: CollapsibleToolbar(
                isExpanded: true,
                selectedTool: DrawingTool.bucket,
                selectedColor: const Color(0xFFE88A9A),
                strokeWidth: 4.0,
                opacity: 0.75,
                paperStyle: CanvasPaperStyle.dots,
                onToggleExpanded: (_) {},
                onToolSelected: (_) {},
                onColorSelected: (_) {},
                onWidthChanged: (_) {},
                onOpacityChanged: (_) {},
                onPaperStyleChanged: (_) {},
              ),
            ),
          ),
        ),
      );

      expect(find.byIcon(Icons.opacity_rounded), findsOneWidget);
      expect(find.text('%75'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
