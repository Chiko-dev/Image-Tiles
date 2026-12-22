import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/src/engine/cutout.dart';
import 'package:image_tiles/src/engine/join_marks.dart';
import 'package:image_tiles/src/engine/layout.dart';
import 'package:image_tiles/src/engine/paper.dart';
import 'package:image_tiles/src/engine/pdf_export.dart';
import 'package:image_tiles/src/platform/platform.dart' as platform;
import 'package:image_tiles/src/ui/artwork.dart';
import 'package:image_tiles/src/ui/board.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// A picture where every pixel matters, up to its edges.
  Future<Uint8List> noise() {
    const w = 700, h = 910;
    final random = math.Random(3);
    return cutOut(
      DecodedPixels(
        w,
        h,
        Uint8List.fromList([
          for (var i = 0; i < w * h * 4; i++)
            i % 4 == 3 ? 255 : random.nextInt(250),
        ]),
      ),
      Float32List(cutoutSide * cutoutSide)
        ..fillRange(0, cutoutSide * cutoutSide, 1),
    );
  }

  Future<Board> open(String name) async => Board(const Sheet())
    ..setArt(
      await Artwork.open(
        name == 'noise'
            ? await noise()
            : File('test/fixtures/$name').readAsBytesSync(),
        name,
      ),
    );

  // Does what a person does: cuts every sheet along its dashes, and lays the
  // pieces over each other from A1 on.
  for (final name in ['noise', 'drawing.png']) {
    for (final quarters in [0, 1]) {
      test(
        '$name, $quarters quarter turns: taped pieces give the original',
        () async {
          final board = await open(name);
          addTearDown(board.dispose);
          for (var i = 0; i < quarters; i++) {
            board.quarterTurn();
          }
          board
            ..fillStop(board.plan!.stopIndexForCount(6))
            ..setOverlaps(true)
            ..resize(board.artW * 0.97)
            ..startMove()
            ..moveBy(2.3, -1.9);
          final l = board.layout;
          expect(l.count, greaterThan(3));
          final plain = await platform.decodeFull(
            (await board.art!.exportPngs(
              TileLayout(
                sheet: Sheet(
                  paper: PaperSize('Big', l.boxSize.$1, l.boxSize.$2),
                  marginMm: 0,
                ),
                cols: 1,
                rows: 1,
                artW: l.artW,
                artH: l.artH,
                artLeft: (l.boxSize.$1 - l.artW) / 2,
                artTop: (l.boxSize.$2 - l.artH) / 2,
                angle: l.angle,
              ),
            )).single,
          );
          final perMm = plain.width / l.boxSize.$1;
          int px(double mm) => (mm * perMm).round();
          final wide = px(l.cols * l.sheet.cellW) + 40;
          final high = px(l.rows * l.sheet.cellH) + 40;
          final poster = Uint8List(wide * high * 4);
          final sheets = await board.art!.exportPngs(l);
          final edge = px(l.sheet.edgeMm);
          for (final (i, file) in sheets.indexed) {
            final col = i % l.cols, row = i ~/ l.cols;
            final p = l.cutPiece(col, row);
            if (p == null) continue;
            final page = await platform.decodeFull(file);
            final left = px(col * l.sheet.cellW), top = px(row * l.sheet.cellH);
            // Pieces that reach the next sheet end on that sheet's first pixel.
            int end(double mm, double cell, int at) => mm < cell
                ? px(mm)
                : px((at + 1) * cell) - px(at * cell) + px(mm - cell);
            final right = end(p.right, l.sheet.cellW, col);
            final bottom = end(p.bottom, l.sheet.cellH, row);
            for (var y = px(p.top); y < bottom; y++) {
              final from = ((edge + y) * page.width + edge + px(p.left)) * 4;
              final to = ((top + y) * wide + left + px(p.left)) * 4;
              poster.setRange(
                to,
                to + (right - px(p.left)) * 4,
                page.rgba,
                from,
              );
            }
          }
          final x0 = px(l.artLeft + (l.artW - l.boxSize.$1) / 2);
          final y0 = px(l.artTop + (l.artH - l.boxSize.$2) / 2);
          final marks = placeJoinMarks(l);
          expect(marks.length, greaterThan(4));
          var changed = 0, checked = 0;
          for (var y = 0; y < plain.height; y++) {
            for (var x = 0; x < plain.width; x++) {
              final a = (y * plain.width + x) * 4;
              final b = ((y0 + y) * wide + x0 + x) * 4;
              checked++;
              // Blank paper may hang off the sheets.
              final out = x0 + x < 0 || y0 + y < 0 || b >= poster.length;
              if (out && plain.rgba[a] == 255) continue;
              if (plain.rgba[a] == poster[b] &&
                  plain.rgba[a + 1] == poster[b + 1] &&
                  plain.rgba[a + 2] == poster[b + 2]) {
                continue;
              }
              final reach = JoinMark.reachMm + 2 / perMm;
              final (mx, my) = ((x0 + x) / perMm, (y0 + y) / perMm);
              if (marks.any(
                (m) => (m.x - mx).abs() < reach && (m.y - my).abs() < reach,
              )) {
                continue;
              }
              // Blank paper outside the cut lines is not part of any piece.
              if (poster[b + 3] == 0 && plain.rgba[a] == 255) continue;
              changed++;
            }
          }
          expect(checked, plain.width * plain.height);
          expect(changed, 0);
        },
      );
    }
  }

  TileLayout four(InkMap? ink) {
    const sheet = Sheet(overlapMm: Sheet.joinOverlapMm);
    return TileLayout(
      sheet: sheet,
      cols: 2,
      rows: 2,
      artW: 2 * sheet.cellW,
      artH: 2 * sheet.cellH,
      artLeft: 0,
      artTop: 0,
      outline: const [(-.5, -.5), (.5, -.5), (.5, .5), (-.5, .5)],
      ink: ink,
    );
  }

  test('every join gets two numbered marks, far apart', () {
    final l = four(null);
    final marks = placeJoinMarks(l);
    expect([for (final m in marks) m.number], [1, 2, 3, 4, 5, 6, 7, 8]);
    for (var i = 0; i < 8; i += 2) {
      final (a, b) = (marks[i], marks[i + 1]);
      expect((a.col, a.row, a.upright), (b.col, b.row, b.upright));
      expect(math.max((a.x - b.x).abs(), (a.y - b.y).abs()), greaterThan(150));
    }
    for (final m in marks) {
      final sheets = [
        for (var c = 0; c < 2; c++)
          for (var r = 0; r < 2; r++)
            if (m.isOn(c, r)) (c, r),
      ];
      expect(sheets, hasLength(2));
      for (final (x1, y1, x2, y2) in m.lines) {
        for (final v in [x1, y1, x2, y2]) {
          expect(v.abs(), lessThan(JoinMark.reachMm));
        }
      }
    }
    expect(placeJoinMarks(four(null)), hasLength(8));
  });

  test('marks keep off the lines of the art where they can', () {
    // Dark all over, except for one light patch near the end of each join.
    const n = 200;
    final ink = Uint8List(n * n)..fillRange(0, n * n, 200);
    for (var y = 24; y < 34; y++) {
      ink.fillRange(y * n + 90, y * n + 110, 0);
    }
    final marks = placeJoinMarks(four(InkMap(n, n, ink)));
    final first = marks.first;
    expect(first.y / (2 * four(null).sheet.cellH), inInclusiveRange(.12, .17));
    expect(first.tone, JoinMark.lightTone);
    expect(marks[1].tone, 1);
  });

  test('switching marks on and off keeps the sheets and the size', () async {
    final board = await open('drawing.png');
    addTearDown(board.dispose);
    for (final count in [1, 4, 9]) {
      board.fillStop(board.plan!.stopIndexForCount(count));
      final (sheets, size) = (board.count, board.artW);
      board.setOverlaps(true);
      expect(board.count, sheets, reason: 'on, $size');
      expect(board.artW, lessThan(size));
      expect(board.artW, greaterThan(size * 0.9));
      board.setOverlaps(false);
      expect((board.count, board.artW), (sheets, size), reason: '$count');
    }
  });
}
