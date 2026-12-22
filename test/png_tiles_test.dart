import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image_tiles/src/engine/layout.dart';
import 'package:image_tiles/src/engine/paper.dart';
import 'package:image_tiles/src/engine/pdf_export.dart';
import 'package:image_tiles/src/platform/platform.dart' as platform;
import 'package:image_tiles/src/ui/artwork.dart';

/// Joins the printable parts of [sheets] again and cuts out the artwork.
Future<Uint8List> join(
  List<Uint8List> sheets,
  TileLayout l,
  int artW,
  int artH,
) async {
  final (boxW, boxH) = l.boxSize;
  final perMm = artW / boxW;
  final margin = (l.sheet.marginMm * perMm).round();
  final pages = <DecodedPixels>[
    for (final s in sheets) await platform.decodeFull(s),
  ];
  final width = [for (var c = 0; c < l.cols; c++) pages[c].width - 2 * margin]
      .reduce((a, b) => a + b);
  final height = [
    for (var r = 0; r < l.rows; r++) pages[r * l.cols].height - 2 * margin,
  ].reduce((a, b) => a + b);
  final poster = Uint8List(width * height * 4);
  var top = 0;
  for (var r = 0; r < l.rows; r++) {
    var left = 0;
    final cellH = pages[r * l.cols].height - 2 * margin;
    for (var c = 0; c < l.cols; c++) {
      final p = pages[r * l.cols + c];
      final cellW = p.width - 2 * margin;
      for (var y = 0; y < cellH; y++) {
        final to = ((top + y) * width + left) * 4;
        final from = ((margin + y) * p.width + margin) * 4;
        poster.setRange(to, to + cellW * 4, p.rgba, from);
      }
      left += cellW;
    }
    top += cellH;
  }
  final x = ((l.artLeft + (l.artW - boxW) / 2) * perMm).round().clamp(
    0,
    width - artW,
  );
  final y = ((l.artTop + (l.artH - boxH) / 2) * perMm).round().clamp(
    0,
    height - artH,
  );
  final art = Uint8List(artW * artH * 4);
  for (var i = 0; i < artH; i++) {
    final from = ((y + i) * width + x) * 4;
    art.setRange(i * artW * 4, (i + 1) * artW * 4, poster, from);
  }
  return art;
}

