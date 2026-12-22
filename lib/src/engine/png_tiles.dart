import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'join_marks.dart';
import 'layout.dart';
import 'outline.dart';
import 'pdf_export.dart';
import 'png_file.dart';
import 'png_split.dart';
import 'sharpen.dart';
import 'source_image.dart';
import 'zlib.dart';

/// Cuts the artwork into one PNG per sheet, from A1 row by row.
///
/// The images use the artwork's own pixels: the paper is measured in them, and
/// every cut falls between two of them. So nothing is resized, no pixel is
/// lost, or printed twice outside an overlap, and each file notes how large it is on paper. Only an
/// angle other than a quarter turn makes it redraw the art, see [Turner].
///
/// Give a PNG [source] or [decoded] pixels. [sharpen] works as in [exportPdf].
Future<List<Uint8List>> exportPngs({
  required TileLayout layout,
  PngSource? source,
  DecodedPixels? decoded,
  double sharpen = 0,
}) async {
  return _Cutter(
    layout,
    await _turnedArt(layout, source, decoded, sharpen),
  ).run();
}

/// Whether [layout] keeps the artwork's own pixels when cut into PNGs. Quarter
/// turns only move them. Any other angle has to redraw them.
bool keepsPixels(TileLayout layout) => layout.angle % 90 == 0;

Future<_Rows> _turnedArt(
  TileLayout layout,
  PngSource? source,
  DecodedPixels? decoded,
  double sharpen,
) async {
  final quarters = (layout.angle % 360) ~/ 90;
  if (decoded == null) return _quarterTurns(_fromPng(source!), quarters);
  final factor = sharpenFactor(decoded.width, decoded.height, layout.artW);
  if (!keepsPixels(layout)) {
    final t = Turner(
      decoded.rgba,
      decoded.width,
      decoded.height,
      angle: layout.angle,
      factor: factor ?? 1,
      strength: factor == null ? 0 : sharpen,
    );
    return _drawn(t.width, t.height, t.channels, t.writeRow);
  }
  if (factor == null || sharpen == 0) {
    return _quarterTurns(_fromPixels(decoded), quarters);
  }
  final sideways = quarters.isOdd;
  final s = Sharpener(
    _turnBytes(decoded.rgba, decoded.width, decoded.height, 4, quarters),
    sideways ? decoded.height : decoded.width,
    sideways ? decoded.width : decoded.height,
    factor: factor,
    strength: sharpen,
  );
  return _drawn(
    s.width,
    s.height,
    s.channels,
    (y, row) => s.writeRow(y, row, 0),
  );
}

Future<_Rows> _quarterTurns(_Rows art, int quarters) async {
  if (quarters == 0) return art;
  final stride = art.width * art.pixelBytes;
  final all = Uint8List(stride * art.height);
  var at = 0;
  await for (final row in art.rows) {
    all.setRange(at, at + stride, row);
    at += stride;
  }
  final turned = _turnBytes(
    all,
    art.width,
    art.height,
    art.pixelBytes,
    quarters,
  );
  final (w, h) = quarters.isOdd
      ? (art.height, art.width)
      : (art.width, art.height);
  final line = w * art.pixelBytes;
  return _Rows(
    w,
    h,
    art.channels,
    art.depth,
    Stream.fromIterable([
      for (var y = 0; y < h; y++)
        Uint8List.sublistView(turned, y * line, (y + 1) * line),
    ]),
    art.profile,
  );
}

/// Moves whole pixels of [size] bytes clockwise by [quarters] of a turn.
Uint8List _turnBytes(Uint8List from, int w, int h, int size, int quarters) {
  if (quarters == 0) return from;
  final to = Uint8List(from.length);
  final outW = quarters.isOdd ? h : w, outH = quarters.isOdd ? w : h;
  // Where the first new pixel comes from, and the step to the next one.
  final (start, stepX, stepY) = switch (quarters) {
    1 => ((h - 1) * w, -w, 1),
    2 => (h * w - 1, -1, -w),
    _ => (w - 1, w, -1),
  };
  var o = 0;
  for (var y = 0; y < outH; y++) {
    var i = (start + y * stepY) * size;
    for (var x = 0; x < outW; x++, i += stepX * size) {
      for (var b = 0; b < size; b++) {
        to[o++] = from[i + b];
      }
    }
  }
  return to;
}

/// Artwork as rows from top to bottom, already laid on white paper.
class _Rows {
  _Rows(
    this.width,
    this.height,
    this.channels,
    this.depth,
    this.rows, [
    this.profile,
  ]);

  final int width;
  final int height;

