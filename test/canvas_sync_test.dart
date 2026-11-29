import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poki_room/features/canvas/logic/canvas_controller.dart';
import 'package:poki_room/features/canvas/models/drawing_stroke.dart';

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

  group('CanvasController Step 1 sync behavior', () {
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

    test('undo and redo maintain deterministic stroke ordering', () {
      final controller = CanvasController(
        myId: 'u1',
        myNickname: 'Arda',
        isCoop: true,
      );
      addTearDown(controller.dispose);

      controller.startStroke(const Offset(10, 10));
      final s1 = controller.endStroke()!;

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
      expect(undone?.id, s1.id);
      expect(controller.strokes.map((s) => s.id).toList(), ['u2_mid']);

      final redone = controller.redo();
      expect(redone?.id, s1.id);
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
  });
}
