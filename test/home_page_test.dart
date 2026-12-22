import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/main.dart';
import 'package:image_tiles/src/ui/board_view.dart';
import 'package:image_tiles/src/ui/home_page.dart';
import 'package:image_tiles/src/ui/sheet_slider.dart';
import 'package:image_tiles/src/ui/tutorial.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The app owns, and later deletes, whatever it opens.
String borrow(String fixture) {
  final dir = Directory.systemTemp.createTempSync('image_tiles_test');
  addTearDown(() => dir.deleteSync(recursive: true));
  return File('test/fixtures/$fixture').copySync('${dir.path}/$fixture').path;
}

Future<HomePageState> start(WidgetTester t, {bool taught = true}) async {
  t.view.physicalSize = const Size(1080, 2340);
  t.view.devicePixelRatio = 2.75;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({'taught': taught});
  final prefs = (await t.runAsync(SharedPreferences.getInstance))!;
  await t.pumpWidget(ImageTilesApp(prefs: prefs));
  final home = t.state<HomePageState>(find.byType(HomePage));
  await t.runAsync(() => home.open(borrow('noise_rgba.png'), 'art.png'));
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
    await t.runAsync(() => home.open(borrow('art.webp'), 'b.webp'));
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
}
