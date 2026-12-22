import 'dart:io' show ZLibEncoder;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'calibration.dart';
import 'color_space.dart';
import 'denoise.dart';
import 'detection.dart';
import 'dng.dart';
import 'icc_writer.dart';
import 'jpeg_io.dart';
import 'linalg.dart';
import 'patch_detection.dart';
import 'tiff.dart';
import 'tiff_image.dart';

export 'calibration.dart';
export 'chart.dart';
export 'color_space.dart';
export 'detection.dart';
export 'denoise.dart' show NoiseSettings;
export 'dng.dart'
    show isRawFile, proPhoto, proPhotoLinear, RawImage, RawSensor, readRaw;
export 'jpeg_io.dart';

/// An opened photo: original bytes, upright 8-bit pixels and colour space.
///
/// For a JPEG or a TIFF, [image] holds the decoded pixels in the file's own
/// colour space, and [deep] the 16-bit ones of a 16-bit TIFF. For a RAW file, [raw] holds the developed 16-bit linear
/// data and [image] an 8-bit ProPhoto copy used for detection and preview.
class Photo {
  final Uint8List bytes;
  final img.Image image;

  final JpegMetadata? metadata;
  final RawImage? raw;
  final bool fromTiff;
  final img.Image? deep;
  final ColorSpace space;
  final bool spaceFromIcc;
  final String? name;

  Photo._(this.bytes, this.image, this.metadata, this.raw, this.space,
      this.spaceFromIcc, this.name,
      {this.fromTiff = false, this.deep});

  bool get isRaw => raw != null;

  /// Camera model of a RAW file.
  String? get camera => raw?.ifd0[0x110]?.string;

  /// Why [p] does not suit this photo, null if it does. A profile corrects
  /// what one camera records: sensor data for a RAW file, a finished picture
  /// for the others.
  String? mismatch(ColorProfile p) {
    if (p.sourceKind != (isRaw ? 'raw' : 'jpeg')) {
      return 'Profil mesuré sur un ${isRaw ? 'JPEG' : 'RAW'}';
    }
    final a = p.camera, b = camera;
    return a != null && b != null && a != b ? 'Profil mesuré avec $a' : null;
  }

  /// For the user: JPEG, TIFF or RAW.
  String get kind => isRaw ? 'RAW' : fromTiff ? 'TIFF' : 'JPEG';

  /// Pixels to measure the chart on: 16 bits for a RAW file.
  PixelSource get pixels =>
      raw == null ? PixelSource.image(deep ?? image) : _rawPixels(raw!);

  /// Opens a photo. With [workers] > 1 a RAW file is developed on several
  /// processor cores.
  static Future<Photo> decode(Uint8List bytes,
      {String? name,
      NoiseSettings noise = NoiseSettings.auto,
      int workers = 1}) async {
    if (isRawFile(bytes)) {
      final raw =
          await developSensor(readRaw(bytes), noise: noise, workers: workers);
      return Photo._(
          bytes, rawWorkingImage(raw), null, raw, proPhoto, true, name);
    }
    if (isTiff(bytes)) {
      final t = readTiff(bytes);
      final icc = t.icc;
      final space = icc == null ? null : ColorSpace.fromIcc(icc);
      final upright = fromStoredOrientation(t.image, t.orientation);
      return Photo._(bytes, t.is16 ? _to8(upright) : upright, null, null,
          space ?? ColorSpace.srgb, space != null, name,
          fromTiff: true, deep: t.is16 ? upright : null);
    }
    final meta = JpegMetadata.read(bytes);
    final icc = meta.iccProfile;
    final parsed = icc == null ? null : ColorSpace.fromIcc(icc);
    return Photo._(bytes, decodeJpeg(bytes), meta, null,
        parsed ?? ColorSpace.srgb, parsed != null, name);
  }

  /// Part of the upright photo at full definition, 16 bits for a RAW file.
  img.Image region(int x, int y, int w, int h) {
    final r = raw;
    if (r == null) {
      return img.copyCrop(deep ?? image, x: x, y: y, width: w, height: h);
    }
    final u = uprightIndex(r.width, r.height, r.orientation);
    final out = img.Image(width: w, height: h, format: img.Format.uint16);
    final px = out.buffer.asUint16List();
    var p = 0;
    for (var j = y; j < y + h; j++) {
      var o = (u.start + x * u.stepX + j * u.stepY) * 3;
      for (var i = 0; i < w; i++, o += u.stepX * 3) {
        for (var c = 0; c < 3; c++) {
          px[p++] = _encoded16[r.rgb[o + c]];
        }
      }
    }
    return out;
  }

