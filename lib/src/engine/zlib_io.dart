import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

Future<Uint8List> deflate(Uint8List data) async => _bytes(zlib.encode(data));

Future<Uint8List> inflate(Uint8List data) async => _bytes(zlib.decode(data));

/// Unpacks one zlib stream that is spread over [parts], piece by piece.
Stream<Uint8List> inflateParts(List<Uint8List> parts) =>
    Stream<List<int>>.fromIterable(parts).transform(ZLibDecoder()).map(_bytes);

/// Packs data that arrives in pieces.
class Deflater {
  final _out = BytesBuilder(copy: false);
  late final _in = ZLibEncoder(level: 5)
      .startChunkedConversion(ByteConversionSink.from(_Collect(_out)));

  Future<void> add(Uint8List data) async => _in.add(data);

  Future<Uint8List> close() async {
    _in.close();
    return _out.takeBytes();
  }
}

class _Collect implements Sink<List<int>> {
  _Collect(this._out);
  final BytesBuilder _out;
  @override
  void add(List<int> data) => _out.add(data);
  @override
  void close() {}
}

Uint8List _bytes(List<int> data) =>
    data is Uint8List ? data : Uint8List.fromList(data);
