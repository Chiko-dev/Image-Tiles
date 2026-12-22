import 'dart:io';
import 'dart:typed_data';

/// The image cannot be opened or exported. [message] is shown to the user.
class ImageProblem implements Exception {
  const ImageProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// What a file contains, read from its header without decoding any pixels.
sealed class SourceImage {
  const SourceImage(this.path, this.pixelW, this.pixelH);

  final String path;

  /// Pixel size as stored in the file, before any EXIF orientation.
  final int pixelW;
  final int pixelH;

  /// EXIF orientation, 1 to 8.
  int get orientation => 1;

  bool get _sideways => orientation >= 5;
  int get displayW => _sideways ? pixelH : pixelW;
  int get displayH => _sideways ? pixelW : pixelH;

  /// Returns null when the format needs the platform's own decoder.
  static SourceImage? probe(String path) {
    final file = File(path).openSync();
    try {
      final head = file.readSync(8);
      if (head.length < 8) {
        throw const ImageProblem('This file is empty or damaged.');
      }
      if (head[0] == 0xFF && head[1] == 0xD8) return JpegSource._parse(path);
      if (_matches(head, 0, const [0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10])) {
        return PngSource._parse(path, file);
      }
      return null;
    } on RangeError {
      throw const ImageProblem('This image file is damaged.');
    } finally {
      file.closeSync();
    }
  }
}

/// A JPEG whose compressed bytes can go into a PDF untouched.
class JpegSource extends SourceImage {
  const JpegSource._(
    super.path,
    super.pixelW,
    super.pixelH, {
    required this.components,
    required this.orientation,
    required this.inverted,
    required this.icc,
  });

  final int components;
  @override
  final int orientation;

  /// Adobe stores CMYK JPEGs with inverted ink values.
  final bool inverted;
  final Uint8List? icc;

  static JpegSource? _parse(String path) {
    final b = File(path).readAsBytesSync();
    final d = ByteData.sublistView(b);
    int? w, h, comps;
    var orientation = 1;
    var adobe = false;
    final iccParts = <int, Uint8List>{};
    var p = 2;
    while (p + 4 <= b.length) {
      if (b[p] != 0xFF) throw const ImageProblem('This JPEG is damaged.');
      final marker = b[p + 1];
      if (marker == 0xFF) {
        p++;
        continue;
      }
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        p += 2;
        continue;
      }
      if (marker == 0xDA || marker == 0xD9) break;
      final len = d.getUint16(p + 2);
      final s = p + 4;
      final e = p + 2 + len;
      final isFrame =
          marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC;
      if (isFrame) {
        // PDF only defines baseline, extended and progressive Huffman, 8 bit.
        if (marker > 0xC2 || b[s] != 8) return null;
        h = d.getUint16(s + 1);
        w = d.getUint16(s + 3);
        comps = b[s + 5];
      } else if (marker == 0xE1 &&
          len > 8 &&
          _ascii(b, s, 'Exif\u0000\u0000')) {
        orientation = readExifOrientation(Uint8List.sublistView(b, s + 6, e));
      } else if (marker == 0xE2 &&
          len > 16 &&
          _ascii(b, s, 'ICC_PROFILE\u0000')) {
        iccParts[b[s + 12]] = Uint8List.sublistView(b, s + 14, e);
      } else if (marker == 0xEE && len >= 14 && _ascii(b, s, 'Adobe')) {
        adobe = true;
      }
      p = e;
    }
    if (w == null || h == null || w == 0 || h == 0) return null;
    if (comps != 1 && comps != 3 && comps != 4) return null;

    final icc = BytesBuilder();
    for (final k in iccParts.keys.toList()..sort()) {
      icc.add(iccParts[k]!);
    }
    return JpegSource._(
      path,
      w,
      h,
      components: comps!,
      orientation: orientation,
      inverted: adobe && comps == 4,
      icc: _usableIcc(icc.takeBytes(), comps),
    );
  }
}

/// A PNG whose pixel data can go into a PDF without being re-rendered.
class PngSource extends SourceImage {
  const PngSource._(
    super.path,
    super.pixelW,
    super.pixelH, {
    required this.bitDepth,
    required this.colorType,
    required this.palette,
    required this.transparency,
    required this.icc,
    required this.dataChunks,
  });