  static final Uint16List _encoded16 = Uint16List.fromList([
    for (final v in encodeTable16(proPhoto)) (v * 65535 + 0.5).toInt(),
  ]);

  /// The same RAW photo developed with another noise reduction.
  Future<Photo> withNoise(NoiseSettings noise, {int workers = 1}) =>
      decode(bytes, name: name, noise: noise, workers: workers);
}

img.Image _to8(img.Image im) {
  final out = img.Image(width: im.width, height: im.height);
  final s = im.buffer.asUint16List(), d = out.buffer.asUint8List();
  for (var i = 0; i < d.length; i++) {
    d[i] = (s[i] + 128) ~/ 257;
  }
  return out;
}

/// 16-bit linear -> encoded value (0..1) table for [space].
Float32List encodeTable16(ColorSpace space) {
  final t = Float32List(65536);
  for (var i = 0; i < 65536; i++) {
    t[i] = space.trc[0].toEncoded(i / 65535);
  }
  return t;
}

/// Where a pixel of the upright image is in the stored data, for an EXIF
/// orientation: index = start + x * stepX + y * stepY.
({int width, int height, int start, int stepX, int stepY}) uprightIndex(
    int w, int h, int orientation) {
  final o = orientation < 1 || orientation > 8 ? 1 : orientation;
  final last = w * h - 1;
  return switch (o) {
    1 => (width: w, height: h, start: 0, stepX: 1, stepY: w),
    2 => (width: w, height: h, start: w - 1, stepX: -1, stepY: w),
    3 => (width: w, height: h, start: last, stepX: -1, stepY: -w),
    4 => (width: w, height: h, start: last - w + 1, stepX: 1, stepY: -w),
    5 => (width: h, height: w, start: 0, stepX: w, stepY: 1),
    6 => (width: h, height: w, start: last - w + 1, stepX: -w, stepY: 1),
    7 => (width: h, height: w, start: last, stepX: -w, stepY: -1),
    _ => (width: h, height: w, start: w - 1, stepX: w, stepY: -1),
  };
}

PixelSource _rawPixels(RawImage raw) {
  final u = uprightIndex(raw.width, raw.height, raw.orientation);
  final trc = proPhoto.trc[0];
  return PixelSource(u.width, u.height, 0.994, (x, y, out) {
    final o = (u.start + x * u.stepX + y * u.stepY) * 3;
    for (var c = 0; c < 3; c++) {
      out[c] = trc.toEncoded(raw.rgb[o + c] / 65535);
    }
  });
}

/// Upright 8-bit ProPhoto (gamma 1.8) copy of a developed RAW image.
img.Image rawWorkingImage(RawImage raw) {
  final enc = encodeTable16(proPhoto);
  final to8 = Uint8List(65536);
  for (var i = 0; i < 65536; i++) {
    to8[i] = (enc[i] * 255 + 0.5).toInt();
  }
  final u = uprightIndex(raw.width, raw.height, raw.orientation);
  final im = img.Image(width: u.width, height: u.height);
  final px = im.buffer.asUint8List();
  var p = 0;
  for (var y = 0; y < u.height; y++) {
    var o = (u.start + y * u.stepY) * 3;
    for (var x = 0; x < u.width; x++, o += u.stepX * 3) {
      px[p++] = to8[raw.rgb[o]];
      px[p++] = to8[raw.rgb[o + 1]];
      px[p++] = to8[raw.rgb[o + 2]];
    }
  }
  return im;
}

/// The part of the sensor data behind a rectangle of the upright photo.
RawSensor sensorPart(RawSensor s, math.Rectangle<int> r) {
  final cw = s.crop[2], ch = s.crop[3];
  final u = uprightIndex(cw, ch, s.orientation);
  int at(int x, int y) => u.start + x * u.stepX + y * u.stepY;
  final a = at(r.left, r.top), b = at(r.right - 1, r.bottom - 1);
  final xs = [a % cw, b % cw]..sort(), ys = [a ~/ cw, b ~/ cw]..sort();
  return s.part(xs[0], ys[0], xs[1] - xs[0] + 1, ys[1] - ys[0] + 1);
}

