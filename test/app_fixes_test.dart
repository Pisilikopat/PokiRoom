import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poki_room/core/theme/poki_theme.dart';
import 'package:poki_room/data/models/poki_message.dart';
import 'package:poki_room/data/models/poki_voice_data.dart';
import 'package:poki_room/features/pet/logic/pet_math.dart';
import 'package:poki_room/features/pet/logic/pet_sync.dart';
import 'package:poki_room/features/pet/models/pet_state.dart';
import 'package:poki_room/features/puzzle/models/cat_art.dart';
import 'package:poki_room/features/puzzle/models/puzzle_image_selection.dart';
import 'package:poki_room/features/puzzle/models/puzzle_mode.dart';
import 'package:poki_room/features/puzzle/widgets/image_source_picker.dart';
import 'package:poki_room/features/puzzle/widgets/piece_tray.dart';
import 'package:poki_room/features/puzzle/widgets/puzzle_board.dart';
import 'package:poki_room/features/puzzle/widgets/puzzle_top_bar.dart';
import 'package:poki_room/features/quiz/data/quiz_question_bank.dart';
import 'package:poki_room/features/quiz/logic/quiz_deck.dart';
import 'package:poki_room/features/quiz/logic/quiz_engine.dart';
import 'package:poki_room/features/quiz/models/quiz_category.dart';
import 'package:poki_room/features/quiz/models/quiz_mode.dart';
import 'package:poki_room/features/quiz/models/quiz_side.dart';
import 'package:poki_room/features/quiz/theme/quiz_palette.dart';
import 'package:poki_room/features/room/widgets/chat_search_bar.dart';
import 'package:poki_room/features/room/widgets/foggy_bubble.dart';

