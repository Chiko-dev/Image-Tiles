import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'layout.dart';
import 'pdf_export.dart';
import 'png_split.dart';
import 'sharpen.dart';
import 'source_image.dart';
import 'zlib.dart';

/// Cuts the artwork into one PNG per sheet, from A1 row by row.
///
/// The images use the artwork's own pixels: the paper is measured in them, and
/// every cut falls between two of them. So nothing is resized, no pixel is
/// lost or printed twice, and each file notes how large it is on paper.
///
/// Give a PNG [source] or [decoded] pixels. [sharpen] works as in [exportPdf].
Future<List<Uint8List>> exportPngs({
  required TileLayout layout,
  PngSource? source,
  DecodedPixels? decoded,
  double sharpen = 0,
}) async {
  final factor = sharpen > 0 && decoded != null
      ? sharpenFactor(decoded.width, decoded.height, layout.artW)
      : null;
  final art = decoded == null
      ? _fromPng(source!)
      : factor == null
      ? _fromPixels(decoded)
      : _fromSharpener(
          Sharpener(
            decoded.rgba,
            decoded.width,
            decoded.height,
            factor: factor,
            strength: sharpen,
          ),
        );
  return _Cutter(layout, art).run();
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
    : perMm = art.width / layout.artW,
      _pixel = art.pixelBytes {
    final s = layout.sheet;
    _margin = (s.marginMm * perMm).round();
    final x = _place(
      layout.cols,
      s.cellW * perMm,
      art.width,
      layout.artLeft * perMm,
    );
    _cutsX = x.$1;
    _artX = x.$2;
    final y = _place(
      layout.rows,
      s.cellH * perMm,
      art.height,
      layout.artTop * perMm,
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
  late final List<int> _cutsX, _cutsY;
  late final int _artX, _artY;

  /// Rounds the cuts and the artwork's place to whole pixels. The artwork
  /// always stays fully inside.
  static (List<int>, int) _place(int n, double cell, int size, double start) {
    final cuts = [for (var i = 0; i <= n; i++) (i * cell).round()];
    cuts[n] = math.max(cuts[n], size);
    return (cuts, start.round().clamp(0, cuts[n] - size));
  }

  Future<List<Uint8List>> run() async {
    final out = <Uint8List>[];
    final rows = StreamIterator(art.rows);
    final sinceBreak = Stopwatch()..start();
    final marks = layout.count > 1 && layout.sheet.marginMm >= 4;
    final gap = perMm.ceil();
    try {
      for (var r = 0; r < layout.rows; r++) {
        final cellH = _cutsY[r + 1] - _cutsY[r];
        final pageH = cellH + 2 * _margin;
        final pages = [
          for (var c = 0; c < layout.cols; c++)
            _Page(_cutsX[c + 1] - _cutsX[c] + 2 * _margin, _pixel),
        ];
        for (var y = 0; y < pageH; y++) {
          final row = _cutsY[r] + y - _margin - _artY;
          final inCell = y >= _margin && y < _margin + cellH;
          final hasArt = inCell && row >= 0 && row < art.height;
          if (hasArt && !await rows.moveNext()) throw _incomplete;
          for (var c = 0; c < layout.cols; c++) {
            final page = pages[c]..clear();
            if (hasArt) {
              final from = math.max(_cutsX[c], _artX);
              final to = math.min(_cutsX[c + 1], _artX + art.width);
              if (from < to) {
                page.copy(
                  rows.current,
                  from - _artX,
                  _margin + from - _cutsX[c],
                  to - from,
                );
              }
            }
            if (marks && !inCell) {
              final right = page.width - _margin;
              if (y == _margin - 1 || y == _margin + cellH) {
                page
                  ..line(0, _margin - gap)
                  ..line(right + gap, page.width);
              }
              if (y < _margin - gap || y >= _margin + cellH + gap) {
                page
                  ..line(_margin - 1, _margin)
                  ..line(right, right + 1);
              }
            }
            await page.write();
          }
          // Lets a browser draw its progress ring now and then.
          if (sinceBreak.elapsedMilliseconds > 250) {
            await Future<void>.delayed(Duration.zero);
            sinceBreak.reset();
          }
        }
        for (final page in pages) {
          out.add(_file(page.width, pageH, await page.close()));
        }
      }
      // Reads to the end, which is where a damaged file is noticed.
      if (await rows.moveNext()) throw _incomplete;
    } finally {
      await rows.cancel();
    }
    return out;
  }

  Uint8List _file(int width, int height, Uint8List data) {
    final out = BytesBuilder(copy: false)
      ..add(Uint8List.fromList(const [0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10]));
    void chunk(String name, Uint8List body) {
      final head = Uint8List(8)..setRange(4, 8, name.codeUnits);
      ByteData.sublistView(head).setUint32(0, body.length);
      final crc = _crc(body, _crc(Uint8List.sublistView(head, 4)));
      final tail = Uint8List(4);
      ByteData.sublistView(tail).setUint32(0, crc ^ 0xFFFFFFFF);
      out
        ..add(head)
        ..add(body)
        ..add(tail);
    }

    final header = Uint8List(13);
    ByteData.sublistView(header)
      ..setUint32(0, width)
      ..setUint32(4, height)
      ..setUint8(8, art.depth)
      ..setUint8(9, art.channels == 1 ? 0 : 2);
    chunk('IHDR', header);
    if (art.profile != null) chunk('iCCP', art.profile!);
    // Pixels per metre, so that "actual size" is right when printing.
    final perMetre = (perMm * 1000).round();
    final size = Uint8List(9);
    ByteData.sublistView(size)
      ..setUint32(0, perMetre)
      ..setUint32(4, perMetre)
      ..setUint8(8, 1);
    chunk('pHYs', size);
    chunk('IDAT', data);
    chunk('IEND', Uint8List(0));
    return out.takeBytes();
  }
}

/// One PNG that is being written.
class _Page {
  _Page(this.width, this._pixel)
    : _row = Uint8List(width * _pixel),
      _line = Uint8List(width * _pixel + 1);

  final int width;
  final int _pixel;
  final Uint8List _row, _line;
  final _packer = RowPacker();

  void clear() => _row.fillRange(0, _row.length, 255);

  void copy(Uint8List art, int from, int to, int count) =>
      _row.setRange(to * _pixel, (to + count) * _pixel, art, from * _pixel);

  /// Part of a gray trim mark.
  void line(int from, int to) {
    if (from < to) _row.fillRange(from * _pixel, to * _pixel, 115);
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

_Rows _fromSharpener(Sharpener s) {
  Stream<Uint8List> rows() async* {
    final row = Uint8List(s.width * s.channels);
    for (var y = 0; y < s.height; y++) {
      s.writeRow(y, row, 0);
      yield row;
    }
  }

  return _Rows(s.width, s.height, s.channels, 8, rows());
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

final _crcTable = () {
  final table = Uint32List(256);
  for (var i = 0; i < 256; i++) {
    var c = i;
    for (var k = 0; k < 8; k++) {
      c = c.isOdd ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
    }
    table[i] = c;
  }
  return table;
}();

/// Running CRC-32, before its final inversion.
int _crc(Uint8List data, [int crc = 0xFFFFFFFF]) {
  final table = _crcTable;
  var c = crc;
  for (var i = 0; i < data.length; i++) {
    c = table[(c ^ data[i]) & 0xFF] ^ (c >>> 8);
  }
  return c;
}