/// Develops a small part with the given noise reduction and colours, upright,
/// for the screen (sRGB).
Future<img.Image> renderPart(
    RawSensor part, NoiseSettings noise, ColorProfile? profile) async {
  final raw = await developSensor(part, noise: noise);
  final u = uprightIndex(raw.width, raw.height, raw.orientation);
  final im = Photo._(Uint8List(0), img.Image(width: 1, height: 1), null, raw,
          proPhoto, true, null)
      .region(0, 0, u.width, u.height);
  return correctImage(im, proPhoto, profile, outSpace: ColorSpace.srgb);
}

/// Small JPEG picture of a photo file, for lists. A RAW file is read one
/// pixel group in several, which is enough at this size.
Future<Uint8List> thumbnailOf(Uint8List bytes, {int side = 160}) async {
  img.Image im;
  if (isRawFile(bytes)) {
    final s = readRaw(bytes);
    final k = math.max(1, math.max(s.width, s.height) ~/ (side * 4)) * 2;
    final w = s.width ~/ k * 2, h = s.height ~/ k * 2;
    final cfa = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final sy = (y >> 1) * k + (y & 1), sx = (x >> 1) * k + (x & 1);
        cfa[y * w + x] = s.cfa[sy * s.width + sx];
      }
    }
    final small = RawSensor(
      cfa: cfa,
      width: w,
      height: h,
      fullWidth: w,
      fullHeight: h,
      pattern: s.pattern,
      noise: s.noise,
      crop: [0, 0, w, h],
      neutral: s.neutral,
      camToXyz: s.camToXyz,
      exposure: s.exposure,
      gainMaps: null,
      orientation: s.orientation,
      ifd0: s.ifd0,
      notes: const [],
    );
    im = await renderPart(small, NoiseSettings.off, null);
  } else {
    final ph = await Photo.decode(bytes);
    im = correctImage(ph.image, ph.space, null, outSpace: ColorSpace.srgb);
  }
  final f = side / math.max(im.width, im.height);
  if (f < 1) {
    im = shrink(im, math.max(1, (im.width * f).round()),
        math.max(1, (im.height * f).round()));
  }
  return img.encodeJpg(im, quality: 80);
}

/// Moves a point placed by hand to the centre of the patch it is on. Returns
/// the point unchanged when the patch does not stand out (the white one).
math.Point<double> snapToPatch(
    PixelSource px, math.Point<double> p, double pitch) {
  if (pitch < 8) return p;
  const n = 81, half = n ~/ 2;
  final step = pitch * 0.8 / half;
  final v = Float32List(n * n * 3);
  final c = List<double>.filled(3, 0);
  for (var j = 0; j < n; j++) {
    for (var i = 0; i < n; i++) {
      final x = (p.x + (i - half) * step).floor();
      final y = (p.y + (j - half) * step).floor();
      final o = (j * n + i) * 3;
      if (x < 0 || y < 0 || x >= px.width || y >= px.height) {
        v[o] = v[o + 1] = v[o + 2] = -9;
        continue;
      }
      px.read(x, y, c);
      v.setAll(o, c);
    }
  }
  // Colour of the patch: median around the point.
  final ref = [
    for (var k = 0; k < 3; k++)
      ([
        for (var j = half - 4; j <= half + 4; j++)
          for (var i = half - 4; i <= half + 4; i++) v[(j * n + i) * 3 + k],
      ]..sort())[40],
  ];
  final tolerance = 0.06 + 0.12 * ref.reduce(math.max);
  final seen = Uint8List(n * n);
  final stack = [half * n + half];
  seen[stack.first] = 1;
  var count = 0, sx = 0, sy = 0;
  while (stack.isNotEmpty) {
    final q = stack.removeLast();
    final i = q % n, j = q ~/ n;
    if (i == 0 || j == 0 || i == n - 1 || j == n - 1) return p;
    count++;
    sx += i;
    sy += j;
    for (final t in [q - 1, q + 1, q - n, q + n]) {
      if (seen[t] != 0) continue;
      final o = t * 3;
      if ((v[o] - ref[0]).abs() < tolerance &&
          (v[o + 1] - ref[1]).abs() < tolerance &&
          (v[o + 2] - ref[2]).abs() < tolerance) {
        seen[t] = 1;
        stack.add(t);
      }
    }
  }
  // A patch covers 0.87 x 0.87 pitch; less when seen at an angle.
  final share = count * step * step / (pitch * pitch);
  if (share < 0.35 || share > 1.05) return p;
  return math.Point(
      p.x + (sx / count - half) * step, p.y + (sy / count - half) * step);
}

