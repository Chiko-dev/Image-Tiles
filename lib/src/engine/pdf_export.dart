import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'join_marks.dart';
import 'layout.dart';
import 'png_split.dart';
import 'sharpen.dart';
import 'source_image.dart';
import 'zlib.dart';

/// Pixels from the platform decoder, for formats PDF cannot hold directly.
class DecodedPixels {
  const DecodedPixels(this.width, this.height, this.rgba);
  final int width;
  final int height;

  /// Straight (not premultiplied) RGBA, 8 bits per channel.
  final Uint8List rgba;
}

/// Writes one PDF page per sheet, in actual size.
///
/// The artwork is stored once, at full resolution, and every page shows it
/// through its own window. Nothing is cropped, resized or recompressed, so the
/// sheets cannot differ from the original or from each other.
///
/// Give either a [source] or, for other formats, [decoded] pixels.
///
/// The one exception is [sharpen], from 0 (off) to 1, which people turn on
/// themselves. It redraws [decoded] pixels with firmer edges for a big print.
Future<Uint8List> exportPdf({
  required TileLayout layout,
  SourceImage? source,
  DecodedPixels? decoded,
  double sharpen = 0,
}) async {
  final pdf = _PdfFile();
  final factor = sharpen > 0 && decoded != null
      ? sharpenFactor(decoded.width, decoded.height, layout.artW)
      : null;
  if (factor != null) {
    final image = await _addSharpened(pdf, decoded!, factor, sharpen);
    _addPages(pdf, layout, image, 1);
    return pdf.finish();
  }
  final image = switch (source) {
    JpegSource s => await _addJpeg(pdf, s),
    PngSource s => await _addPng(pdf, s),
    null => await _addPixels(pdf, decoded!),
  };
  _addPages(pdf, layout, image, source?.orientation ?? 1);
  return pdf.finish();
}

Future<int> _addJpeg(_PdfFile pdf, JpegSource s) async {
  final fallback = switch (s.components) {
    1 => '/DeviceGray',
    3 => '/DeviceRGB',
    _ => '/DeviceCMYK',
  };
  final space = await _colorSpace(pdf, s.icc, s.components, fallback);
  final decode = s.inverted ? '/Decode [1 0 1 0 1 0 1 0] ' : '';
  return pdf.addStream(
    _imageDict(s.pixelW, s.pixelH, space, 8, '$decode/Filter /DCTDecode'),
    [s.bytes],
  );
}

Future<int> _addPng(_PdfFile pdf, PngSource s) async {
  final fallback = s.colorChannels == 1 ? '/DeviceGray' : '/DeviceRGB';
  var space = await _colorSpace(
    pdf,
    await s.readIcc(),
    s.colorType == 3 ? 3 : s.colorChannels,
    s.colorType == 3 ? '/DeviceRGB' : fallback,
  );
  if (s.colorType == 3) {
    final colors = s.palette!.length ~/ 3;
    space = '[/Indexed $space ${colors - 1} <${_hex(s.palette!)}>]';
  }
  String filter(int channels) =>
      '/Filter /FlateDecode /DecodeParms '
      '<</Predictor 15 /Colors $channels /BitsPerComponent ${s.bitDepth} '
      '/Columns ${s.pixelW}>>';

  if (s.hasAlphaChannel) {
    final (color, alpha) = await PngAlphaSplitter(s).run();
    var mask = '';
    if (alpha != null) {
      final id = pdf.addStream(
        _imageDict(s.pixelW, s.pixelH, '/DeviceGray', s.bitDepth, filter(1)),
        [alpha],
      );
      mask = '/SMask $id 0 R ';
    }
    return pdf.addStream(
      _imageDict(
        s.pixelW,
        s.pixelH,
        space,
        s.bitDepth,
        '$mask${filter(s.colorChannels)}',
      ),
      [color],
    );
  }

  final keyed = await _keyedTransparency(pdf, s);
  return pdf.addStream(
    _imageDict(
      s.pixelW,
      s.pixelH,
      space,
      s.bitDepth,
      '$keyed${filter(s.colorChannels)}',
    ),
    s.dataChunks,
  );
}