  /// 1 for gray, 3 for colour.
  final int channels;

  /// 8 or 16 bits.
  final int depth;

  /// The same list may be reused for every row.
  final Stream<Uint8List> rows;

  /// Contents of the iCCP chunk.
  final Uint8List? profile;

  int get pixelBytes => channels * depth ~/ 8;
}

class _Cutter {
  _Cutter(this.layout, this.art)
    : perMm = art.width / layout.boxSize.$1,
      _pixel = art.pixelBytes {
    final s = layout.sheet;
    final (boxW, boxH) = layout.boxSize;
    _margin = (s.edgeMm * perMm).round();
    _strip = math.min(_margin, (s.overlapMm / 2 * perMm).round());
    // The drawing's own pixels. Only blank paper outside them may be left out.
    final keep = drawingBox(
      layout.outline ?? fullOutline,
      layout.artW,
      layout.artH,
      layout.angle,
    );
    final x = _place(
      layout.cols,
      s.cellW * perMm,
      art.width,
      (layout.artLeft + (layout.artW - boxW) / 2) * perMm,
      (keep.left + boxW / 2) * perMm,
      (keep.right + boxW / 2) * perMm,
    );
    _cutsX = x.$1;
    _artX = x.$2;
    final y = _place(
      layout.rows,
      s.cellH * perMm,
      art.height,
      (layout.artTop + (layout.artH - boxH) / 2) * perMm,
      (keep.top + boxH / 2) * perMm,
      (keep.bottom + boxH / 2) * perMm,
    );
    _cutsY = y.$1;
    _artY = y.$2;
  }

  final TileLayout layout;
  final _Rows art;

  /// Artwork pixels per printed millimetre.
  final double perMm;
  final int _pixel;
  late final int _margin;

  /// Pixels of a neighbour's part that a sheet prints as well.
  late final int _strip;
  late final List<int> _cutsX, _cutsY;
  late final int _artX, _artY;

  /// Rounds the cuts and the artwork's place to whole pixels. The pixels
  /// between [from] and [to] always stay fully inside.
  static (List<int>, int) _place(
    int n,
    double cell,
    int size,
    double start,
    double from,
    double to,
  ) {
    final first = (from + 1e-6).floor().clamp(0, size - 1);
    final end = (to - 1e-6).ceil().clamp(first + 1, size);
    final cuts = [for (var i = 0; i <= n; i++) (i * cell).round()];
    cuts[n] = math.max(cuts[n], end - first);
    return (cuts, start.round().clamp(-first, cuts[n] - end));
  }

  Future<List<Uint8List>> run() async {
    final out = <Uint8List>[];
    final rows = StreamIterator(art.rows);
    var read = 0;
    // A row of sheets starts with the last pixels of the one above it, so those
    // are kept.
    final kept = List<Uint8List?>.filled(2 * _strip, null);
    final marks = [
      for (final mark in placeJoinMarks(layout)) _Stamp(mark, perMm),
    ];
    final sinceBreak = Stopwatch()..start();
    final cut = math.max(1, (0.3 * perMm).round());
    final dash = math.max(2, (cutDashMm * perMm).round());
    try {
      for (var r = 0; r < layout.rows; r++) {
        final cellH = _cutsY[r + 1] - _cutsY[r];
        final pageH = cellH + 2 * _margin;
        final pages = [
          for (var c = 0; c < layout.cols; c++)
            _Page(
              _cutsX[c + 1] - _cutsX[c] + 2 * _margin,
              _pixel,
              _piece(c, r),
              [
                for (final stamp in marks)
                  if (stamp.mark.isOn(c, r))
                    (
                      stamp,
                      _margin + _across(stamp.mark) - _cutsX[c],
                      _margin + _down(stamp.mark) - _cutsY[r],
                    ),
              ],
              from: _margin - (c > 0 ? _strip : 0),
              to:
                  _margin +
                  _cutsX[c + 1] -
                  _cutsX[c] +
                  (c < layout.cols - 1 ? _strip : 0),
            ),
        ];
        for (var y = 0; y < pageH; y++) {
          final row = _cutsY[r] + y - _margin - _artY;
          final inCell =
              y >= _margin - (r > 0 ? _strip : 0) &&
              y < _margin + cellH + (r < layout.rows - 1 ? _strip : 0);
          final hasArt = inCell && row >= 0 && row < art.height;
          // Rows of blank paper above the first sheet are passed over.
          while (hasArt && read <= row) {
            if (!await rows.moveNext()) throw _incomplete;
            if (kept.isNotEmpty) {
              final i = read % kept.length;
              (kept[i] ??= Uint8List(
                rows.current.length,
              )).setAll(0, rows.current);
            }
            read++;
          }
          for (var c = 0; c < layout.cols; c++) {
            final page = pages[c]..clear();
            if (hasArt) {
              final offset = _cutsX[c] - _margin;
              final from = math.max(page.from + offset, _artX);
              final to = math.min(page.to + offset, _artX + art.width);
              if (from < to) {
                page.copy(
                  row == read - 1 ? rows.current : kept[row % kept.length]!,
                  from - _artX,
                  from - offset,
                  to - from,
                );
              }
            }
            page.addCutLines(y, cut, dash);
            if (inCell) page.addMarks(y, art.depth == 16);
            await page.write();
          }
          // Lets a browser draw its progress ring now and then.
          if (sinceBreak.elapsedMilliseconds > 250) {
            await Future<void>.delayed(Duration.zero);
            sinceBreak.reset();
          }
        }
        for (final page in pages) {
          out.add(
            pngFile(
              width: page.width,
              height: pageH,
              depth: art.depth,
              channels: art.channels,
              data: await page.close(),
              profile: art.profile,
              // So that "actual size" is right when printing.
              pixelsPerMetre: (perMm * 1000).round(),
            ),
          );
        }
      }
      // Reads to the end, which is where a damaged file is noticed.
      while (await rows.moveNext()) {
        read++;
      }
      if (read != art.height) throw _incomplete;
    } finally {
      await rows.cancel();
    }
    return out;
  }

