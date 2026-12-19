import 'dart:typed_data';

import 'color_space.dart';

/// Builds a small ICC v2 matrix/TRC display profile for [space].
Uint8List buildIccProfile(ColorSpace space, String description) {
  final tags = <(String, Uint8List)>[];

  Uint8List xyz(double x, double y, double z) {
    final b = ByteData(20);
    b.setUint32(0, 0x58595A20); // 'XYZ '
    b.setInt32(8, (x * 65536).round());
    b.setInt32(12, (y * 65536).round());
    b.setInt32(16, (z * 65536).round());
    return b.buffer.asUint8List();
  }

  Uint8List desc(String s) {
    final n = s.length + 1;
    final b = ByteData(12 + n + 4 + 4 + 2 + 1 + 67);
    b.setUint32(0, 0x64657363); // 'desc'
    b.setUint32(8, n);
    for (var i = 0; i < s.length; i++) {
      b.setUint8(12 + i, s.codeUnitAt(i) & 0x7F);
    }
    return b.buffer.asUint8List();
  }

  Uint8List text(String s) {
    final b = ByteData(8 + s.length + 1);
    b.setUint32(0, 0x74657874); // 'text'
    for (var i = 0; i < s.length; i++) {
      b.setUint8(8 + i, s.codeUnitAt(i) & 0x7F);
    }
    return b.buffer.asUint8List();
  }

  Uint8List curve(Trc t) {
    if (t is GammaTrc) {
      final b = ByteData(14);
      b.setUint32(0, 0x63757276); // 'curv'
      b.setUint32(8, 1);
      b.setUint16(12, (t.gamma * 256).round());
      return b.buffer.asUint8List();
    }
    const n = 1024;
    final b = ByteData(12 + 2 * n);
    b.setUint32(0, 0x63757276);
    b.setUint32(8, n);
    for (var i = 0; i < n; i++) {
      final v = t.toLinear(i / (n - 1)).clamp(0.0, 1.0);
      b.setUint16(12 + 2 * i, (v * 65535).round());
    }
    return b.buffer.asUint8List();
  }

  final m = space.toXyz;
  tags
    ..add(('desc', desc(description)))
    ..add(('cprt', text('No copyright, use freely')))
    ..add(('wtpt', xyz(d50[0], d50[1], d50[2])))
    ..add(('rXYZ', xyz(m[0][0], m[1][0], m[2][0])))
    ..add(('gXYZ', xyz(m[0][1], m[1][1], m[2][1])))
    ..add(('bXYZ', xyz(m[0][2], m[1][2], m[2][2])));
  final trc = curve(space.trc[0]);

  // Layout: header, tag table, data (TRC shared by the three channels).
  final all = [
    ...tags,
    ('rTRC', trc),
    ('gTRC', trc),
    ('bTRC', trc),
  ];
  var off = 128 + 4 + 12 * all.length;
  final offsets = <Uint8List, int>{};
  final data = BytesBuilder(copy: false);
  for (final (_, d) in all) {
    if (offsets.containsKey(d)) continue;
    offsets[d] = off;
    data.add(d);
    off += d.length;
    while (off % 4 != 0) {
      data.addByte(0);
      off++;
    }
  }
  final size = off;
  final b = ByteData(size);
  b.setUint32(0, size);
  b.setUint32(8, 0x02100000); // version 2.1
  b.setUint32(12, 0x6D6E7472); // 'mntr'
  b.setUint32(16, 0x52474220); // 'RGB '
  b.setUint32(20, 0x58595A20); // 'XYZ '
  b.setUint16(24, 2026);
  b.setUint16(26, 1);
  b.setUint16(28, 1);
  b.setUint32(36, 0x61637370); // 'acsp'
  b.setInt32(68, (d50[0] * 65536).round());
  b.setInt32(72, (d50[1] * 65536).round());
  b.setInt32(76, (d50[2] * 65536).round());
  b.setUint32(128, all.length);
  for (var i = 0; i < all.length; i++) {
    final (sig, d) = all[i];
    final o = 132 + 12 * i;
    for (var k = 0; k < 4; k++) {
      b.setUint8(o + k, sig.codeUnitAt(k));
    }
    b.setUint32(o + 4, offsets[d]!);
    b.setUint32(o + 8, d.length);
  }
  final out = b.buffer.asUint8List();
  out.setRange(128 + 4 + 12 * all.length, size, data.toBytes());
  return out;
}