/// Transparency for PNGs without an alpha channel (the tRNS chunk).
Future<String> _keyedTransparency(_PdfFile pdf, PngSource s) async {
  final t = s.transparency;
  if (t == null) return '';
  if (s.colorType != 3) {
    // One exact colour is see-through.
    final d = ByteData.sublistView(t);
    final keys = [for (var i = 0; i < s.colorChannels; i++) d.getUint16(i * 2)];
    return '/Mask [${keys.map((k) => '$k $k').join(' ')}] ';
  }
  // Each palette entry has its own opacity: the same pixel data read through
  // an opacity table instead of a colour table. A soft mask must be plain
  // gray, so the table is applied here.
  final rows = await _unfilterIndexed(s);
  final alpha = Uint8List(s.pixelW * s.pixelH);
  final perByte = 8 ~/ s.bitDepth;
  final stride = (s.pixelW * s.bitDepth + 7) ~/ 8;
  final valueMask = (1 << s.bitDepth) - 1;
  for (var y = 0; y < s.pixelH; y++) {
    for (var x = 0; x < s.pixelW; x++) {
      final byte = rows[y * stride + x ~/ perByte];
      final shift = 8 - s.bitDepth * (x % perByte + 1);
      final index = (byte >> shift) & valueMask;
      alpha[y * s.pixelW + x] = index < t.length ? t[index] : 255;
    }
  }
  final packed = await deflate(alpha);
  final id = pdf.addStream(
    _imageDict(s.pixelW, s.pixelH, '/DeviceGray', 8, '/Filter /FlateDecode'),
    [packed],
  );
  return '/SMask $id 0 R ';
}

Future<Uint8List> _unfilterIndexed(PngSource s) async {
  final all = BytesBuilder(copy: false);
  await inflateParts(s.dataChunks).forEach(all.add);
  final data = all.takeBytes();
  final stride = (s.pixelW * s.bitDepth + 7) ~/ 8;
  if (data.length < (stride + 1) * s.pixelH) {
    throw const ImageProblem('This PNG is incomplete. Export it again.');
  }
  final out = Uint8List(stride * s.pixelH);
  for (var y = 0; y < s.pixelH; y++) {
    final filter = data[y * (stride + 1)];
    for (var x = 0; x < stride; x++) {
      final at = y * stride + x;
      final a = x > 0 ? out[at - 1] : 0;
      final b = y > 0 ? out[at - stride] : 0;
      final c = x > 0 && y > 0 ? out[at - stride - 1] : 0;
      out[at] =
          data[y * (stride + 1) + 1 + x] +
          switch (filter) {
            1 => a,
            2 => b,
            3 => (a + b) >> 1,
            4 => paeth(a, b, c),
            _ => 0,
          };
    }
  }
  return out;
}

Future<int> _addPixels(_PdfFile pdf, DecodedPixels px) async {
  final n = px.width * px.height;
  final rgb = Uint8List(n * 3);
  final alpha = Uint8List(n);
  var opaque = true;
  for (var i = 0, r = 0, c = 0; i < n; i++) {
    rgb[c++] = px.rgba[r++];
    rgb[c++] = px.rgba[r++];
    rgb[c++] = px.rgba[r++];
    final a = px.rgba[r++];
    alpha[i] = a;
    if (a != 255) opaque = false;
  }
  var mask = '';
  if (!opaque) {
    final packed = await deflate(alpha);
    final id = pdf.addStream(
      _imageDict(px.width, px.height, '/DeviceGray', 8, '/Filter /FlateDecode'),
      [packed],
    );
    mask = '/SMask $id 0 R ';
  }
  final packed = await deflate(rgb);
  return pdf.addStream(
    _imageDict(
      px.width,
      px.height,
      '/DeviceRGB',
      8,
      '$mask/Filter /FlateDecode',
    ),
    [packed],
  );
}

/// Works in strips, because the finished picture can be hundreds of megabytes.
Future<int> _addSharpened(
  _PdfFile pdf,
  DecodedPixels px,
  double factor,
  double strength,
) async {
  final s = Sharpener(
    px.rgba,
    px.width,
    px.height,
    factor: factor,
    strength: strength,
  );
  final n = s.channels;
  final stride = s.width * n;
  final row = Uint8List(stride);
  final packer = Deflater();
  final sinceBreak = Stopwatch()..start();
  const strip = 64;
  for (var top = 0; top < s.height; top += strip) {
    final rows = math.min(strip, s.height - top);
    // PNG "Sub" rows: each value is the step from its neighbour, which packs
    // far smaller than the values themselves.
    final block = Uint8List(rows * (stride + 1));
    for (var y = 0, o = 0; y < rows; y++) {
      s.writeRow(top + y, row, 0);
      block[o++] = 1;
      for (var i = 0; i < n; i++) {
        block[o++] = row[i];
      }
      for (var i = n; i < stride; i++) {
        block[o++] = row[i] - row[i - n];
      }
    }
    await packer.add(block);
    // Lets a browser draw its progress ring now and then.
    if (sinceBreak.elapsedMilliseconds > 250) {
      await Future<void>.delayed(Duration.zero);
      sinceBreak.reset();
    }
  }
  return pdf.addStream(
    _imageDict(
      s.width,
      s.height,
      n == 1 ? '/DeviceGray' : '/DeviceRGB',
      8,
      '/Filter /FlateDecode /DecodeParms '
      '<</Predictor 15 /Colors $n /BitsPerComponent 8 /Columns ${s.width}>>',
    ),
    [await packer.close()],
  );
}