/// Chart found and profile measured on a photo.
class ChartMeasurement {
  final ChartLocation location;
  final PatchSamples samples;
  final ColorProfile profile;
  ChartMeasurement(this.location, this.samples, this.profile);
}

ChartMeasurement _measure(ChartLocation loc, PatchSamples s, Photo photo) =>
    ChartMeasurement(loc, s, fitProfile(s, photo.space,
        sourceName: photo.name, sourceKind: photo.isRaw ? 'raw' : 'jpeg', camera: photo.camera));

/// Finds the chart in an image. Two methods complete each other: squares on
/// a white border first, then areas without edges.
ChartLocation? locateChart(img.Image image, ColorSpace space,
    {bool lenient = false}) {
  final d = detectChartByPatches(image, space, accept: lenient ? 12 : 9);
  if (d != null) return d.location;
  final other = detectChartCandidates(image, maxSide: lenient ? 2000 : 1400);
  return chooseBestPlacement(
          other.candidates, (c) => samplePatches(PixelSource.image(image), c), space,
          lenient: lenient)
      ?.$1;
}

/// Finds the chart automatically and fits a profile. Null if not found.
ChartMeasurement? measureChart(Photo photo) {
  final loc = locateChart(photo.image, photo.space);
  return loc == null ? null : _measureAt(loc, photo);
}

ChartMeasurement _measureAt(ChartLocation loc, Photo photo) => _measure(
    loc, samplePatches(photo.pixels, loc, space: photo.space), photo);

/// Searches the chart only inside a zone the user drew around it, or the
/// part of the photo they zoomed on (image pixels, upright). The zone is
/// enlarged a little and searched at a finer scale than the whole photo, so
/// a small or busy chart is found more easily.
ChartMeasurement? measureChartIn(Photo photo, math.Rectangle<double> zone) {
  final im = photo.image;
  final mx = zone.width * 0.08, my = zone.height * 0.08;
  final x0 = math.max(0, (zone.left - mx).floor());
  final y0 = math.max(0, (zone.top - my).floor());
  final x1 = math.min(im.width, (zone.left + zone.width + mx).ceil());
  final y1 = math.min(im.height, (zone.top + zone.height + my).ceil());
  if (x1 - x0 < 24 || y1 - y0 < 24) return null;
  final crop = img.copyCrop(im, x: x0, y: y0, width: x1 - x0, height: y1 - y0);
  final found = locateChart(crop, photo.space, lenient: true);
  if (found == null) return null;
  final c = [
    for (final p in found.cornerCenters) math.Point(p.x + x0, p.y + y0),
  ];
  return _measureAt(ChartLocation.fromCorners(c[0], c[1], c[2], c[3]), photo);
}

/// Fits a profile with the chart placed by hand (centres of the corner
/// patches 1, 7, 22 and 28, in image pixels).
ChartMeasurement measureChartAt(Photo photo, List<math.Point<double>> corners) {
  final loc =
      ChartLocation.fromCorners(corners[0], corners[1], corners[2], corners[3]);
  return _measureAt(loc, photo);
}

/// A colour transform baked into a 3D lookup table: encoded [inSpace] ->
/// (optional profile) -> encoded [outSpace]. Values are stored 0..1.
class Lut3d {
  final int size;
  final Float32List table; // size^3 * 3, red index fastest
  Lut3d(this.size, this.table);

