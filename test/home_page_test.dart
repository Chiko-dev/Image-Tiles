import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/main.dart';
import 'package:image_tiles/src/engine/stencil.dart';
import 'package:image_tiles/src/platform/exports_io.dart';
import 'package:image_tiles/src/ui/board_view.dart';
import 'package:image_tiles/src/ui/home_page.dart';
import 'package:image_tiles/src/ui/sharpen_slider.dart';
import 'package:image_tiles/src/ui/sheet_slider.dart';
import 'package:image_tiles/src/ui/tutorial.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

Future<HomePageState> start(WidgetTester t, {bool taught = true}) async {
  t.view.physicalSize = const Size(1080, 2340);
  t.view.devicePixelRatio = 2.75;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({'taught': taught});
  final prefs = (await t.runAsync(SharedPreferences.getInstance))!;
  await t.pumpWidget(ImageTilesApp(prefs: prefs));
  final home = t.state<HomePageState>(find.byType(HomePage));
  await t.runAsync(() => home.open(fixture('noise_rgba.png'), 'art.png'));
  await t.pump();
  return home;
}

Future<void> pinch(
  WidgetTester t,
  Offset direction,
  double from,
  double to,
) async {
  final c = t.getCenter(find.byType(BoardView)) - const Offset(0, 40);
  final a = await t.startGesture(c + direction * from, pointer: 7);
  final b = await t.startGesture(c - direction * from, pointer: 8);
  for (var i = 1; i <= 20; i++) {
    final r = from + (to - from) * i / 20;
    await a.moveTo(c + direction * r);
    await b.moveTo(c - direction * r);
    await t.pump(const Duration(milliseconds: 16));
  }
  await a.up();
  await b.up();
  await t.pump();
}

const diagonal = Offset(0.7071, -0.7071);

