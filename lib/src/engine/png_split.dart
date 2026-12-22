import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'source_image.dart';

/// Separates a PNG's alpha channel from its colour channels.
///
/// PDF stores transparency as a second image. PNG filters predict each byte
/// from the same byte of a neighbouring pixel, so they never mix channels.
/// That lets the still-filtered bytes be dealt out to two streams with their
/// filter tags copied, and every sample survives bit for bit.
///
/// Works one row at a time so very large canvases do not need to fit in memory.
class PngAlphaSplitter {
  PngAlphaSplitter(this.src)
    : _sampleBytes = src.bitDepth ~/ 8,
      _rowBytes = 1 + src.pixelW * (src.colorChannels + 1) * src.bitDepth ~/ 8;

  final PngSource src;
  final int _sampleBytes;
  final int _rowBytes;

  /// Writes deflated colour and alpha data. Returns false when every pixel is
  /// opaque, in which case the alpha file can be ignored.
  bool run(File colorFile, File alphaFile) {
    final color = _DeflateFile(colorFile);
    final alpha = _DeflateFile(alphaFile);
    final input = File(src.path).openSync();
    final rows = _RowSink(this, color, alpha);
    try {
      final inflate = ZLibDecoder().startChunkedConversion(rows);
      for (final (offset, length) in src.dataChunks) {
        input.setPositionSync(offset);
        var left = length;
        while (left > 0) {
          final part = input.readSync(left < 65536 ? left : 65536);
          if (part.isEmpty) break;
          inflate.add(part);
          left -= part.length;
        }
      }
      inflate.close();
    } on FormatException {
      throw const ImageProblem('This PNG is damaged. Export it again.');
    } finally {
      input.closeSync();
      color.close();
      alpha.close();
    }
    if (rows.rowsDone != src.pixelH) {
      throw const ImageProblem('This PNG is incomplete. Export it again.');
    }
    return !rows.opaque;
  }
}

class _RowSink extends ByteConversionSinkBase {
  _RowSink(this.s, this.color, this.alpha)
    : _row = Uint8List(s._rowBytes),
      _colorRow = Uint8List(
        1 + s.src.pixelW * s.src.colorChannels * s._sampleBytes,
      ),
      _alphaRow = Uint8List(1 + s.src.pixelW * s._sampleBytes),
      _alphaPrev = Uint8List(s.src.pixelW * s._sampleBytes),
      _alphaCur = Uint8List(s.src.pixelW * s._sampleBytes);

  final PngAlphaSplitter s;
  final _DeflateFile color, alpha;
  final Uint8List _row, _colorRow, _alphaRow;
  Uint8List _alphaPrev, _alphaCur;
  int _fill = 0;
  int rowsDone = 0;
  bool opaque = true;

  @override
  void add(List<int> chunk) {
    var at = 0;
    while (at < chunk.length && rowsDone < s.src.pixelH) {
      final n = (chunk.length - at).clamp(0, _row.length - _fill);
      _row.setRange(_fill, _fill + n, chunk, at);
      _fill += n;
      at += n;
      if (_fill == _row.length) {
        _split();
        _fill = 0;
        rowsDone++;
      }
    }
  }

  @override
  void close() {}

  void _split() {
    final filter = _row[0];
    _colorRow[0] = filter;
    _alphaRow[0] = filter;
    final colorBytes = s.src.colorChannels * s._sampleBytes;
    final alphaBytes = s._sampleBytes;
    var r = 1, c = 1, a = 1;
    while (r < _row.length) {
      for (var i = 0; i < colorBytes; i++) {
        _colorRow[c++] = _row[r++];
      }
      for (var i = 0; i < alphaBytes; i++) {
        _alphaRow[a++] = _row[r++];
      }
    }
    color.add(_colorRow);
    alpha.add(_alphaRow);
    if (opaque) _checkOpaque(filter);
  }

  /// Undoes the filter on the alpha bytes only, to see whether any is not 255.
  void _checkOpaque(int filter) {
    final bpp = s._sampleBytes;
    for (var i = 0; i < _alphaCur.length; i++) {
      final left = i >= bpp ? _alphaCur[i - bpp] : 0;
      final up = _alphaPrev[i];
      final upLeft = i >= bpp ? _alphaPrev[i - bpp] : 0;
      final predicted = switch (filter) {
        0 => 0,
        1 => left,
        2 => up,
        3 => (left + up) >> 1,
        4 => paeth(left, up, upLeft),
        _ => throw const ImageProblem('This PNG is damaged. Export it again.'),
      };
      _alphaCur[i] = _alphaRow[i + 1] + predicted;
      if (_alphaCur[i] != 255) {
        opaque = false;
        return;
      }
    }
    final spare = _alphaPrev;
    _alphaPrev = _alphaCur;
    _alphaCur = spare;
  }
}

class _DeflateFile {
  _DeflateFile(File file) : _out = file.openSync(mode: FileMode.write) {
    _deflate = ZLibEncoder(level: 5).startChunkedConversion(_FileSink(_out));
  }

  final RandomAccessFile _out;
  late final ByteConversionSink _deflate;

  void add(Uint8List bytes) => _deflate.add(bytes);

  void close() {
    _deflate.close();
    _out.closeSync();
  }
}

class _FileSink extends ByteConversionSinkBase {
  _FileSink(this._out);
  final RandomAccessFile _out;
  @override
  void add(List<int> chunk) => _out.writeFromSync(chunk);
  @override
  void close() {}
}

/// The PNG "Paeth" predictor: whichever neighbour is closest to a + b - c.
int paeth(int a, int b, int c) {
  final p = a + b - c;
  final pa = (p - a).abs(), pb = (p - b).abs(), pc = (p - c).abs();
  if (pa <= pb && pa <= pc) return a;
  return pb <= pc ? b : c;
}