  factory Lut3d.build(
      ColorProfile? profile, ColorSpace inSpace, ColorSpace outSpace,
      {int size = 33}) {
    final n = size;
    final t = Float32List(n * n * n * 3);
    final direct = mulMat(outSpace.fromXyz, inSpace.toXyz);
    Mat3? pFrom, toProfile, fromProfile;
    if (profile != null) {
      pFrom = invert3(profile.spaceToXyz);
      toProfile = mulMat(pFrom, inSpace.toXyz);
      fromProfile = mulMat(outSpace.fromXyz, profile.spaceToXyz);
    }
    final lin = [
      for (var c = 0; c < 3; c++)
        [for (var i = 0; i < n; i++) inSpace.trc[c].toLinear(i / (n - 1))]
    ];
    var o = 0;
    for (var b = 0; b < n; b++) {
      for (var g = 0; g < n; g++) {
        for (var r = 0; r < n; r++) {
          final l = [lin[0][r], lin[1][g], lin[2][b]];
          Vec3 out;
          if (profile == null) {
            out = mulMatVec(direct, l);
          } else {
            final pl = mulMatVec(toProfile!, l);
            final c =
                profile.correctLinearMixed(pl, profile.spaceToXyz, pFrom!);
            out = mulMatVec(fromProfile!, c);
          }
          for (var c = 0; c < 3; c++) {
            t[o++] = outSpace.trc[c].toEncoded(out[c].clamp(0.0, 1.0));
          }
        }
      }
    }
    return Lut3d(n, t);
  }

  /// Interpolates the table at encoded input (r, g, b) in 0..1 and writes
  /// the three outputs to [res].
  void _lookup(double r, double g, double b, Float64List res) {
    final n = size;
    final sr = 3, sg = 3 * n, sb = 3 * n * n;
    final xr = r * (n - 1), xg = g * (n - 1), xb = b * (n - 1);
    final ir = math.min(n - 2, xr.floor()), ig = math.min(n - 2, xg.floor());
    final ib = math.min(n - 2, xb.floor());
    final fr = xr - ir, fg = xg - ig, fb = xb - ib;
    final base = ir * sr + ig * sg + ib * sb;
    // Tetrahedral interpolation: pick the tetrahedron by ordering the
    // fractions, then walk from corner 000 to 111 along it.
    int s1, s2;
    double w0, w1, w2, w3;
    if (fr >= fg) {
      if (fg >= fb) {
        s1 = sr; s2 = sr + sg; w0 = 1 - fr; w1 = fr - fg; w2 = fg - fb; w3 = fb;
      } else if (fr >= fb) {
        s1 = sr; s2 = sr + sb; w0 = 1 - fr; w1 = fr - fb; w2 = fb - fg; w3 = fg;
      } else {
        s1 = sb; s2 = sb + sr; w0 = 1 - fb; w1 = fb - fr; w2 = fr - fg; w3 = fg;
      }
    } else {
      if (fb >= fg) {
        s1 = sb; s2 = sb + sg; w0 = 1 - fb; w1 = fb - fg; w2 = fg - fr; w3 = fr;
      } else if (fb >= fr) {
        s1 = sg; s2 = sg + sb; w0 = 1 - fg; w1 = fg - fb; w2 = fb - fr; w3 = fr;
      } else {
        s1 = sg; s2 = sg + sr; w0 = 1 - fg; w1 = fg - fr; w2 = fr - fb; w3 = fb;
      }
    }
    final s3 = sr + sg + sb;
    final t = table;
    for (var c = 0; c < 3; c++) {
      res[c] = w0 * t[base + c] +
          w1 * t[base + s1 + c] +
          w2 * t[base + s2 + c] +
          w3 * t[base + s3 + c];
    }
  }

  /// Applies the table to 8-bit RGB pixels in place.
  void applyRgb8(Uint8List px) {
    final res = Float64List(3);
    const k = 1 / 255;
    for (var p = 0; p < px.length; p += 3) {
      _lookup(px[p] * k, px[p + 1] * k, px[p + 2] * k, res);
      px[p] = (res[0] * 255 + 0.5).toInt().clamp(0, 255);
      px[p + 1] = (res[1] * 255 + 0.5).toInt().clamp(0, 255);
      px[p + 2] = (res[2] * 255 + 0.5).toInt().clamp(0, 255);
    }
  }

  /// Applies the table to encoded 16-bit RGB pixels, 8-bit output.
  void applyRgb16(Uint16List src, Uint8List out) => _apply16(src, out, 255);

  /// Same with a 16-bit output.
  void applyRgb16To16(Uint16List src, Uint16List out) =>
      _apply16(src, out, 65535);