void main() {
  testWidgets('starts on one sheet and a diagonal pinch adds more', (t) async {
    final home = await start(t);
    expect(home.board.count, 1);
    await pinch(t, diagonal, 40, 130);
    expect(home.board.count, greaterThan(4));
    await t.pumpAndSettle();
    await pinch(t, diagonal, 130, 20);
    expect(home.board.count, 1);
    await t.pumpAndSettle();
  });

  testWidgets('new sheets glide in and nothing jumps', (t) async {
    final home = await start(t);
    await t.pumpAndSettle();
    final view = t.state<BoardViewState>(find.byType(BoardView));
    home.board.fillStop(home.board.plan!.stopIndexForCount(9));
    await t.pump();
    var last = view.frame;
    var frames = 0;
    while (t.binding.hasScheduledFrame && frames < 200) {
      await t.pump(const Duration(milliseconds: 16));
      final f = view.frame;
      expect(f.cols, greaterThanOrEqualTo(last.cols - 1e-9));
      expect(f.cols - last.cols, lessThan(0.2));
      expect(f.cols, lessThanOrEqualTo(3.0001));
      last = f;
      frames++;
    }
    expect(frames, inInclusiveRange(15, 120));
    expect((last.cols, last.rows), (3, 3));
  });

  testWidgets('never more than 24 sheets', (t) async {
    final home = await start(t);
    for (var i = 0; i < 5; i++) {
      await pinch(t, diagonal, 20, 170);
    }
    expect(home.board.count, inInclusiveRange(12, 24));
    await t.pumpAndSettle();
  });

  testWidgets('twisting two fingers changes nothing', (t) async {
    final home = await start(t);
    final before = home.board.artW;
    final c = t.getCenter(find.byType(BoardView)) - const Offset(0, 40);
    final a = await t.startGesture(c + const Offset(80, 0), pointer: 7);
    final b = await t.startGesture(c - const Offset(80, 0), pointer: 8);
    for (var i = 1; i <= 30; i++) {
      final arm = Offset.fromDirection(i * 0.05, 80);
      await a.moveTo(c + arm);
      await b.moveTo(c - arm);
      await t.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    expect(home.board.artW, closeTo(before, before * 0.02));
    await t.pumpAndSettle();
  });

  testWidgets('dragging slides the art but never off its sheets', (t) async {
    final home = await start(t);
    home.board.resize(home.board.artW * 1.5);
    await t.pumpAndSettle();
    await t.drag(find.byType(BoardView), const Offset(-900, 900));
    await t.pumpAndSettle();
    final l = home.board.layout;
    expect(l.artLeft, closeTo(0, 1e-6));
    expect(l.artTop + l.artH, closeTo(l.rows * l.sheet.cellH, 1e-6));
  });

  testWidgets('the slider reaches one sheet and the maximum', (t) async {
    final home = await start(t);
    final bar = t.getRect(find.byType(SheetSlider));
    await t.tapAt(bar.centerRight - const Offset(8, 0));
    await t.pumpAndSettle();
    expect(home.board.stopIndex, home.board.plan!.stops.length - 1);
    await t.tapAt(bar.centerLeft + const Offset(8, 0));
    await t.pumpAndSettle();
    expect(home.board.count, 1);
  });

  testWidgets('the tutorial shows once, after the first image', (t) async {
    final home = await start(t, taught: false);
    expect(find.byType(Tutorial), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    await t.tap(find.text('Got it'));
    await t.pumpAndSettle();
    expect(find.byType(Tutorial), findsNothing);
    await t.runAsync(() => home.open(fixture('art.webp'), 'b.webp'));
    await t.pumpAndSettle();
    expect(find.byType(Tutorial), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('taught'), isTrue);
  });

  testWidgets('new paper keeps the printed size of a multi-sheet piece', (
    t,
  ) async {
    final home = await start(t);
    home.board.fillStop(home.board.plan!.stopIndexForCount(9));
    final w = home.board.artW;
    await t.tap(find.text('A4'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('A3', findRichText: true).first);
    await t.pumpAndSettle();
    expect(home.board.sheet.paper.name, 'A3');
    expect(home.board.artW, closeTo(w, w * 0.03));
    expect(home.board.count, lessThan(9));
  });

  testWidgets('scrolling the mouse wheel resizes the art', (t) async {
    final home = await start(t);
    final spot = t.getCenter(find.byType(BoardView));
    Future<void> scroll(double dy) async {
      t.binding.handlePointerEvent(
        PointerScrollEvent(position: spot, scrollDelta: Offset(0, dy)),
      );
      await t.pump(const Duration(milliseconds: 16));
    }

    for (var i = 0; i < 5; i++) {
      await scroll(-100);
    }
    expect(home.board.count, greaterThanOrEqualTo(4));
    for (var i = 0; i < 12; i++) {
      await scroll(100);
    }
    expect(home.board.count, 1);
    final full = home.board.plan!.stops.first.artW;
    home.board.resize(full);
    // A trackpad sends many tiny steps; they must not get stuck on a full sheet.
    for (var i = 0; i < 60; i++) {
      await scroll(-3);
    }
    expect(home.board.artW, greaterThan(full * 1.2));
    await t.pumpAndSettle();
  });

  testWidgets('each export goes into its own client folder', (t) async {
    final dir = Directory.systemTemp.createTempSync('image_tiles_exports');
    testFolder = dir;
    addTearDown(() {
      testFolder = null;
      dir.deleteSync(recursive: true);
    });
    await start(t);

    Future<void> settle() async {
      for (var i = 0; i < 25; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump(const Duration(milliseconds: 200));
      }
    }

    for (var i = 0; i < 2; i++) {
      await t.tap(find.text('Export'));
      await settle();
      await t.enterText(find.byType(TextField), 'Anna / Kyiv');
      await t.pump();
      await t.tap(find.text('Save export'));
      await settle();
    }
    final now = DateTime.now();
    final day =
        '${now.year}-${'${now.month}'.padLeft(2, '0')}-${'${now.day}'.padLeft(2, '0')}';
    final folders = dir.listSync().map((f) => f.path.split('/').last).toSet();
    expect(folders, {'Anna Kyiv - $day', 'Anna Kyiv - $day (2)'});
    final file = File('${dir.path}/Anna Kyiv - $day/art - 1x1 A4.pdf');
    expect(file.readAsBytesSync().take(5), '%PDF-'.codeUnits);

    await t.tap(find.text('Export'));
    await settle();
    await t.tap(find.text('PNG images'));
    await settle();
    await t.enterText(find.byType(TextField), 'Bo');
    await t.pump();
    await t.tap(find.text('Save export'));
    await settle();
    final sheet = File('${dir.path}/Bo - $day/art - 1x1 A4 - A1.png');
    expect(sheet.readAsBytesSync().skip(1).take(3), 'PNG'.codeUnits);

    await t.tap(find.byTooltip('Exports'));
    await settle();
    expect(find.text('Bo - $day'), findsOneWidget);
    expect(find.text('Anna Kyiv - $day'), findsOneWidget);
    expect(find.text('Anna Kyiv - $day (2)'), findsOneWidget);
  });

  testWidgets('sharpening starts off and shows a close-up', (t) async {
    final home = await start(t);
    await t.pumpAndSettle();
    final slider = find.byType(SharpenSlider);
    home.board.fillStop(home.board.plan!.stops.length - 1);
    await t.pumpAndSettle();
    expect(home.board.canSharpen, isTrue);
    expect(home.board.sharpen, 0);
    expect(find.text('Off'), findsOneWidget);

    final finger = await t.startGesture(t.getCenter(slider));
    for (var i = 0; i < 4; i++) {
      await finger.moveBy(const Offset(10, 0));
    }
    await t.pump();
    expect(home.board.sharpen, greaterThan(0.4));
    expect(find.text('Original'), findsOneWidget);
    expect(find.text('Sharpened'), findsOneWidget);
    await finger.up();
    await t.pump(const Duration(seconds: 4));
    expect(find.text('Sharpened'), findsNothing);
    await t.pumpAndSettle();
  });

  testWidgets('art moved close to the middle snaps to it', (t) async {
    final home = await start(t);
    final board = home.board;
    board.resize(board.plan!.stops[1].artW * 0.7);
    await t.pumpAndSettle();

    // Small steps, as from a real finger. The first ones only start the drag.
    Future<void> drag(Offset total) async {
      final finger = await t.startGesture(t.getCenter(find.byType(BoardView)));
      await finger.moveBy(const Offset(0, 30));
      await finger.moveBy(const Offset(0, -30));
      for (var i = 0; i < 20; i++) {
        await finger.moveBy(total / 20);
      }
      await finger.up();
      await t.pumpAndSettle();
    }

    await drag(const Offset(8, -6));
    expect((board.dx, board.dy), (0, 0));

    await drag(const Offset(40, 5));
    expect(board.dx, greaterThan(0));
    expect(board.dy, 0);

    final away = board.dx;
    await drag(const Offset(-4, 0));
    expect(board.dx, inExclusiveRange(0, away));
    await drag(const Offset(-30, 0));
    expect(board.dx, 0);
    expect(board.centeredX, isTrue);
  });

  testWidgets('a corner turns the art and a pinch never does', (t) async {
    final home = await start(t);
    final board = home.board;
    await t.pumpAndSettle();
    final view = t.state<BoardViewState>(find.byType(BoardView));
    Offset corner() => t.getTopLeft(find.byType(BoardView)) + view.handles[1];
    Offset center() => t.getTopLeft(find.byType(BoardView)) + view.pivot;

    Future<void> turn(double degrees) async {
      final middle = center(), from = corner() - middle;
      final finger = await t.startGesture(middle + from);
      for (var i = 1; i <= 30; i++) {
        final a = degrees * i / 30 * math.pi / 180;
        await finger.moveTo(
          middle +
              Offset(
                from.dx * math.cos(a) - from.dy * math.sin(a),
                from.dx * math.sin(a) + from.dy * math.cos(a),
              ),
        );
        await t.pump(const Duration(milliseconds: 16));
      }
      await finger.up();
      await t.pumpAndSettle();
    }

    await turn(20);
    expect(board.angle, closeTo(20, 1.5));
    expect(board.count, 1, reason: 'one sheet stays one sheet');
    final size = board.artW;
    await pinch(t, diagonal, 130, 60);
    await pinch(t, diagonal, 60, 140);
    await t.pumpAndSettle();
    expect(board.angle, closeTo(20, 1.5));
    expect(board.artW, isNot(closeTo(size, 1)));

    await turn(-19);
    expect(board.angle, 0, reason: 'it catches on upright');

    // A tap makes a quarter turn. On several sheets the size stays.
    board.fillStop(board.plan!.stopIndexForCount(4));
    await t.pumpAndSettle();
    final wide = board.artW;
    await t.tapAt(corner());
    await t.pumpAndSettle();
    expect(board.angle, 90);
    expect(board.artW, closeTo(wide, 1e-6));
    final (w, h) = board.box;
    expect(w, lessThanOrEqualTo(board.cols * board.sheet.cellW + 1e-6));
    expect(h, lessThanOrEqualTo(board.rows * board.sheet.cellH + 1e-6));
  });

  testWidgets('a mouse resizes the art by its sides, a finger moves it', (
    t,
  ) async {
    final home = await start(t);
    final board = home.board;
    board.resize(board.artW * 0.6);
    await t.pumpAndSettle();
    final view = t.state<BoardViewState>(find.byType(BoardView));
    final origin = t.getTopLeft(find.byType(BoardView));

    Future<void> drag(
      Offset from,
      Offset by, [
      PointerDeviceKind kind = PointerDeviceKind.mouse,
    ]) async {
      final hand = await t.startGesture(from, kind: kind);
      for (var i = 0; i < 20; i++) {
        await hand.moveBy(by / 20);
        await t.pump(const Duration(milliseconds: 16));
      }
      await hand.up();
      await t.pumpAndSettle();
    }

    for (final angle in [0.0, 30.0]) {
      board
        ..startTurn()
        ..turnBy(angle);
      await t.pumpAndSettle();
      for (var i = 0; i < 4; i++) {
        final side = view.sides[i];
        // The side ends up where the mouse left it.
        await drag(origin + side.grip, side.facing * 12);
        final now = view.sides[i];
        final off = now.grip - side.grip - side.facing * 12;
        expect(off.distance, lessThan(1), reason: 'side $i at $angle°');
        await drag(origin + now.grip, side.facing * -12);
        expect((view.sides[i].grip - side.grip).distance, lessThan(1));
        // Anywhere along the line works too.
        final width = board.artW;
        final spot = side.line[side.line.length ~/ 4];
        await drag(origin + spot, side.facing * -10);
        expect(board.artW, lessThan(width * 0.97));
        board.resize(width);
        await t.pumpAndSettle();
      }
    }

    // Sides that hang off the sheets keep a grip on them.
    board.fillStop(1);
    await t.pumpAndSettle();
    final sheets = view.frame.board(view.area).inflate(0.01);
    for (final side in view.sides) {
      expect(sheets.contains(side.grip), isTrue);
    }

    final width = board.artW;
    final side = view.sides[1];
    await drag(origin + side.grip, side.facing * -30, PointerDeviceKind.touch);
    expect(board.artW, width);
  });

  testWidgets('the stencil switches on and off without moving the art', (
    t,
  ) async {
    final home = await start(t);
    final board = home.board;
    board
      ..fillStop(1)
      ..resize(board.artW * 0.8)
      ..startMove()
      ..moveBy(9, 0);
    await t.pumpAndSettle();
    final original = board.art!;
    final (before, x) = (board.artW, board.artDx);

    Future<void> press([String button = 'Stencil']) async {
      await t.tap(find.text(button));
      await t.pump();
      final busy = find.byType(CircularProgressIndicator);
      for (var i = 0; i < 600 && busy.evaluate().isNotEmpty; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await t.pump();
      }
      await t.pumpAndSettle();
    }

    await press();
    expect(board.stencil, StencilStyle.texture);
    expect(board.art, isNot(original));
    expect(board.art!.pixelW, original.pixelW);
    expect(board.artW, closeTo(before, 1e-6));
    expect(board.artDx, closeTo(x, 1e-6));

    await press('Lines');
    expect(board.stencil, StencilStyle.lines);
    expect(board.art!.aspect, closeTo(original.aspect, 1e-12));
    expect(board.artW, closeTo(before, 1e-6));

    await press();
    expect(board.stencil, isNull);
    expect(board.art, original);
    expect(board.artW, closeTo(before, 1e-6));
    expect(board.artDx, closeTo(x, 1e-6));

    // The switch remembers the style. A new picture starts as itself.
    await press();
    expect(board.stencil, StencilStyle.lines);
    await t.runAsync(() => home.open(fixture('art.webp'), 'b.webp'));
    await t.pumpAndSettle();
    expect(board.stencil, isNull);
  });
}
