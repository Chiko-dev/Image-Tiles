import 'dart:typed_data';

/// Wraps packed rows into a PNG file.
///
/// [data] is what the IDAT chunk holds, [profile] what iCCP holds.
Uint8List pngFile({
  required int width,
  required int height,
  required int depth,

  /// 1 for gray, 3 for colour.
  required int channels,
  required Uint8List data,
  Uint8List? profile,
  int? pixelsPerMetre,
}) {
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
    ..setUint8(8, depth)
    ..setUint8(9, channels == 1 ? 0 : 2);
  chunk('IHDR', header);
  if (profile != null) chunk('iCCP', profile);
  if (pixelsPerMetre != null) {
    final size = Uint8List(9);
    ByteData.sublistView(size)
      ..setUint32(0, pixelsPerMetre)
      ..setUint32(4, pixelsPerMetre)
      ..setUint8(8, 1);
    chunk('pHYs', size);
  }
  chunk('IDAT', data);
  chunk('IEND', Uint8List(0));
  return out.takeBytes();
}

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
