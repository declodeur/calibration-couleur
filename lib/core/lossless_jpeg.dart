import 'dart:typed_data';

/// Decoded lossless JPEG (ITU T.81, process 14), as found in RAW files:
/// [samples] interleaves the [components] of each pixel.
class LosslessJpeg {
  final int width, height, components, precision;
  final Uint16List samples;
  LosslessJpeg._(
      this.width, this.height, this.components, this.precision, this.samples);

  /// Samples on one line.
  int get rowLength => width * components;

  factory LosslessJpeg.decode(Uint8List d) {
    Never bad([String why = 'données endommagées']) =>
        throw FormatException('RAW compressé illisible : $why');
    int u16(int o) => o + 1 < d.length ? (d[o] << 8) | d[o + 1] : bad();

    if (u16(0) != 0xFFD8) bad();
    final tables = <int, Uint16List>{};
    var i = 2, width = 0, height = 0, precision = 0, restart = 0;
    final ids = <int>[];
    while (true) {
      while (i < d.length && d[i] != 0xFF) {
        i++;
      }
      while (i < d.length && d[i] == 0xFF) {
        i++;
      }
      if (i >= d.length) bad();
      final marker = d[i++];
      final len = u16(i), o = i + 2;
      if (o + len - 2 > d.length || len < 2) bad();
      if (marker == 0xC3) {
        precision = d[o];
        height = u16(o + 1);
        width = u16(o + 3);
        for (var c = 0; c < d[o + 5]; c++) {
          ids.add(d[o + 6 + 3 * c]);
          if (d[o + 7 + 3 * c] != 0x11) {
            bad('format réduit (sRAW / mRAW) non pris en charge');
          }
        }
      } else if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 &&
          marker != 0xC8 && marker != 0xCC) {
        bad('compression avec perte non prise en charge');
      } else if (marker == 0xC4) {
        var p = o;
        while (p + 17 <= i + len) {
          final id = d[p] & 15;
          final counts = Uint8List.sublistView(d, p + 1, p + 17);
          final n = counts.reduce((a, b) => a + b);
          if (p + 17 + n > d.length) bad();
          tables[id] =
              _table(counts, Uint8List.sublistView(d, p + 17, p + 17 + n));
          p += 17 + n;
        }
      } else if (marker == 0xDD) {
        restart = u16(o);
      } else if (marker == 0xDA) {
        final n = d[o];
        if (n != ids.length || n < 1 || n > 4 || width == 0 || height == 0) {
          bad();
        }
        final used = [
          for (var c = 0; c < n; c++)
            tables[d[o + 2 + 2 * c] >> 4] ?? bad(),
        ];
        final predictor = d[o + 1 + 2 * n];
        final shift = d[o + 3 + 2 * n] & 15;
        if (predictor < 1 || predictor > 7) bad();
        return LosslessJpeg._(
            width,
            height,
            n,
            precision,
            _scan(d, i + len, width, height, used, predictor, precision, shift,
                restart));
      }
      i += len;
    }
  }

  /// For each 16-bit prefix: code length << 8 | number of bits of the
  /// difference. 0 marks a prefix that is not a code.
  static Uint16List _table(Uint8List counts, Uint8List symbols) {
    final t = Uint16List(65536);
    var code = 0, k = 0;
    for (var len = 1; len <= 16; len++) {
      for (var i = 0; i < counts[len - 1]; i++) {
        final from = code << (16 - len);
        final to = from + (1 << (16 - len));
        if (to > 65536) {
          throw const FormatException('RAW compressé illisible : table');
        }
        t.fillRange(from, to, len << 8 | symbols[k++]);
        code++;
      }
      code <<= 1;
    }
    return t;
  }

  static Uint16List _scan(Uint8List d, int at, int width, int height,
      List<Uint16List> tables, int predictor, int precision, int shift,
      int restart) {
    final nc = tables.length, row = width * nc;
    final out = Uint16List(row * height);
    final first = 1 << (precision - shift - 1);
    final end = d.length;
    var bits = 0, have = 0, p = at;

    void fill() {
      while (have <= 40) {
        var b = 0;
        if (p < end) {
          b = d[p];
          if (b != 0xFF) {
            p++;
          } else if (p + 1 < end && d[p + 1] == 0) {
            p += 2;
          } else {
            b = 0; // a marker: zeros from here on
          }
        }
        bits = ((bits << 8) | b) & 0xFFFFFFFFFFFFFF;
        have += 8;
      }
    }

    var o = 0, left = restart;
    var fresh = true; // first line, or first after a restart marker
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (restart > 0 && left == 0) {
          bits = have = 0;
          while (p + 1 < end &&
              !(d[p] == 0xFF && d[p + 1] >= 0xD0 && d[p + 1] <= 0xD7)) {
            p++;
          }
          p += 2;
          left = restart;
          fresh = x == 0;
        }
        left--;
        for (var c = 0; c < nc; c++) {
          if (have < 33) fill();
          final e = tables[c][(bits >> (have - 16)) & 0xFFFF];
          if (e == 0) {
            throw const FormatException('RAW compressé illisible : fichier '
                'incomplet ou endommagé');
          }
          have -= e >> 8;
          final n = e & 0xFF;
          var diff = 0;
          if (n == 16) {
            diff = 32768;
          } else if (n > 0) {
            have -= n;
            diff = (bits >> have) & ((1 << n) - 1);
            if (diff < 1 << (n - 1)) diff -= (1 << n) - 1;
          }
          final int pred;
          if (x == 0) {
            pred = fresh ? first : out[o - row];
          } else if (fresh || predictor == 1) {
            pred = out[o - nc];
          } else {
            final a = out[o - nc], b = out[o - row], q = out[o - row - nc];
            pred = switch (predictor) {
              2 => b,
              3 => q,
              4 => a + b - q,
              5 => a + ((b - q) >> 1),
              6 => b + ((a - q) >> 1),
              _ => (a + b) >> 1,
            };
          }
          out[o++] = pred + diff;
        }
      }
      fresh = false;
    }
    if (shift > 0) {
      for (var k = 0; k < out.length; k++) {
        out[k] <<= shift;
      }
    }
    return out;
  }
}
