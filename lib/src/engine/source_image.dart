import 'dart:typed_data';

import 'zlib.dart';

/// The image cannot be opened or exported. [message] is shown to the user.
class ImageProblem implements Exception {
  const ImageProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// What a file contains, read from its header without decoding any pixels.
sealed class SourceImage {
  const SourceImage(this.bytes, this.pixelW, this.pixelH);

  /// The whole file, exactly as it was opened.
  final Uint8List bytes;

  /// Pixel size as stored in the file, before any EXIF orientation.
  final int pixelW;
  final int pixelH;

  /// EXIF orientation, 1 to 8.
  int get orientation => 1;

  bool get _sideways => orientation >= 5;
  int get displayW => _sideways ? pixelH : pixelW;
  int get displayH => _sideways ? pixelW : pixelH;

  /// Returns null when the format needs the platform's own decoder.
  static SourceImage? probe(Uint8List bytes) {
    if (bytes.length < 8) {
      throw const ImageProblem('This file is empty or damaged.');
    }
    try {
      if (bytes[0] == 0xFF && bytes[1] == 0xD8) return JpegSource._parse(bytes);
      const png = [0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10];
      if (_matches(bytes, 0, png)) return PngSource._parse(bytes);
      return null;
    } on RangeError {
      throw const ImageProblem('This image file is damaged.');
    }
  }
}

/// A JPEG whose compressed bytes can go into a PDF untouched.
class JpegSource extends SourceImage {
  const JpegSource._(
    super.bytes,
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

  static JpegSource? _parse(Uint8List b) {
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
      b,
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
    super.bytes,
    super.pixelW,
    super.pixelH, {
    required this.bitDepth,
    required this.colorType,
    required this.palette,
    required this.transparency,
    required this.packedIcc,
    required this.dataChunks,
  });

  final int bitDepth;
  final int colorType;
  final Uint8List? palette;

  /// Raw tRNS chunk.
  final Uint8List? transparency;

  /// Raw iCCP chunk.
  final Uint8List? packedIcc;

  /// The payload of each IDAT chunk. Together they form one zlib stream.
  final List<Uint8List> dataChunks;

  bool get hasAlphaChannel => colorType == 4 || colorType == 6;
  int get colorChannels => colorType == 2 || colorType == 6 ? 3 : 1;

  static PngSource? _parse(Uint8List b) {
    final size = b.length;
    final d = ByteData.sublistView(b);
    int? w, h, depth, type;
    Uint8List? palette, trns, iccChunk;
    final data = <Uint8List>[];
    var p = 8;
    while (p + 12 <= size) {
      final len = d.getUint32(p);
      final name = String.fromCharCodes(b, p + 4, p + 8);
      final start = p + 8;
      if (start + len + 4 > size) {
        throw const ImageProblem('This PNG is incomplete. Export it again.');
      }
      final body = Uint8List.sublistView(b, start, start + len);
      switch (name) {
        case 'IHDR':
          w = d.getUint32(start);
          h = d.getUint32(start + 4);
          depth = body[8];
          type = body[9];
          // Interlaced rows are stored in an order PDF has no filter for.
          if (body[12] != 0) return null;
        case 'CgBI':
          return null;
        case 'PLTE':
          palette = body;
        case 'tRNS':
          trns = body;
        case 'iCCP':
          iccChunk = body;
        case 'IDAT':
          data.add(body);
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
      b,
      w,
      h,
      bitDepth: depth!,
      colorType: type!,
      palette: palette,
      transparency: trns,
      packedIcc: iccChunk,
      dataChunks: data,
    );
  }

  /// The embedded colour profile, or null when there is no usable one.
  Future<Uint8List?> readIcc() async {
    final chunk = packedIcc;
    if (chunk == null) return null;
    try {
      final start = chunk.indexOf(0) + 2;
      final icc = await inflate(Uint8List.sublistView(chunk, start));
      return _usableIcc(icc, colorType == 3 ? 3 : colorChannels);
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
