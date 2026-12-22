import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/main.dart';
import 'package:image_tiles/src/engine/layout.dart';
import 'package:image_tiles/src/ui/board_view.dart';
import 'package:image_tiles/src/ui/home_page.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Runs on a real device or emulator: open, stretch to several sheets, export.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('open, stretch and export a 12 megapixel drawing', (t) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await t.pumpWidget(ImageTilesApp(prefs: prefs));
    await t.pumpAndSettle();

    const w = 3000, h = 4000;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 18;
    for (var r = 100.0; r < 1900; r += 90) {
      canvas.drawOval(
        Rect.fromCenter(
          center: const Offset(w / 2, h / 2),
          width: r * 1.5,
          height: r * 2,
        ),
        pen,
      );
    }
    final image = await recorder.endRecording().toImage(w, h);
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    final temp = await getTemporaryDirectory();
    final file = File('${temp.path}/drawing.png')
      ..writeAsBytesSync(png.buffer.asUint8List());

    final home = t.state<HomePageState>(find.byType(HomePage));
    await home.open(file.path, 'drawing.png');
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.text('Got it'));
    await t.pumpAndSettle();
    expect(home.board.count, 1);

    final c = t.getCenter(find.byType(BoardView)) - const Offset(0, 40);
    final a = await t.startGesture(c + const Offset(30, -30), pointer: 7);
    final b = await t.startGesture(c - const Offset(30, -30), pointer: 8);
    for (var i = 1; i <= 30; i++) {
      final r = 30.0 + i * 2.4;
      await a.moveTo(c + Offset(r, -r));
      await b.moveTo(c - Offset(r, -r));
      await t.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await t.pumpAndSettle();
    final TileLayout layout = home.board.layout;
    expect(layout.count, greaterThanOrEqualTo(9));

    final pdf = File('${temp.path}/sheets.pdf');
    await home.board.art!.export(layout, pdf.path);
    final text = latin1.decode(pdf.readAsBytesSync());
    expect('/Type /Page '.allMatches(text).length, layout.count);
    expect(text, contains('/Width $w /Height $h /ColorSpace'));
    // Leave the result on screen for the screenshot taken by CI.
    await Future<void>.delayed(const Duration(seconds: 8));
  });
}