  void _apply16(Uint16List src, List<int> out, int max) {
    final res = Float64List(3);
    const k = 1 / 65535;
    for (var p = 0; p < src.length; p += 3) {
      _lookup(src[p] * k, src[p + 1] * k, src[p + 2] * k, res);
      out[p] = (res[0] * max + 0.5).toInt().clamp(0, max);
      out[p + 1] = (res[1] * max + 0.5).toInt().clamp(0, max);
      out[p + 2] = (res[2] * max + 0.5).toInt().clamp(0, max);
    }
  }

  /// The table as a .cube file, read by photo and video editors.
  String toCube(String title) {
    final b = StringBuffer()
      ..writeln('TITLE "${title.replaceAll(RegExp(r'["\r\n]'), ' ')}"')
      ..writeln('LUT_3D_SIZE $size')
      ..writeln('DOMAIN_MIN 0.0 0.0 0.0')
      ..writeln('DOMAIN_MAX 1.0 1.0 1.0');
    for (var i = 0; i < table.length; i += 3) {
      b.writeln('${table[i].toStringAsFixed(6)} '
          '${table[i + 1].toStringAsFixed(6)} '
          '${table[i + 2].toStringAsFixed(6)}');
    }
    return b.toString();
  }

  /// Applies the table to 16-bit linear pixels, encoded for the table's
  /// input space by [inEncode]; writes 16-bit or 8-bit encoded output.
  void applyLinear16(Uint16List src, Float32List inEncode,
      {Uint16List? out16, Uint8List? out8}) {
    final res = Float64List(3);
    for (var p = 0; p < src.length; p += 3) {
      _lookup(
          inEncode[src[p]], inEncode[src[p + 1]], inEncode[src[p + 2]], res);
      for (var c = 0; c < 3; c++) {
        final v = res[c] <= 0 ? 0.0 : (res[c] >= 1 ? 1.0 : res[c]);
        if (out16 != null) out16[p + c] = (v * 65535 + 0.5).toInt();
        if (out8 != null) out8[p + c] = (v * 255 + 0.5).toInt();
      }
    }
  }
}

/// Returns a corrected copy of 8-bit pixels in [space], output in
/// [outSpace] (the same space by default). A null profile only converts.
img.Image correctImage(img.Image src, ColorSpace space, ColorProfile? profile,
    {ColorSpace? outSpace}) {
  if (src.format == img.Format.uint16) {
    if (profile == null && (outSpace == null || identical(outSpace, space))) {
      return _to8(src);
    }
    final out = img.Image(width: src.width, height: src.height);
    Lut3d.build(profile, space, outSpace ?? space, size: 49)
        .applyRgb16(src.buffer.asUint16List(), out.buffer.asUint8List());
    return out;
  }
  final out = src.clone();
  if (profile == null && (outSpace == null || identical(outSpace, space))) {
    return out;
  }
  Lut3d.build(profile, space, outSpace ?? space)
      .applyRgb8(out.buffer.asUint8List());
  return out;
}

/// Corrects a JPEG file: same size, same metadata and ICC profile, new
/// colours.
Future<Uint8List> correctJpeg(Uint8List jpeg, ColorProfile profile,
    {int quality = 95}) async {
  final photo = await Photo.decode(jpeg);
  final corrected = correctImage(photo.image, photo.space, profile);
  return encodeJpegLike(corrected, jpeg, quality: quality);
}

/// Corrects a TIFF: same size, bit depth, metadata and ICC profile.
Future<Uint8List> correctTiff(Uint8List bytes, ColorProfile profile) async {
  final t = readTiff(bytes);
  final icc = t.icc;
  final space = (icc == null ? null : ColorSpace.fromIcc(icc)) ?? ColorSpace.srgb;
  final im = t.image;
  final meta = _metadataFromDng(t.ifd0);
  for (final tag in const [0x2BC, 0x83BB]) {
    // XMP and IPTC
    final e = t.ifd0[tag];
    final c = e == null ? null : OutEntry.copy(e);
    if (c != null) meta.entries.add(c);
  }
  if (t.is16) {
    final px = im.buffer.asUint16List();
    Lut3d.build(profile, space, space, size: 65).applyRgb16To16(px, px);
    return _writeTiffRgb(px, 16, im.width, im.height, meta, icc);
  }
  final px = im.buffer.asUint8List();
  Lut3d.build(profile, space, space).applyRgb8(px);
  return _writeTiffRgb(px, 8, im.width, im.height, meta, icc);
}

/// Corrects a JPEG or a TIFF in its own format.
Future<Uint8List> correctInPlace(Uint8List bytes, ColorProfile profile,
        {int quality = 95}) =>
    isTiff(bytes)
        ? correctTiff(bytes, profile)
        : correctJpeg(bytes, profile, quality: quality);

/// The correction as a .cube table, sRGB in and out. Only for a profile
/// measured on a JPEG or a TIFF: RAW files start from sensor data that other
/// software does not show the same way.
String profileToCube(ColorProfile profile, String title) =>
    Lut3d.build(profile, ColorSpace.srgb, ColorSpace.srgb).toCube(title);

/// Output formats for a corrected RAW file.
enum RawOutput { tiff16AdobeRgb, jpegSrgb }

/// Corrects a developed RAW file and writes it as a 16-bit Adobe RGB TIFF
/// or an sRGB JPEG, with the DNG's metadata (EXIF, GPS) and orientation.
Uint8List correctRaw(RawImage raw, ColorProfile profile, RawOutput format,
    {int quality = 95}) {
  final jpeg = format == RawOutput.jpegSrgb;
  final outSpace = jpeg ? ColorSpace.srgb : ColorSpace.adobeRgb;
  // A finer table: RAW data keeps more tonal precision than JPEG.
  final lut = Lut3d.build(profile, proPhoto, outSpace, size: 65);
  final enc = encodeTable16(proPhoto);
  final meta = _metadataFromDng(raw.ifd0);
  final icc = buildIccProfile(
      outSpace, jpeg ? 'sRGB IEC61966-2.1' : 'Adobe RGB (1998)');

  if (jpeg) {
    final im = img.Image(width: raw.width, height: raw.height);
    lut.applyLinear16(raw.rgb, enc, out8: im.buffer.asUint8List());
    final encoded = img.encodeJpg(im, quality: quality);
    final exif = writeTiff(meta);
    final segs = <JpegSegment>[
      JpegSegment(
          0xE1, Uint8List.fromList([...'Exif'.codeUnits, 0, 0, ...exif])),
      JpegSegment(0xE2,
          Uint8List.fromList([...'ICC_PROFILE'.codeUnits, 0, 1, 1, ...icc])),
    ];
    return JpegMetadata(segs).spliceInto(encoded);
  }

  final px = Uint16List(raw.rgb.length);
  lut.applyLinear16(raw.rgb, enc, out16: px);
  return _writeTiffRgb(px, 16, raw.width, raw.height, meta, icc);
}

/// Writes 8- or 16-bit RGB pixels.
Uint8List _writeTiffRgb(
    List<int> px, int bits, int w, int h, OutIfd meta, Uint8List? icc) {
  // Deflate with horizontal differencing, in strips of 32 rows.
  const rowsPerStrip = 32;
  final strips = <Uint8List>[];
  final rowLen = w * 3, size = bits ~/ 8;
  final enc = ZLibEncoder(level: 6);
  for (var y0 = 0; y0 < h; y0 += rowsPerStrip) {
    final rows = math.min(rowsPerStrip, h - y0);
    final bytes = Uint8List(rows * rowLen * size);
    var o = 0;
    for (var y = y0; y < y0 + rows; y++) {
      final s = y * rowLen;
      for (var i = 0; i < rowLen; i++) {
        final v = i < 3 ? px[s + i] : px[s + i] - px[s + i - 3];
        bytes[o++] = v;
        if (size == 2) bytes[o++] = v >> 8;
      }
    }
    strips.add(Uint8List.fromList(enc.convert(bytes)));
  }
  final ifd = OutIfd([
    ...meta.entries,
    OutEntry.long(0x100, [w]),
    OutEntry.long(0x101, [h]),
    OutEntry.short(0x102, [bits, bits, bits]),
    OutEntry.short(0x103, [8]), // Deflate
    OutEntry.short(0x106, [2]), // RGB
    OutEntry.offsetsOf(0x111, strips),
    OutEntry.short(0x115, [3]),
    OutEntry.long(0x116, [rowsPerStrip]),
    OutEntry.long(0x117, [for (final s in strips) s.length]),
    OutEntry.short(0x11C, [1]),
    OutEntry.short(0x13D, [2]), // horizontal predictor
    if (icc != null) OutEntry.undefined(0x8773, icc),
  ]);
  return writeTiff(ifd);
}

const _ifd0Tags = {
  0x10E, 0x10F, 0x110, 0x112, 0x11A, 0x11B, 0x128, 0x131, 0x132, 0x13B,
  0x8298,
};
const _exifTags = {
  0x829A, 0x829D, 0x8822, 0x8824, 0x8827, 0x8828, 0x8830, 0x8831, 0x8832,
  0x9000, 0x9003, 0x9004, 0x9010, 0x9011, 0x9012, 0x9201, 0x9202, 0x9203,
  0x9204, 0x9205, 0x9206, 0x9207, 0x9208, 0x9209, 0x920A, 0x9286, 0x9290,
  0x9291, 0x9292, 0xA20E, 0xA20F, 0xA210, 0xA217, 0xA401, 0xA402, 0xA403,
  0xA404, 0xA405, 0xA406, 0xA407, 0xA408, 0xA409, 0xA40A, 0xA40C, 0xA420,
  0xA430, 0xA431, 0xA432, 0xA433, 0xA434, 0xA435,
};

/// Metadata of a DNG as an output IFD0 (with EXIF and GPS sub-IFDs).
OutIfd _metadataFromDng(TiffIfd ifd0) {
  final main = <OutEntry>[];
  final exif = <OutEntry>[];
  void take(Map<int, TiffEntry> from) {
    for (final e in from.values) {
      final c = OutEntry.copy(e);
      if (c == null) continue;
      if (_ifd0Tags.contains(e.tag) && !main.any((m) => m.tag == e.tag)) {
        main.add(c);
      } else if (_exifTags.contains(e.tag) &&
          !exif.any((m) => m.tag == e.tag)) {
        exif.add(c);
      }
    }
  }

  take(ifd0.entries);
  if (ifd0.exif != null) take(ifd0.exif!.entries);
  if (!exif.any((e) => e.tag == 0x9000)) {
    exif.add(OutEntry.undefined(0x9000, Uint8List.fromList('0232'.codeUnits)));
  }
  main.add(OutEntry.ifd(0x8769, OutIfd(exif)));
  final gps = ifd0.gps;
  if (gps != null) {
    final entries = [for (final e in gps.entries.values) OutEntry.copy(e)]
        .whereType<OutEntry>()
        .toList();
    if (entries.isNotEmpty) main.add(OutEntry.ifd(0x8825, OutIfd(entries)));
  }
  return OutIfd(main);
}

/// Downscaled copy for display: 8 bits, or 16 bits for a RAW file so that a
/// strong brightening does not show steps.
img.Image makePreview(Photo photo, {int maxSide = 2048}) {
  final raw = photo.raw;
  final im = photo.image;
  final s = maxSide / math.max(im.width, im.height);
  int side(int v) => s >= 1 ? v : math.max(1, (v * s).round());
  if (raw == null) {
    final src = photo.deep ?? im;
    return s >= 1 ? src : shrink(src, side(im.width), side(im.height));
  }
  // Averaged in linear light, then encoded.
  final stored = img.Image.fromBytes(
      width: raw.width,
      height: raw.height,
      bytes: raw.rgb.buffer,
      format: img.Format.uint16);
  final small = s >= 1
      ? stored
      : shrink(stored, side(raw.width), side(raw.height));
  final src = small.buffer.asUint16List();
  final enc = encodeTable16(proPhoto);
  final u = uprightIndex(small.width, small.height, raw.orientation);
  final out =
      img.Image(width: u.width, height: u.height, format: img.Format.uint16);
  final px = out.buffer.asUint16List();
  var p = 0;
  for (var y = 0; y < u.height; y++) {
    var o = (u.start + y * u.stepY) * 3;
    for (var x = 0; x < u.width; x++, o += u.stepX * 3) {
      for (var c = 0; c < 3; c++) {
        px[p++] = (enc[src[o + c]] * 65535 + 0.5).toInt();
      }
    }
  }
  return out;
}

/// Display colour (8-bit sRGB) of a Lab value, for swatches.
List<int> labToSrgb8(Vec3 lab) {
  final l = ColorSpace.srgb.labToLinear(lab);
  final e = ColorSpace.srgb.linearToEncoded([
    for (final v in l) v.clamp(0.0, 1.0),
  ]);
  return [for (final v in e) (v * 255).round().clamp(0, 255)];
}