  /// Where the middle of a mark is. On the join itself it is exactly there.
  int _across(JoinMark m) =>
      m.upright ? _cutsX[m.col + 1] : (m.x * perMm).round();
  int _down(JoinMark m) =>
      m.upright ? (m.y * perMm).round() : _cutsY[m.row + 1];

  /// The piece to cut out of a page, in its pixels.
  ({int left, int top, int right, int bottom})? _piece(int col, int row) {
    final p = layout.cutPiece(col, row);
    if (p == null) return null;
    final s = layout.sheet;
    int place(double mm, double cell, int pixels) =>
        _margin +
        (mm >= cell
            ? pixels + ((mm - cell) * perMm).round()
            : (mm * perMm).round());
    final w = _cutsX[col + 1] - _cutsX[col], h = _cutsY[row + 1] - _cutsY[row];
    return (
      left: place(p.left, s.cellW, w),
      top: place(p.top, s.cellH, h),
      right: place(p.right, s.cellW, w),
      bottom: place(p.bottom, s.cellH, h),
    );
  }
}

/// One PNG that is being written.
class _Page {
  _Page(
    this.width,
    this._pixel,
    this._piece,
    this._stamps, {
    required this.from,
    required this.to,
  }) : _row = Uint8List(width * _pixel),
       _line = Uint8List(width * _pixel + 1);

  final int width;
  final int _pixel;
  final ({int left, int top, int right, int bottom})? _piece;

  /// Marks with the place of their middle on this page.
  final List<(_Stamp, int, int)> _stamps;

  /// The columns that show art.
  final int from, to;
  final Uint8List _row, _line;
  final _packer = RowPacker();

  void clear() => _row.fillRange(0, _row.length, 255);

  void copy(Uint8List art, int from, int to, int count) =>
      _row.setRange(to * _pixel, (to + count) * _pixel, art, from * _pixel);

  /// Adds row [y] of the dashes around the piece. They lie just outside it, on
  /// blank paper or in the white border, so they cover no art.
  void addCutLines(int y, int thick, int dash) {
    final p = _piece;
    if (p == null) return;
    if (y >= p.top && y < p.bottom && (y - p.top) ~/ dash % 2 == 0) {
      _dash(p.left - thick, p.left);
      _dash(p.right, p.right + thick);
    }
    if (y >= p.top - thick && y < p.top ||
        y >= p.bottom && y < p.bottom + thick) {
      for (var x = p.left; x < p.right; x += 2 * dash) {
        _dash(x, math.min(x + dash, p.right));
      }
    }
  }

  /// Adds row [y] of the marks. They only ever darken the art, or on dark art
  /// lighten it, so lines below them stay visible.
  void addMarks(int y, bool wide) {
    for (final (stamp, x, middle) in _stamps) {
      final line = y - middle + stamp.reach;
      if (line < 0 || line >= stamp.side) continue;
      for (var i = 0; i < stamp.side; i++) {
        final at = x - stamp.reach + i;
        final cover = stamp.cover[line * stamp.side + i];
        if (cover == 0 || at < from || at >= to) continue;
        final dark = stamp.mark.tone == 1;
        final v = dark ? cover : 255 - (cover * (1 - stamp.mark.tone)).round();
        for (var b = at * _pixel; b < (at + 1) * _pixel; b += wide ? 2 : 1) {
          if (dark ? v <= _row[b] : v >= _row[b]) continue;
          _row[b] = v;
          if (wide) _row[b + 1] = v;
        }
      }
    }
  }

