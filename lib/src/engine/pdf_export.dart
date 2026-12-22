import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'layout.dart';
import 'png_split.dart';
import 'source_image.dart';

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
void exportPdf({
  required TileLayout layout,
  required String outPath,
  SourceImage? source,
  DecodedPixels? decoded,
}) {
  final scratch = Directory(File(outPath).parent.path)
      .createTempSync('image_tiles_export');
  final pdf = _PdfFile(File(outPath));
  try {
    final image = switch (source) {
      JpegSource s => _addJpeg(pdf, s),
      PngSource s => _addPng(pdf, s, scratch),
      null => _addPixels(pdf, decoded!),
    };
    _addPages(pdf, layout, image, source?.orientation ?? 1);
    pdf.finish();
  } on Object {
    pdf.abort();
    rethrow;
  } finally {
    scratch.deleteSync(recursive: true);
  }
}

int _addJpeg(_PdfFile pdf, JpegSource s) {
  final fallback = switch (s.components) {
    1 => '/DeviceGray',
    3 => '/DeviceRGB',
    _ => '/DeviceCMYK',
  };
  final space = _colorSpace(pdf, s.icc, s.components, fallback);
  final decode = s.inverted ? '/Decode [1 0 1 0 1 0 1 0] ' : '';
  return pdf.addStream(
    _imageDict(s.pixelW, s.pixelH, space, 8, '$decode/Filter /DCTDecode'),
    (out) => out.copyRange(File(s.path), 0, File(s.path).lengthSync()),
  );
}

