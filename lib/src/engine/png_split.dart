import 'dart:math' as math;
import 'dart:typed_data';

import 'source_image.dart';
import 'zlib.dart';

/// Separates a PNG's alpha channel from its colour channels.
///
/// PDF stores transparency as a second image. PNG filters predict each byte
/// from the same byte of a neighbouring pixel, so they never mix channels.
/// That lets the still-filtered bytes be dealt out to two streams with their
/// filter tags copied, and every sample survives bit for bit.
///
/// Works one row at a time so the unpacked picture never has to fit in memory.
class PngAlphaSplitter {
  PngAlphaSplitter(PngSource src)
    : _src = src,
      _sampleBytes = src.bitDepth ~/ 8,
      _row = Uint8List(
        1 + src.pixelW * (src.colorChannels + 1) * src.bitDepth ~/ 8,
      ),
      _colorRow = Uint8List(
        1 + src.pixelW * src.colorChannels * src.bitDepth ~/ 8,
      ),
      _alphaRow = Uint8List(1 + src.pixelW * src.bitDepth ~/ 8),
      _alphaPrev = Uint8List(src.pixelW * src.bitDepth ~/ 8),
      _alphaCur = Uint8List(src.pixelW * src.bitDepth ~/ 8);

  final PngSource _src;
  final int _sampleBytes;
  final Uint8List _row, _colorRow, _alphaRow;
  Uint8List _alphaPrev, _alphaCur;
  bool _opaque = true;

  /// Returns packed colour and alpha data. Alpha is null when every pixel is
  /// opaque.
  Future<(Uint8List, Uint8List?)> run() async {
    final color = RowPacker(), alpha = RowPacker();
    var fill = 0, rows = 0;
    try {
      await for (final chunk in inflateParts(_src.dataChunks)) {
        var at = 0;
        while (at < chunk.length && rows < _src.pixelH) {
          final n = math.min(chunk.length - at, _row.length - fill);
          _row.setRange(fill, fill + n, chunk, at);
          fill += n;
          at += n;
          if (fill == _row.length) {
            _split();
            await color.add(_colorRow);
            await alpha.add(_alphaRow);
            fill = 0;
            rows++;
          }
        }
      }
    } on FormatException {
      throw const ImageProblem('This PNG is damaged. Export it again.');
    }
    if (rows != _src.pixelH) {
      throw const ImageProblem('This PNG is incomplete. Export it again.');
    }
    final packedAlpha = await alpha.close();
    return (await color.close(), _opaque ? null : packedAlpha);
  }

  void _split() {
    final filter = _row[0];
    _colorRow[0] = filter;
    _alphaRow[0] = filter;
    final colorBytes = _src.colorChannels * _sampleBytes;
    final alphaBytes = _sampleBytes;
    var r = 1, c = 1, a = 1;
    while (r < _row.length) {
      for (var i = 0; i < colorBytes; i++) {
        _colorRow[c++] = _row[r++];
      }
      for (var i = 0; i < alphaBytes; i++) {
        _alphaRow[a++] = _row[r++];
      }
    }
    if (_opaque) _checkOpaque(filter);
  }

  /// Undoes the filter on the alpha bytes only, to see whether any is not 255.
  void _checkOpaque(int filter) {
    final bpp = _sampleBytes;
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
        _opaque = false;
        return;
      }
    }
    final spare = _alphaPrev;
    _alphaPrev = _alphaCur;
    _alphaCur = spare;
  }
}

/// Packs rows. It gathers them first, so zlib gets large pieces, not thousands of
/// small ones.
class RowPacker {
  static const _size = 1 << 18;

  final _deflater = Deflater();
  var _buffer = BytesBuilder();

  Future<void> add(Uint8List row) async {
    _buffer.add(row);
    if (_buffer.length >= _size) await _flush();
  }

  Future<void> _flush() async {
    final full = _buffer.takeBytes();
    _buffer = BytesBuilder();
    if (full.isNotEmpty) await _deflater.add(full);
  }

  Future<Uint8List> close() async {
    await _flush();
    return _deflater.close();
  }
}

/// The PNG "Paeth" predictor: whichever neighbour is closest to a + b - c.
int paeth(int a, int b, int c) {
  final p = a + b - c;
  final pa = (p - a).abs(), pb = (p - b).abs(), pc = (p - c).abs();
  if (pa <= pb && pa <= pc) return a;
  return pb <= pc ? b : c;
}