void main() {
  for (final name in [
    'drawing.png',
    'noise_rgba.png',
    'sideways.jpg',
    'art.webp',
  ]) {
    test('$name: the sheets join into exactly the original', () async {
      final bytes = File('test/fixtures/$name').readAsBytesSync();
      final art = await Artwork.open(bytes, name);
      const sheet = Sheet();
      final artW = sheet.cellW * 1.83;
      final artH = artW / art.aspect;
      final rows = (artH / sheet.cellH).ceil();
      final layout = TileLayout(
        sheet: sheet,
        cols: 2,
        rows: rows,
        artW: artW,
        artH: artH,
        artLeft: 11.3,
        artTop: (rows * sheet.cellH - artH) / 2,
      );
      final sheets = await art.exportPngs(layout);
      expect(sheets, hasLength(2 * rows));

      final original = (await platform.decodeFull(bytes)).rgba;
      for (var i = 0; i < original.length; i += 4) {
        final a = original[i + 3];
        for (var c = 0; c < 3; c++) {
          original[i + c] = ((original[i + c] * a + 255 * (255 - a)) / 255)
              .round();
        }
        original[i + 3] = 255;
      }
      final joined = await join(sheets, layout, art.pixelW, art.pixelH);
      var worst = 0;
      for (var i = 0; i < original.length; i++) {
        final d = (joined[i] - original[i]).abs();
        if (d > worst) worst = d;
      }
      // The comparison above goes through the system's decoder, which may
      // round see-through pixels by one.
      expect(worst, lessThanOrEqualTo(name == 'noise_rgba.png' ? 1 : 0));
      art.dispose();
    });
  }

  test('cut lines cover blank paper only', () async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..drawColor(const ui.Color(0xFFFFFFFF), ui.BlendMode.src)
      ..drawOval(
        const ui.Rect.fromLTRB(230, 60, 700, 1000),
        ui.Paint()..color = const ui.Color(0xFF303030),
      )
      ..drawRect(
        const ui.Rect.fromLTRB(500, 900, 760, 1130),
        ui.Paint()..color = const ui.Color(0xFFF6F6F6),
      );
    final picture = await recorder.endRecording().toImage(900, 1200);
    final png = await picture.toByteData(format: ui.ImageByteFormat.png);
    final art = await Artwork.open(png!.buffer.asUint8List(), 'plant.png');
    const sheet = Sheet();
    for (final angle in [0.0, 17.0, 90.0]) {
      Future<List<DecodedPixels>> export({required bool lines}) async => [
        for (final file in await art.exportPngs(
          TileLayout(
            sheet: sheet,
            cols: 2,
            rows: 2,
            artW: 270,
            artH: 360,
            artLeft: 60,
            artTop: 90,
            angle: angle,
            outline: lines ? art.outline : null,
          ),
        ))
          await platform.decodeFull(file),
      ];
      final plain = await export(lines: false);
      final lined = await export(lines: true);
      for (var i = 0; i < plain.length; i++) {
        final (a, b) = (plain[i], lined[i]);
        final margin = sheet.marginMm * a.width / sheet.pageW;
        var dashes = 0;
        for (var p = 0; p < a.rgba.length; p += 4) {
          if (a.rgba[p] == b.rgba[p]) continue;
          dashes++;
          final x = p ~/ 4 % a.width, y = p ~/ 4 ~/ a.width;
          final border =
              x < margin + 1 ||
              y < margin + 1 ||
              x > a.width - margin - 2 ||
              y > a.height - margin - 2;
          if (!border) expect(a.rgba[p], 255, reason: 'sheet $i, $x, $y');
        }
        expect(dashes, greaterThan(50));
      }
    }
    art.dispose();
  });

  for (final quarters in [1, 2, 3]) {
    for (final name in ['noise_rgba.png', 'sideways.jpg']) {
      test('$name turned ${quarters * 90} degrees keeps every pixel', () async {
        final bytes = File('test/fixtures/$name').readAsBytesSync();
        final art = await Artwork.open(bytes, name);
        const sheet = Sheet();
        final artW = art.aspect > 1 ? 300.0 : 300.0 * art.aspect;
        final artH = artW / art.aspect;
        final layout = TileLayout(
          sheet: sheet,
          cols: 2,
          rows: 2,
          artW: artW,
          artH: artH,
          artLeft: (2 * sheet.cellW - artW) / 2,
          artTop: (2 * sheet.cellH - artH) / 2,
          angle: quarters * 90,
        );
        final original = await platform.decodeFull(bytes);
        final w = original.width, h = original.height;
        final (outW, outH) = quarters.isOdd ? (h, w) : (w, h);
        final joined = await join(
          await art.exportPngs(layout),
          layout,
          outW,
          outH,
        );
        var worst = 0;
        for (var y = 0; y < h; y++) {
          for (var x = 0; x < w; x++) {
            final (tx, ty) = switch (quarters) {
              1 => (h - 1 - y, x),
              2 => (w - 1 - x, h - 1 - y),
              _ => (y, w - 1 - x),
            };
            final from = (y * w + x) * 4, to = (ty * outW + tx) * 4;
            final a = original.rgba[from + 3];
            for (var c = 0; c < 3; c++) {
              final v = (original.rgba[from + c] * a + 255 * (255 - a)) / 255;
              final d = (joined[to + c] - v.round()).abs();
              if (d > worst) worst = d;
            }
          }
        }
        expect(worst, lessThanOrEqualTo(name == 'noise_rgba.png' ? 1 : 0));
        art.dispose();
      });
    }
  }

  test('each file knows its size on paper', () async {
    final bytes = File('test/fixtures/drawing.png').readAsBytesSync();
    final art = await Artwork.open(bytes, 'drawing.png');
    final layout = TileLayout(
      sheet: const Sheet(),
      cols: 1,
      rows: 1,
      artW: 150,
      artH: 150 / art.aspect,
      artLeft: 0,
      artTop: 0,
    );
    for (final sharpen in [0.0, 1.0]) {
      final png = (await art.exportPngs(layout, sharpen: sharpen)).single;
      final d = ByteData.sublistView(png);
      final size = String.fromCharCodes(png).indexOf('pHYs');
      final widthMm = d.getUint32(16) / d.getUint32(size + 4) * 1000;
      final heightMm = d.getUint32(20) / d.getUint32(size + 4) * 1000;
      final pixel = 1000 / d.getUint32(size + 4);
      expect(widthMm, closeTo(210, 2 * pixel));
      expect(heightMm, closeTo(297, 2 * pixel));
    }
    art.dispose();
  });
}
