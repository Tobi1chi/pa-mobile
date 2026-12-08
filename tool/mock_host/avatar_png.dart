// Draws the mock agent's avatar (a pixel-art cream cat on indigo) as a PNG,
// so the mock host needs no binary assets.

import 'dart:io';
import 'dart:typed_data';

const _art = [
  '................',
  '................',
  '...#........#...',
  '...##......##...',
  '...###....###...',
  '...##########...',
  '..############..',
  '..###o####o###..',
  '..###o####o###..',
  '..############..',
  '..#####pp#####..',
  '...##########...',
  '....########....',
  '................',
  '................',
  '................',
];

Uint8List buildAvatarPng({int scale = 8}) {
  const bg = [0x46, 0x55, 0xD4];
  const fur = [0xFB, 0xF3, 0xE4];
  const eye = [0x15, 0x16, 0x1E];
  const nose = [0xE8, 0x8F, 0xA0];
  final size = 16 * scale;
  final raw = BytesBuilder();
  for (var y = 0; y < size; y++) {
    raw.addByte(0); // filter: none
    final row = _art[y ~/ scale];
    for (var x = 0; x < size; x++) {
      final c = switch (row[x ~/ scale]) {
        '#' => fur,
        'o' => eye,
        'p' => nose,
        _ => bg,
      };
      raw.add(c);
    }
  }
  final out = BytesBuilder();
  out.add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdr = ByteData(13)
    ..setUint32(0, size)
    ..setUint32(4, size)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 2) // truecolour
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  _chunk(out, 'IHDR', ihdr.buffer.asUint8List());
  _chunk(out, 'IDAT', Uint8List.fromList(ZLibCodec().encode(raw.takeBytes())));
  _chunk(out, 'IEND', Uint8List(0));
  return out.takeBytes();
}

void _chunk(BytesBuilder out, String type, Uint8List data) {
  final len = ByteData(4)..setUint32(0, data.length);
  out.add(len.buffer.asUint8List());
  final typeBytes = type.codeUnits;
  out.add(typeBytes);
  out.add(data);
  final crc = ByteData(4)..setUint32(0, _crc32([...typeBytes, ...data]));
  out.add(crc.buffer.asUint8List());
}

final List<int> _table = List.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc32(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _table[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}