  void _dash(int from, int to) {
    from = math.max(0, from);
    to = math.min(to, width);
    if (from < to) _row.fillRange(from * _pixel, to * _pixel, 95);
  }

  Future<void> write() {
    // PNG's "Sub" filter: each byte is the step from the pixel before it.
    _line[0] = 1;
    for (var i = 0; i < _pixel; i++) {
      _line[i + 1] = _row[i];
    }
    for (var i = _pixel; i < _row.length; i++) {
      _line[i + 1] = _row[i] - _row[i - _pixel];
    }
    return _packer.add(_line);
  }

  Future<Uint8List> close() => _packer.close();
}

/// A mark drawn in pixels: how much of each one its lines cover, up to 255.
class _Stamp {
  _Stamp(this.mark, double perMm)
    : reach = (JoinMark.reachMm * perMm).ceil() + 1 {
    cover = Uint8List(side * side);
    final half = math.max(1.0, JoinMark.lineMm * perMm) / 2;
    for (final (x1, y1, x2, y2) in mark.lines) {
      final ax = x1 * perMm + reach, ay = y1 * perMm + reach;
      final dx = (x2 - x1) * perMm, dy = (y2 - y1) * perMm;
      final length = dx * dx + dy * dy;
      int low(double a, double d) =>
          (math.min(a, a + d) - half - 1).floor().clamp(0, side - 1);
      int high(double a, double d) =>
          (math.max(a, a + d) + half + 1).ceil().clamp(0, side - 1);
      for (var y = low(ay, dy); y <= high(ay, dy); y++) {
        for (var x = low(ax, dx); x <= high(ax, dx); x++) {
          final t = ((x + 0.5 - ax) * dx + (y + 0.5 - ay) * dy) / length;
          final along = t.clamp(0.0, 1.0);
          final ex = x + 0.5 - ax - along * dx, ey = y + 0.5 - ay - along * dy;
          final v = (half + 0.5 - math.sqrt(ex * ex + ey * ey)).clamp(0.0, 1.0);
          final i = y * side + x;
          cover[i] = math.max(cover[i], (v * 255).round());
        }
      }
    }
  }

  final JoinMark mark;

  /// From its middle to its edge.
  final int reach;
  int get side => 2 * reach + 1;
  late final Uint8List cover;
}

const _incomplete = ImageProblem('This PNG is incomplete. Export it again.');

_Rows _fromPixels(DecodedPixels px) {
  Stream<Uint8List> rows() async* {
    final row = Uint8List(px.width * 3);
    var at = 0;
    for (var y = 0; y < px.height; y++) {
      for (var x = 0, o = 0; x < px.width; x++, at += 4) {
        final a = px.rgba[at + 3];
        for (var c = 0; c < 3; c++) {
          row[o++] = _onWhite(px.rgba[at + c], a, 255);
        }
      }
      yield row;
    }
  }

  return _Rows(px.width, px.height, 3, 8, rows());
}

/// Artwork that [write] draws row by row.
_Rows _drawn(
  int width,
  int height,
  int channels,
  void Function(int y, Uint8List row) write,
) {
  Stream<Uint8List> rows() async* {
    final row = Uint8List(width * channels);
    for (var y = 0; y < height; y++) {
      write(y, row);
      yield row;
    }
  }

  return _Rows(width, height, channels, 8, rows());
}

/// Reads the stored samples themselves, so 16-bit art and colour profiles come
/// through unchanged.
_Rows _fromPng(PngSource s) => _Rows(
  s.pixelW,
  s.pixelH,
  s.colorType == 3 ? 3 : s.colorChannels,
  s.bitDepth == 16 ? 16 : 8,
  _pngRows(s),
  s.packedIcc,
);