String _imageDict(int w, int h, String space, int bits, String rest) =>
    '/Type /XObject /Subtype /Image /Width $w /Height $h /ColorSpace $space '
    '/BitsPerComponent $bits /Interpolate true $rest';

/// Keeps the artwork's own colour profile (Display P3 on an iPad, for example).
Future<String> _colorSpace(
  _PdfFile pdf,
  Uint8List? icc,
  int channels,
  String fallback,
) async {
  if (icc == null) return fallback;
  final packed = await deflate(icc);
  final id = pdf.addStream(
    '/N $channels /Alternate $fallback /Filter /FlateDecode',
    [packed],
  );
  return '[/ICCBased $id 0 R]';
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

const _ptPerMm = 72 / 25.4;

// Adding zero turns -0 into 0.
String _pt(double mm) => (mm * _ptPerMm + 0.0).toStringAsFixed(5);

void _addPages(_PdfFile pdf, TileLayout l, int image, int orientation) {
  final s = l.sheet;
  final font = pdf.addObject(
    '<</Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding>>',
  );
  final parent = pdf.reserve();
  final pages = <int>[];
  final marks = placeJoinMarks(l);
  for (var row = 0; row < l.rows; row++) {
    for (var col = 0; col < l.cols; col++) {
      final (left, top) = l.artOnPage(col, row);
      final (c, sn) = turn(l.angle);
      final x = left + l.artW / 2;
      final y = s.pageH - top - l.artH / 2;
      final extra = l.extra(col, row);
      final window =
          '${_pt(s.edgeMm - extra.left)} ${_pt(s.edgeMm - extra.bottom)} '
          '${_pt(s.cellW + extra.left + extra.right)} '
          '${_pt(s.cellH + extra.top + extra.bottom)} re W n';
      final content = StringBuffer()
        ..writeln('q')
        ..writeln(window)
        ..writeln(
          '${_pt(l.artW * c)} ${_pt(-l.artW * sn)} '
          '${_pt(l.artH * sn)} ${_pt(l.artH * c)} '
          '${_pt(x - (l.artW * c + l.artH * sn) / 2)} '
          '${_pt(y + (l.artW * sn - l.artH * c) / 2)} cm',
        )
        ..writeln('${_orient(orientation)} cm /Art Do')
        ..writeln('Q');
      _addCutLines(content, l, col, row);
      final here = marks.where((m) => m.isOn(col, row));
      if (here.isNotEmpty) {
        content.writeln('q $window');
        for (final mark in here) {
          _addMark(content, l, col, row, mark);
        }
        content.writeln('Q');
      }
      if (l.count > 1 && s.marginMm >= 4) _addLabel(content, l, col, row);
      final bytes = ascii.encode(content.toString());
      final stream = pdf.addStream('', [bytes]);
      pages.add(
        pdf.addObject(
          '<</Type /Page /Parent $parent 0 R '
          '/MediaBox [0 0 ${_pt(s.pageW)} ${_pt(s.pageH)}] '
          '/Resources <</XObject <</Art $image 0 R>> /Font <</F $font 0 R>>>> '
          '/Contents $stream 0 R>>',
        ),
      );
    }
  }
  pdf.addObject(
    '<</Type /Pages /Count ${pages.length} /Kids [${pages.map((p) => '$p 0 R').join(' ')}]>>',
    parent,
  );
  // PrintScaling None makes "actual size" the default in viewers that obey it.
  pdf.root = pdf.addObject(
    '<</Type /Catalog /Pages $parent 0 R '
    '/ViewerPreferences <</PrintScaling /None>>>>',
  );
}

/// Turns the stored picture upright, following its EXIF orientation. Without
/// this a phone photo would come out of the printer on its side.
String _orient(int orientation) => switch (orientation) {
  2 => '-1 0 0 1 1 0',
  3 => '-1 0 0 -1 1 1',
  4 => '1 0 0 -1 0 1',
  5 => '0 -1 -1 0 1 1',
  6 => '0 -1 1 0 0 1',
  7 => '0 1 1 0 0 0',
  8 => '0 1 -1 0 1 0',
  _ => '1 0 0 1 0 0',
};

/// Length of a cut line's dashes and of the gaps between them.
const cutDashMm = 4.0;

/// Dashes around the part of the drawing on this sheet. They lie just outside
/// it, on blank paper or in the white border, so they cover no art. Where sheets
/// overlap they may run over the repeated strip, on the side that is cut away.
void _addCutLines(StringBuffer out, TileLayout l, int col, int row) {
  final piece = l.cutPiece(col, row);
  if (piece == null) return;
  const width = 0.3;
  final s = l.sheet;
  final left = s.edgeMm + piece.left - width / 2;
  final right = s.edgeMm + piece.right + width / 2;
  final top = s.pageH - s.edgeMm - piece.top + width / 2;
  final bottom = s.pageH - s.edgeMm - piece.bottom - width / 2;
  out
    ..writeln('q 0.35 G ${_pt(width)} w')
    ..writeln('[${_pt(cutDashMm)} ${_pt(cutDashMm)}] 0 d');
  for (final (x1, y1, x2, y2) in [
    (left, top, right, top),
    (left, bottom, right, bottom),
    (left, top, left, bottom),
    (right, top, right, bottom),
  ]) {
    out.writeln('${_pt(x1)} ${_pt(y1)} m ${_pt(x2)} ${_pt(y2)} l S');
  }
  out.writeln('Q');
}

void _addMark(StringBuffer out, TileLayout l, int col, int row, JoinMark mark) {
  final s = l.sheet;
  final x = s.edgeMm + mark.x - col * s.cellW;
  final y = s.pageH - s.edgeMm - mark.y + row * s.cellH;
  out.writeln('${mark.tone} G ${_pt(JoinMark.lineMm)} w 1 J');
  for (final (x1, y1, x2, y2) in mark.lines) {
    out.writeln(
      '${_pt(x + x1)} ${_pt(y - y1)} m ${_pt(x + x2)} ${_pt(y - y2)} l S',
    );
  }
}

/// Names the sheet, inside the margin that gets cut away.
void _addLabel(StringBuffer out, TileLayout l, int col, int row) {
  final s = l.sheet;
  final m = s.marginMm;
  final text =
      '${TileLayout.label(col, row)}   '
      'row ${row + 1} of ${l.rows}, column ${col + 1} of ${l.cols}   '
      'print at 100% on ${s.paper.name}';
  out
    ..writeln('q')
    ..writeln(
      '0.45 g BT /F 6 Tf ${_pt(m + 4)} ${_pt(m - 2.6)} Td ($text) Tj ET',
    )
    ..writeln('Q');
}

/// The small part of the PDF format this app needs.
class _PdfFile {
  _PdfFile() {
    _text('%PDF-1.7\n');
    _write(Uint8List.fromList(const [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]));
  }

  // Large streams are kept by reference, so they are copied only once.
  final _out = BytesBuilder(copy: false);
  final _offsets = <int>[0];
  int root = 0;

  void _write(Uint8List bytes) => _out.add(bytes);

  void _text(String s) => _write(ascii.encode(s));

  int reserve() {
    _offsets.add(0);
    return _offsets.length - 1;
  }

  int addObject(String body, [int? id]) {
    id ??= reserve();
    _offsets[id] = _out.length;
    _text('$id 0 obj\n$body\nendobj\n');
    return id;
  }

  int addStream(String dict, List<Uint8List> parts) {
    final id = reserve();
    final length = parts.fold(0, (sum, p) => sum + p.length);
    _offsets[id] = _out.length;
    _text('$id 0 obj\n<<$dict /Length $length>>\nstream\n');
    parts.forEach(_write);
    _text('\nendstream\nendobj\n');
    return id;
  }

  Uint8List finish() {
    final start = _out.length;
    _text('xref\n0 ${_offsets.length}\n0000000000 65535 f \n');
    for (final o in _offsets.skip(1)) {
      _text('${o.toString().padLeft(10, '0')} 00000 n \n');
    }
    _text(
      'trailer\n<</Size ${_offsets.length} /Root $root 0 R>>\n'
      'startxref\n$start\n%%EOF\n',
    );
    return _out.takeBytes();
  }
}
