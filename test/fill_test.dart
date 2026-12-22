import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/src/engine/paper.dart';
import 'package:image_tiles/src/engine/pdf_export.dart';
import 'package:image_tiles/src/platform/platform.dart' as platform;
import 'package:image_tiles/src/ui/artwork.dart';
import 'package:image_tiles/src/ui/board.dart';
import 'package:image_tiles/src/ui/board_painter.dart';

/// A drawing in one corner of a mostly blank picture: a dark stem and faint
/// shading beside it.
Future<Uint8List> stem({bool toTheEdge = false}) async {
  final recorder = ui.PictureRecorder();
  final top = toTheEdge ? 0.0 : 130.0;
  ui.Canvas(recorder)
    ..drawColor(const ui.Color(0xFFFFFFFF), ui.BlendMode.src)
    ..drawRect(
      ui.Rect.fromLTRB(90, top, 210, 610),
      ui.Paint()..color = const ui.Color(0xFF1E1E1E),
    )
    ..drawRect(
      const ui.Rect.fromLTRB(210, 400, 333, 747),
      ui.Paint()..color = const ui.Color(0xFFF7F7F7),
    );
  final picture = await recorder.endRecording().toImage(1000, 900);
  final data = await picture.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

/// How many pixels have each of the drawing's two tones.
(int, int) tones(DecodedPixels p, {int margin = 0}) {
  var dark = 0, faint = 0;
  for (var y = margin; y < p.height - margin; y++) {
    for (var x = margin; x < p.width - margin; x++) {
      final v = p.rgba[(y * p.width + x) * 4];
      if (v == 0x1E) dark++;
      if (v == 0xF7) faint++;
    }
  }
  return (dark, faint);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Board> open(Uint8List png) async =>
      Board(const Sheet())..setArt(await Artwork.open(png, 'stem.png'));

  test('the drawing fills the sheets, not the blank paper around it', () async {
    final board = await open(await stem());
    addTearDown(board.dispose);
    for (final quarter in [0, 1, 2, 3]) {
      for (var i = 0; i < board.plan!.stops.length; i++) {
        board.fillStop(i);
        final l = board.layout;
        final (w, h) = l.drawingSize;
        final roomW = l.cols * l.sheet.cellW, roomH = l.rows * l.sheet.cellH;
        expect(w, lessThanOrEqualTo(roomW));
        expect(h, lessThanOrEqualTo(roomH));
        expect(
          w > roomW * 0.97 || h > roomH * 0.97,
          isTrue,
          reason: 'turn $quarter, ${l.cols}x${l.rows}: $w x $h',
        );
      }
      board.quarterTurn();
    }
  });

  for (final toTheEdge in [false, true]) {
    test(
      'no pixel of the drawing is lost, up to the edge: $toTheEdge',
      () async {
        final png = await stem(toTheEdge: toTheEdge);
        final all = tones(await platform.decodeFull(png));
        final board = await open(png);
        addTearDown(board.dispose);
        for (final angle in [0, 90, 180, 270]) {
          for (final count in [1, 4, 9]) {
            board.fillStop(board.plan!.stopIndexForCount(count));
            // Pushed as far as it goes, into each corner and back.
            for (final (x, y) in [(0.0, 0.0), (-9e3, 9e3), (9e3, -9e3)]) {
              board
                ..startMove()
                ..moveBy(x, y);
              final l = board.layout;
              var dark = 0, faint = 0;
              for (final file in await board.art!.exportPngs(l)) {
                final p = await platform.decodeFull(file);
                final perMm = (angle % 180 == 0 ? 1000 : 900) / l.boxSize.$1;
                final (d, f) = tones(
                  p,
                  margin: (l.sheet.marginMm * perMm).round(),
                );
                dark += d;
                faint += f;
              }
              expect(
                (dark, faint),
                all,
                reason: '$angle°, ${l.count} sheets, moved $x, $y',
              );
            }
          }
          board.quarterTurn();
        }
      },
    );
  }

  test('corners that hang off the sheets can still be reached', () async {
    final board = await open(await stem());
    addTearDown(board.dispose);
    board
      ..fillStop(1)
      ..startTurn()
      ..turnBy(20);
    final frame = BoardFrame(
      sheet: board.sheet,
      cols: board.cols.toDouble(),
      rows: board.rows.toDouble(),
      artW: board.artW,
      artH: board.artH,
      dx: board.artDx,
      dy: board.artDy,
      angle: board.angle,
    );
    const area = ui.Rect.fromLTRB(20, 20, 400, 600);
    final corners = frame.corners(area), handles = frame.handles(area);
    expect(corners.any((c) => !area.contains(c)), isTrue);
    for (final h in handles) {
      expect(area.inflate(0.01).contains(h), isTrue);
    }
    expect(handles.toSet(), hasLength(4));
  });
}