int _addPng(_PdfFile pdf, PngSource s, Directory scratch) {
  final fallback = s.colorChannels == 1 ? '/DeviceGray' : '/DeviceRGB';
  var space = _colorSpace(
    pdf,
    s.icc,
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
    final color = File('${scratch.path}/color');
    final alpha = File('${scratch.path}/alpha');
    var mask = '';
    if (PngAlphaSplitter(s).run(color, alpha)) {
      final id = pdf.addStream(
        _imageDict(s.pixelW, s.pixelH, '/DeviceGray', s.bitDepth, filter(1)),
        (out) => out.copyRange(alpha, 0, alpha.lengthSync()),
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
      (out) => out.copyRange(color, 0, color.lengthSync()),
    );
  }

  return pdf.addStream(
    _imageDict(
      s.pixelW,
      s.pixelH,
      space,
      s.bitDepth,
      '${_keyedTransparency(pdf, s)}${filter(s.colorChannels)}',
    ),
    (out) {
      for (final (offset, length) in s.dataChunks) {
        out.copyRange(File(s.path), offset, length);
      }
    },
  );
}

/// Transparency for PNGs without an alpha channel (the tRNS chunk).
String _keyedTransparency(_PdfFile pdf, PngSource s) {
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
  final rows = _unfilterIndexed(s);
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
  final packed = zlib.encode(alpha);
  final id = pdf.addStream(
    _imageDict(s.pixelW, s.pixelH, '/DeviceGray', 8, '/Filter /FlateDecode'),
    (out) => out.write(packed),
  );
  return '/SMask $id 0 R ';
}

Uint8List _unfilterIndexed(PngSource s) {
  final f = File(s.path).openSync();
  final packed = BytesBuilder(copy: false);
  for (final (offset, length) in s.dataChunks) {
    f.setPositionSync(offset);
    packed.add(f.readSync(length));
  }
  f.closeSync();
  final data = zlib.decode(packed.takeBytes());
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

int _addPixels(_PdfFile pdf, DecodedPixels px) {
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
    final packed = zlib.encode(alpha);
    final id = pdf.addStream(
      _imageDict(px.width, px.height, '/DeviceGray', 8, '/Filter /FlateDecode'),
      (out) => out.write(packed),
    );
    mask = '/SMask $id 0 R ';
  }
  final packed = zlib.encode(rgb);
  return pdf.addStream(
    _imageDict(
      px.width,
      px.height,
      '/DeviceRGB',
      8,
      '$mask/Filter /FlateDecode',
    ),
    (out) => out.write(packed),
  );
}

String _imageDict(int w, int h, String space, int bits, String rest) =>
    '/Type /XObject /Subtype /Image /Width $w /Height $h /ColorSpace $space '
    '/BitsPerComponent $bits /Interpolate true $rest';

/// Keeps the artwork's own colour profile (Display P3 on an iPad, for example).
String _colorSpace(
  _PdfFile pdf,
  Uint8List? icc,
  int channels,
  String fallback,
) {
  if (icc == null) return fallback;
  final packed = zlib.encode(icc);
  final id = pdf.addStream(
    '/N $channels /Alternate $fallback /Filter /FlateDecode',
    (out) => out.write(packed),
  );
  return '[/ICCBased $id 0 R]';
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

const _ptPerMm = 72 / 25.4;

String _pt(double mm) => (mm * _ptPerMm).toStringAsFixed(5);

void _addPages(_PdfFile pdf, TileLayout l, int image, int orientation) {
  final s = l.sheet;
  final font = pdf.addObject(
    '<</Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding>>',
  );
  final parent = pdf.reserve();
  final pages = <int>[];
  for (var row = 0; row < l.rows; row++) {
    for (var col = 0; col < l.cols; col++) {
      final (left, top) = l.artOnPage(col, row);
      final bottom = s.pageH - top - l.artH;
      final content = StringBuffer()
        ..writeln('q')
        ..writeln(
          '${_pt(s.marginMm)} ${_pt(s.marginMm)} '
          '${_pt(s.cellW)} ${_pt(s.cellH)} re W n',
        )
        ..writeln(
          '${_pt(l.artW)} 0 0 ${_pt(l.artH)} ${_pt(left)} ${_pt(bottom)} cm',
        )
        ..writeln('${_orient(orientation)} cm /Art Do')
        ..writeln('Q');
      if (l.count > 1 && s.marginMm >= 4) _addMarks(content, l, col, row);
      final bytes = ascii.encode(content.toString());
      final stream = pdf.addStream('', (out) => out.write(bytes));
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

/// Trim marks and a label, all inside the margin that gets cut away.
void _addMarks(StringBuffer out, TileLayout l, int col, int row) {
  final s = l.sheet;
  final m = s.marginMm;
  out.writeln('q 0.45 G 0.25 w');
  for (final x in [m, s.pageW - m]) {
    for (final y in [m, s.pageH - m]) {
      final dx = x == m ? -1 : 1;
      final dy = y == m ? -1 : 1;
      out
        ..writeln('${_pt(x + dx)} ${_pt(y)} m ${_pt(x + dx * m)} ${_pt(y)} l S')
        ..writeln(
          '${_pt(x)} ${_pt(y + dy)} m ${_pt(x)} ${_pt(y + dy * m)} l S',
        );
    }
  }
  final text =
      '${TileLayout.label(col, row)}   '
      'row ${row + 1} of ${l.rows}, column ${col + 1} of ${l.cols}   '
      'print at 100% on ${s.paper.name}';
  out
    ..writeln(
      '0.45 g BT /F 6 Tf ${_pt(m + 4)} ${_pt(m - 2.6)} Td ($text) Tj ET',
    )
    ..writeln('Q');
}

/// The small part of the PDF format this app needs, streamed to disk.
class _PdfFile {
  _PdfFile(this._file) : _out = _file.openSync(mode: FileMode.write) {
    _text('%PDF-1.7\n');
    write(const [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);
  }

  final File _file;
  final RandomAccessFile _out;
  final _offsets = <int>[0];
  int _position = 0;
  int root = 0;

  void write(List<int> bytes) {
    _out.writeFromSync(bytes);
    _position += bytes.length;
  }

  void _text(String s) => write(ascii.encode(s));

  void copyRange(File from, int offset, int length) {
    final f = from.openSync();
    try {
      f.setPositionSync(offset);
      var left = length;
      while (left > 0) {
        final part = f.readSync(left < 1 << 20 ? left : 1 << 20);
        if (part.isEmpty) {
          throw const ImageProblem(
            'The image changed while it was being read.',
          );
        }
        write(part);
        left -= part.length;
      }
    } finally {
      f.closeSync();
    }
  }

  int reserve() {
    _offsets.add(0);
    return _offsets.length - 1;
  }

  int addObject(String body, [int? id]) {
    id ??= reserve();
    _offsets[id] = _position;
    _text('$id 0 obj\n$body\nendobj\n');
    return id;
  }

  int addStream(String dict, void Function(_PdfFile out) body) {
    final id = reserve();
    final length = reserve();
    _offsets[id] = _position;
    _text('$id 0 obj\n<<$dict /Length $length 0 R>>\nstream\n');
    final start = _position;
    body(this);
    final size = _position - start;
    _text('\nendstream\nendobj\n');
    addObject('$size', length);
    return id;
  }

  void finish() {
    final start = _position;
    _text('xref\n0 ${_offsets.length}\n0000000000 65535 f \n');
    for (final o in _offsets.skip(1)) {
      _text('${o.toString().padLeft(10, '0')} 00000 n \n');
    }
    _text(
      'trailer\n<</Size ${_offsets.length} /Root $root 0 R>>\n'
      'startxref\n$start\n%%EOF\n',
    );
    _out.closeSync();
  }

  void abort() {
    _out.closeSync();
    if (_file.existsSync()) _file.deleteSync();
  }
}