void main() {
  group('Paket 3 — PokiMessage parsing & search cleanliness', () {
    test('isBite rejects plain text containing "poki_bite" substring', () {
      final plainText = PokiMessage(
        id: 'm1',
        roomId: 'r1',
        senderId: 'u1',
        type: 'text',
        content: 'Bu poki_bite kelimesi sadece normal bir sohbet metni',
        isRead: false,
        createdAt: DateTime(2026, 1, 1),
      );
      expect(plainText.isBite, isFalse);
      expect(plainText.replyInfo, isNull);

      final realBite = PokiMessage(
        id: 'm2',
        roomId: 'r1',
        senderId: 'u1',
        type: 'text',
        content: PokiBiteData.format(
          spot: 'yanak',
          bittenName: 'Biri',
          senderName: 'Diğeri',
          title: 'HAM!',
        ),
        isRead: false,
        createdAt: DateTime(2026, 1, 1),
      );
      expect(realBite.isBite, isTrue);
      expect(realBite.biteData?.spot, 'yanak');
    });

    test('cleanContent strips encoded reply metadata and PokiVoiceData stores storagePath', () {
      const reply = PokiReplyInfo(
        messageId: 'orig-1',
        senderNickname: 'Arda',
        snippet: 'poki_bite normal sohbet',
      );
      final encoded = PokiMessage.formatWithReply('Cevabım bu', reply);
      final msg = PokiMessage(
        id: 'm3',
        roomId: 'r1',
        senderId: 'u1',
        type: 'text',
        content: encoded,
        isRead: true,
        createdAt: DateTime(2026, 1, 1),
      );

      expect(msg.cleanContent, 'Cevabım bu');
      expect(msg.replyInfo?.senderNickname, 'Arda');
      expect(msg.replyInfo?.cleanSnippet, 'poki_bite normal sohbet');

      const voice = PokiVoiceData(
        storagePath: 'r1/123.m4a',
        url: 'https://example.com/signed.m4a',
        durationMs: 4200,
        waveform: [10, 50, 90],
      );
      final roundtrip = PokiVoiceData.fromJson(voice.toJson());
      expect(roundtrip.storagePath, 'r1/123.m4a');
      expect(roundtrip.durationMs, 4200);
      expect(roundtrip.waveform, [10, 50, 90]);
    });
  });

  group('Paket 2 — PetState, PetSync & QuizEngine', () {
    test('PetState.copyWith explicitly clears sleepNote, sleepStartedAt and actionEndsAt', () {
      final now = DateTime.utc(2026, 5, 1, 12, 0);
      final sleeping = PetState(
        roomId: 'r1',
        isSleeping: true,
        sleepNote: 'İyi geceler',
        sleepStartedAt: now,
        currentAction: PetActionKind.eating,
        actionEndsAt: now.add(const Duration(seconds: 3)),
        statsUpdatedAt: now,
      );

      final awake = sleeping.copyWith(
        isSleeping: false,
        clearSleepNote: true,
        clearSleepStartedAt: true,
        currentAction: PetActionKind.idle,
        clearActionEndsAt: true,
      );

      expect(awake.isSleeping, isFalse);
      expect(awake.sleepNote, isNull);
      expect(awake.sleepStartedAt, isNull);
      expect(awake.actionEndsAt, isNull);
      expect(PetMath.computeStats(awake, now).hunger, 70);
    });

    test('PetSync.unwrapBroadcastPayload handles wrapped and direct payloads', () {
      expect(
        PetSync.unwrapBroadcastPayload({
          'payload': {'from': 'u2', 'effect': 'hearts'},
        }),
        {'from': 'u2', 'effect': 'hearts'},
      );
      expect(
        PetSync.unwrapBroadcastPayload({'from': 'u2', 'effect': 'food'}),
        {'from': 'u2', 'effect': 'food'},
      );
    });

    test('QuizQuestionBank covers all categories with at least 15 sample questions', () {
      expect(QuizQuestionBank.sample.length, greaterThanOrEqualTo(15));
      for (final cat in QuizCategory.values) {
        expect(
          QuizQuestionBank.sample.where((q) => q.category == cat).length,
          greaterThanOrEqualTo(5),
        );
      }

      final engine = QuizEngine(
        mode: QuizMode.soulmates,
        deck: QuizDeck(QuizQuestionBank.sample.take(2).toList()),
      );
      engine.lockAnswer(QuizSide.me, option: 1);
      engine.lockAnswer(QuizSide.partner);
      engine.revealPick(QuizSide.partner, 1);
      expect(engine.phase, QuizPhase.revealed);
      expect(engine.lastRecord?.matched, isTrue);
      engine.advance();
      engine.lockAnswer(QuizSide.me, option: 0);
      engine.lockAnswer(QuizSide.partner, option: 2);
      expect(engine.phase, QuizPhase.revealed);
      engine.advance();
      expect(engine.phase, QuizPhase.finished);
      expect(engine.result?.soulmates, 1);
    });
  });

  group('Paket 5 — Narrow screens, Dark/Pink contrast & FoggyBubble', () {
    testWidgets('FoggyBubble updates revealed state on message update and themes cleanly',
        (tester) async {
      final unread = PokiMessage(
        id: 'fog-1',
        roomId: 'r1',
        senderId: 'u2',
        type: 'foggy',
        content: 'Sürpriz not',
        isRead: false,
        createdAt: DateTime(2026, 1, 1),
      );
      var msg = unread;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => MaterialApp(
            theme: PokiTheme.pink,
            home: Scaffold(
              body: Column(
                children: [
                  FoggyBubble(message: msg, onRevealed: () {}),
                  TextButton(
                    onPressed: () => setState(() {
                      msg = PokiMessage(
                        id: msg.id,
                        roomId: msg.roomId,
                        senderId: msg.senderId,
                        type: msg.type,
                        content: msg.content,
                        isRead: true,
                        createdAt: msg.createdAt,
                      );
                    }),
                    child: const Text('Read'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.text('Sürpriz not'), findsOneWidget);
      await tester.tap(find.text('Read'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Narrow 300px screen has no RenderFlex overflow on Puzzle, Search, or QuizPalette pink',
        (tester) async {
      tester.view.physicalSize = const Size(300, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final searchCtrl = TextEditingController();
      addTearDown(searchCtrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: PokiTheme.pink,
          home: Builder(
            builder: (context) {
              expect(QuizPalette.surface(context), PokiColors.pinkSurface);
              return Scaffold(
                body: ListView(
                  children: [
                    ChatSearchBar(
                      controller: searchCtrl,
                      selectedFilter: 'all',
                      onFilterChanged: (_) {},
                      onQueryChanged: (_) {},
                      onClose: () {},
                      totalMatches: 3,
                      currentMatchIndex: 0,
                      onPrevMatch: () {},
                      onNextMatch: () {},
                    ),
                    const PuzzleTopBar(
                      mode: PuzzleMode.coop,
                      placed: 2,
                      total: 9,
                      elapsedSeconds: 45,
                      partnerHere: true,
                    ),
                    SizedBox(
                      width: 280,
                      height: 220,
                      child: PuzzleBoard(
                        grid: 3,
                        image: PuzzleImageSelection.cat(CatArt.all.first.id),
                        placedSlots: const {},
                        onSlotDrop: (_, __) {},
                      ),
                    ),
                    PieceTray(
                      image: PuzzleImageSelection.cat(CatArt.all.first.id),
                      grid: 3,
                      unplacedPieces: const [0, 1, 2],
                      selectedPiece: 1,
                    ),
                    ImageSourcePicker(
                      selection: PuzzleImageSelection.cat(CatArt.all.first.id),
                      onChanged: (_) {},
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