  final int bitDepth;
  final int colorType;
  final Uint8List? palette;

  /// Raw tRNS chunk.
  final Uint8List? transparency;
  final Uint8List? icc;

  /// Offset and length of each IDAT payload.
  final List<(int, int)> dataChunks;

  bool get hasAlphaChannel => colorType == 4 || colorType == 6;
  int get colorChannels => colorType == 2 || colorType == 6 ? 3 : 1;

  static PngSource? _parse(String path, RandomAccessFile f) {
    final size = f.lengthSync();
    int? w, h, depth, type;
    Uint8List? palette, trns, iccChunk;
    final data = <(int, int)>[];
    var p = 8;
    while (p + 12 <= size) {
      f.setPositionSync(p);
      final head = f.readSync(8);
      final len = ByteData.sublistView(head).getUint32(0);
      final name = String.fromCharCodes(head, 4, 8);
      final start = p + 8;
      if (start + len + 4 > size) {
        throw const ImageProblem('This PNG is incomplete. Export it again.');
      }
      Uint8List read() => f.readSync(len);
      switch (name) {
        case 'IHDR':
          final b = read();
          final d = ByteData.sublistView(b);
          w = d.getUint32(0);
          h = d.getUint32(4);
          depth = b[8];
          type = b[9];
          // Interlaced rows are stored in an order PDF has no filter for.
          if (b[12] != 0) return null;
        case 'CgBI':
          return null;
        case 'PLTE':
          palette = read();
        case 'tRNS':
          trns = read();
        case 'iCCP':
          iccChunk = read();
        case 'IDAT':
          data.add((start, len));
        case 'IEND':
          p = size;
          continue;
      }
      p = start + len + 4;
    }
    if (w == null || h == null || w == 0 || h == 0 || data.isEmpty) {
      throw const ImageProblem('This PNG is damaged.');
    }
    if (type == 3 && palette == null) {
      throw const ImageProblem('This PNG is damaged.');
    }
    return PngSource._(
      path,
      w,
      h,
      bitDepth: depth!,
      colorType: type!,
      palette: palette,
      transparency: trns,
      icc: _readIccp(iccChunk, type == 0 || type == 4 ? 1 : 3),
      dataChunks: data,
    );
  }

  static Uint8List? _readIccp(Uint8List? chunk, int channels) {
    if (chunk == null) return null;
    try {
      final nameEnd = chunk.indexOf(0);
      final raw = zlib.decode(Uint8List.sublistView(chunk, nameEnd + 2));
      return _usableIcc(Uint8List.fromList(raw), channels);
    } on Object {
      // A broken profile only affects colour matching; viewers ignore it too.
      return null;
    }
  }
}

/// Reads the orientation tag from a TIFF block, or 1 when there is none.
int readExifOrientation(Uint8List tiff) {
  if (tiff.length < 14) return 1;
  final d = ByteData.sublistView(tiff);
  final e = tiff[0] == 0x49 ? Endian.little : Endian.big;
  final ifd = d.getUint32(4, e);
  if (ifd + 2 > tiff.length) return 1;
  final n = d.getUint16(ifd, e);
  for (var i = 0; i < n; i++) {
    final at = ifd + 2 + i * 12;
    if (at + 12 > tiff.length) break;
    if (d.getUint16(at, e) == 0x0112) {
      final v = d.getUint16(at + 8, e);
      return v >= 1 && v <= 8 ? v : 1;
    }
  }
  return 1;
}

/// Returns [icc] when it is a real profile for this number of channels.
Uint8List? _usableIcc(Uint8List icc, int channels) {
  if (icc.length < 128 || !_ascii(icc, 36, 'acsp')) return null;
  final space = switch (channels) {
    1 => 'GRAY',
    3 => 'RGB ',
    _ => 'CMYK',
  };
  return _ascii(icc, 16, space) ? icc : null;
}

bool _ascii(Uint8List b, int at, String s) => _matches(b, at, s.codeUnits);

bool _matches(Uint8List b, int at, List<int> want) {
  if (at + want.length > b.length) return false;
  for (var i = 0; i < want.length; i++) {
    if (b[at + i] != want[i]) return false;
  }
  return true;
}