Stream<Uint8List> _pngRows(PngSource s) async* {
  final samples = s.colorChannels + (s.hasAlphaChannel ? 1 : 0);
  final bits = samples * s.bitDepth;
  final stride = (s.pixelW * bits + 7) ~/ 8;
  final step = math.max(1, bits ~/ 8);
  final line = Uint8List(stride + 1);
  var row = Uint8List(stride), above = Uint8List(stride);
  final paper = _paperRow(s);
  var fill = 0, done = 0;
  try {
    await for (final chunk in inflateParts(s.dataChunks)) {
      var at = 0;
      while (at < chunk.length && done < s.pixelH) {
        final n = math.min(chunk.length - at, line.length - fill);
        line.setRange(fill, fill + n, chunk, at);
        fill += n;
        at += n;
        if (fill < line.length) break;
        _unfilter(line, row, above, step);
        yield paper(row);
        final spare = above;
        above = row;
        row = spare;
        fill = 0;
        done++;
      }
    }
  } on FormatException {
    throw const ImageProblem('This PNG is damaged. Export it again.');
  }
  if (done != s.pixelH) throw _incomplete;
}

void _unfilter(Uint8List line, Uint8List row, Uint8List above, int step) {
  switch (line[0]) {
    case 0:
      row.setRange(0, row.length, line, 1);
    case 1:
      row.setRange(0, math.min(step, row.length), line, 1);
      for (var i = step; i < row.length; i++) {
        row[i] = line[i + 1] + row[i - step];
      }
    case 2:
      for (var i = 0; i < row.length; i++) {
        row[i] = line[i + 1] + above[i];
      }
    case 3:
      for (var i = 0; i < row.length; i++) {
        final left = i >= step ? row[i - step] : 0;
        row[i] = line[i + 1] + ((left + above[i]) >> 1);
      }
    case 4:
      for (var i = 0; i < row.length; i++) {
        final left = i >= step ? row[i - step] : 0;
        final corner = i >= step ? above[i - step] : 0;
        row[i] = line[i + 1] + paeth(left, above[i], corner);
      }
    default:
      throw const ImageProblem('This PNG is damaged. Export it again.');
  }
}

/// Turns stored samples into plain gray or colour on white paper.
Uint8List Function(Uint8List row) _paperRow(PngSource s) {
  final n = s.colorChannels;
  final t = s.transparency;
  if (s.colorType == 3) {
    final out = Uint8List(s.pixelW * 3);
    final colors = Uint8List(256 * 3);
    final palette = s.palette!;
    for (var i = 0; i < math.min(palette.length, colors.length); i++) {
      final alpha = t != null && i ~/ 3 < t.length ? t[i ~/ 3] : 255;
      colors[i] = _onWhite(palette[i], alpha, 255);
    }
    return (row) {
      for (var x = 0, o = 0; x < s.pixelW; x++) {
        final at = _sample(row, x, s.bitDepth) * 3;
        out[o++] = colors[at];
        out[o++] = colors[at + 1];
        out[o++] = colors[at + 2];
      }
      return out;
    };
  }

  // One exact colour can be marked as see-through.
  final key = t == null || s.hasAlphaChannel
      ? null
      : [for (var c = 0; c < n; c++) t[c * 2] << 8 | t[c * 2 + 1]];
  if (s.bitDepth < 8) {
    final out = Uint8List(s.pixelW);
    final top = (1 << s.bitDepth) - 1;
    return (row) {
      for (var x = 0; x < s.pixelW; x++) {
        final v = _sample(row, x, s.bitDepth);
        out[x] = key != null && v == key[0] ? 255 : v * 255 ~/ top;
      }
      return out;
    };
  }
  if (!s.hasAlphaChannel && key == null) return (row) => row;

  final wide = s.bitDepth == 16;
  final size = wide ? 2 : 1;
  final top = wide ? 65535 : 255;
  final inStep = (n + (s.hasAlphaChannel ? 1 : 0)) * size;
  final out = Uint8List(s.pixelW * n * size);
  int read(Uint8List row, int at) =>
      wide ? row[at] << 8 | row[at + 1] : row[at];
  return (row) {
    for (var x = 0, i = 0, o = 0; x < s.pixelW; x++, i += inStep) {
      var alpha = top;
      if (key == null) {
        alpha = read(row, i + n * size);
      } else {
        var same = true;
        for (var c = 0; c < n; c++) {
          if (read(row, i + c * size) != key[c]) same = false;
        }
        if (same) alpha = 0;
      }
      for (var c = 0; c < n; c++) {
        final v = _onWhite(read(row, i + c * size), alpha, top);
        if (wide) out[o++] = v >> 8;
        out[o++] = v;
      }
    }
    return out;
  };
}

int _sample(Uint8List row, int x, int bits) {
  if (bits == 8) return row[x];
  final per = 8 ~/ bits;
  final shift = 8 - bits * (x % per + 1);
  return (row[x ~/ per] >> shift) & ((1 << bits) - 1);
}

int _onWhite(int v, int alpha, int top) =>
    alpha == top ? v : (v * alpha + top * (top - alpha) + top ~/ 2) ~/ top;
