import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../core/engine.dart';
import 'jobs.dart';

/// Which profile corrects the open photo.
enum CorrectionSource { chart, profile }

/// What the chart search found on the open photo.
enum ChartState { none, searching, found, missing }

/// A photo opened recently, shown on the home screen.
class RecentPhoto {
  final String path;
  final String name;
  final bool raw;
  final DateTime when;
  final bool corrected;
  final String? thumbnail; // small JPEG in the support folder
  RecentPhoto(
    this.path,
    this.name,
    this.raw,
    this.when,
    this.corrected,
    this.thumbnail,
  );

  Map<String, dynamic> toJson() => {
    'path': path,
    'name': name,
    'raw': raw,
    'when': when.toIso8601String(),
    'corrected': corrected,
    if (thumbnail != null) 'thumbnail': thumbnail,
  };

  static RecentPhoto fromJson(Map<String, dynamic> j) => RecentPhoto(
    j['path'] as String,
    j['name'] as String,
    j['raw'] as bool? ?? false,
    DateTime.parse(j['when'] as String),
    j['corrected'] as bool? ?? false,
    j['thumbnail'] as String?,
  );
}

/// Everything the screens show and every action they offer. The phone and
/// the Windows layouts are two views of this one state.
class AppState extends ChangeNotifier {
  static const _camera = MethodChannel('calibration_couleur/camera');
  static const _media = MethodChannel('calibration_couleur/media');

  /// Messages for the user (shown as snack bars by the screens).
  final _messages = StreamController<String>.broadcast();
  Stream<String> get messages => _messages.stream;

  Photo? photo;
  String? photoPath;
  img.Image? _previewSrc; // downscaled upright pixels, photo's own space
  ui.Image? shownOriginal;
  ui.Image? shownCorrected;

  ColorProfile? activeProfile; // remembered between sessions
  ColorProfile? chartProfile; // measured on the open photo
  ChartLocation? chart;
  ChartState chartState = ChartState.none;
  CorrectionSource source = CorrectionSource.profile;

  /// Corner centres placed by hand so far (image pixels), in the order
  /// patch 1, 7, 22, 28. Null when not placing corners.
  List<math.Point<double>>? manual;

  String? busy;
  int quality = 95;
  bool captureRaw = false;

  /// Noise reduction of RAW photos, kept from one photo to the next.
  NoiseSettings noise = NoiseSettings.auto;
  String? lastFolder; // computer: folder of the last photo opened

  /// Original shown while the Space key is held (Windows), and whether the
  /// patch squares of the detected chart are drawn on the photo.
  bool peekBefore = false;
  bool showGrid = false;

  /// Designating the chart: the zone drawn around it (image pixels), and
  /// the part of the photo on screen, used when no zone is drawn.
  bool designating = false;
  math.Rectangle<double>? zone;
  math.Rectangle<double>? _visible;

  /// Profiles kept by the app, newest first.
  List<StoredProfile> library = [];

  /// Zoom and pan of the photo, kept when switching before / after.
  final viewer = TransformationController();
  List<RecentPhoto> recents = [];

  static const cornerHelp = [
    'Touche le centre du patch 1 (bleu, coin haut gauche de la mire).',
    'Touche le centre du patch 7 (jaune, coin haut droit).',
    'Touche le centre du patch 22 (blanc, coin bas gauche).',
    'Touche le centre du patch 28 (noir, coin bas droit).',
  ];

  bool get canCapture => Platform.isAndroid;
  bool get idle => busy == null;

  ColorProfile? get usedProfile =>
      source == CorrectionSource.chart ? chartProfile : activeProfile;

  /// A profile measured on a JPEG does not suit a RAW file, and the reverse.
  bool kindMismatch(ColorProfile? p) {
    final ph = photo;
    if (ph == null || p == null) return false;
    return p.sourceKind != (ph.isRaw ? 'raw' : 'jpeg');
  }

  void _say(String text) => _messages.add(text);

  void _set(void Function() change) {
    change();
    notifyListeners();
  }

  @override
  void dispose() {
    viewer.dispose();
    _messages.close();
    super.dispose();
  }

  // ------------------------------------------------------------ storage

  Future<Directory> _support() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return dir;
  }

  Future<File> _file(String name) async =>
      File('${(await _support()).path}${Platform.pathSeparator}$name');

  Future<void> init() async {
    try {
      final f = await _file('dernier_profil.json');
      if (await f.exists()) {
        activeProfile = ColorProfile.fromJson(
          jsonDecode(await f.readAsString()) as Map<String, dynamic>,
        );
      }
    } catch (_) {
      // A broken remembered profile is simply ignored.
    }
    try {
      final f = await _file('reglages.json');
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        quality = j['quality'] as int? ?? quality;
        captureRaw = j['captureRaw'] as bool? ?? captureRaw;
        showGrid = j['showGrid'] as bool? ?? showGrid;
        lastFolder = j['lastFolder'] as String?;
        if (j['noise'] is Map<String, dynamic>) {
          noise = NoiseSettings.fromJson(j['noise'] as Map<String, dynamic>);
        }
      }
    } catch (_) {}
    try {
      final f = await _file('recentes.json');
      if (await f.exists()) {
        recents = [
          for (final j in jsonDecode(await f.readAsString()) as List)
            RecentPhoto.fromJson(j as Map<String, dynamic>),
        ];
        recents.removeWhere(
          (r) => !r.path.startsWith('content://') && !File(r.path).existsSync(),
        );
        // Clean up duplicates left by earlier versions.
        final seen = <String>{};
        recents.retainWhere((r) => seen.add(r.name));
      }
    } catch (_) {}
    await _loadLibrary();
    // No remembered profile: start with the latest chart measured.
    if (activeProfile == null && library.isNotEmpty) {
      activeProfile = library.first.profile;
    }
    notifyListeners();
  }

  // ------------------------------------------------------------ library

  Future<Directory> _libraryDir() async {
    final d = Directory(
      '${(await _support()).path}${Platform.pathSeparator}profils',
    );
    await d.create(recursive: true);
    return d;
  }

  Future<void> _loadLibrary() async {
    final list = <StoredProfile>[];
    try {
      await for (final f in (await _libraryDir()).list()) {
        if (f is! File || !f.path.toLowerCase().endsWith('.json')) continue;
        try {
          final p = ColorProfile.fromJson(
            jsonDecode(await f.readAsString()) as Map<String, dynamic>,
          );
          list.add(StoredProfile(f.path, p));
        } catch (_) {}
      }
    } catch (_) {}
    list.sort((a, b) => b.profile.created.compareTo(a.profile.created));
    library = list;
  }

  /// Keeps a copy of a profile in the app (at most 30, newest kept).
  Future<void> _storeInLibrary(ColorProfile p) async {
    try {
      final dir = await _libraryDir();
      // One profile per photo: measuring the same photo again replaces it.
      for (final old in library.where(
        (sp) => p.sourceName != null && sp.profile.sourceName == p.sourceName,
      )) {
        try {
          await File(old.path).delete();
        } catch (_) {}
      }
      final f = File(
        '${dir.path}${Platform.pathSeparator}profil_${p.created.millisecondsSinceEpoch}.json',
      );
      await f.writeAsString(jsonEncode(p.withMix(CorrectionMix.full).toJson()));
      await _loadLibrary();
      for (final old in library.skip(30)) {
        try {
          await File(old.path).delete();
        } catch (_) {}
      }
      if (library.length > 30) library = library.sublist(0, 30);
      notifyListeners();
    } catch (_) {}
  }

  /// Makes a kept profile the active one.
  Future<void> useStoredProfile(StoredProfile sp) async {
    _set(() {
      activeProfile = sp.profile;
      source = CorrectionSource.profile;
    });
    await _rememberProfile(sp.profile);
    await _refreshCorrected();
  }

  Future<void> deleteStoredProfile(StoredProfile sp) async {
    try {
      await File(sp.path).delete();
    } catch (_) {}
    _set(() => library.remove(sp));
  }

  Future<void> _rememberProfile(ColorProfile? p) async {
    try {
      final f = await _file('dernier_profil.json');
      if (p == null) {
        if (await f.exists()) await f.delete();
      } else {
        await f.writeAsString(jsonEncode(p.toJson()));
      }
    } catch (_) {}
  }

  Future<void> _saveSettings() async {
    try {
      await (await _file('reglages.json')).writeAsString(
        jsonEncode({
          'quality': quality,
          'captureRaw': captureRaw,
          'showGrid': showGrid,
          'lastFolder': ?lastFolder,
          'noise': noise.toJson(),
        }),
      );
    } catch (_) {}
  }

  Future<void> _saveRecents() async {
    try {
      await (await _file('recentes.json'))
          .writeAsString(jsonEncode([for (final r in recents) r.toJson()]));
    } catch (_) {}
  }

  Future<void> _addRecent(
    String path,
    String name,
    bool raw, {
    bool corrected = false,
    img.Image? thumbSource,
  }) async {
    String? thumb;
    // The same photo opened twice can come with two paths (Android copies a
    // picked file to a new cache folder each time): one entry per name.
    bool same(RecentPhoto r) => r.path == path || r.name == name;
    final old = recents.where(same).firstOrNull;
    if (thumbSource != null) {
      try {
        final small = img.copyResize(
          thumbSource,
          width: thumbSource.width >= thumbSource.height ? 160 : null,
          height: thumbSource.width < thumbSource.height ? 160 : null,
        );
        final f = await _file(
          'vignette_${path.hashCode.toRadixString(16)}.jpg',
        );
        await f.writeAsBytes(img.encodeJpg(small, quality: 80));
        thumb = f.path;
      } catch (_) {}
    }
    recents.removeWhere(same);
    recents.insert(
      0,
      RecentPhoto(
        path,
        name,
        raw,
        DateTime.now(),
        corrected || (old?.corrected ?? false),
        thumb ?? old?.thumbnail,
      ),
    );
    if (recents.length > 6) recents = recents.sublist(0, 6);
    notifyListeners();
    await _saveRecents();
  }

  void setPeek(bool v) {
    if (v != peekBefore) _set(() => peekBefore = v);
  }

  void toggleGrid() {
    _set(() => showGrid = !showGrid);
    _saveSettings();
  }

  void setQuality(int q) {
    _set(() => quality = q);
    _saveSettings();
  }

  // ------------------------------------------------------------ helpers

  Future<T?> _run<T>(String message, Future<T> Function() job) async {
    _set(() => busy = message);
    try {
      return await job();
    } catch (e) {
      _say('Erreur : $e');
      return null;
    } finally {
      _set(() => busy = null);
    }
  }

  Future<ui.Image> _toUiImage(img.Image im) {
    final rgba = im.convert(numChannels: 4, alpha: 255);
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba.toUint8List(),
      im.width,
      im.height,
      ui.PixelFormat.rgba8888,
      c.complete,
    );
    return c.future;
  }

  Future<void> _refreshCorrected() async {
    final src = _previewSrc, ph = photo, p = usedProfile;
    if (src == null || ph == null || p == null) {
      _set(() => shownCorrected = null);
      return;
    }
    final corrected = await displayJob(src, ph.space, p, ph.isRaw);
    final shown = await _toUiImage(corrected);
    if (identical(ph, photo)) _set(() => shownCorrected = shown);
  }

  static String baseName(String name) {
    final i = name.lastIndexOf('.');
    return i > 0 ? name.substring(0, i) : name;
  }

  // ------------------------------------------------------------ opening

  /// Lets the user pick a JPEG or DNG. Returns true once it is open.
  Future<bool> pickPhoto() async {
    // Android does not know every RAW MIME type: list all files there and
    // check the extension here.
    final files = await FilePicker.pickFiles(
      dialogTitle: 'Ouvrir une photo JPEG ou RAW (DNG)',
      initialDirectory: Platform.isAndroid ? null : lastFolder,
      type: Platform.isAndroid ? FileType.any : FileType.custom,
      allowedExtensions: Platform.isAndroid
          ? null
          : const ['jpg', 'jpeg', 'dng'],
    );
    if (files.isEmpty) return false;
    final file = files.first;
    final ext = file.name.toLowerCase().split('.').last;
    if (!const ['jpg', 'jpeg', 'dng'].contains(ext)) {
      _say('Formats acceptés : JPEG et DNG.');
      return false;
    }
    final path = file.path;
    if (path != null && !Platform.isAndroid) {
      lastFolder = File(path).parent.path;
      unawaited(_saveSettings());
    }
    return _open(file.name, file.readAsBytes, path: path);
  }

  Future<bool> openPath(String path, {String? name}) {
    if (path.startsWith('content://')) {
      return _open(name ?? 'photo', () async {
        final b = await _media.invokeMethod<Uint8List>('read', {'uri': path});
        if (b == null) throw 'fichier illisible';
        return b;
      }, path: path);
    }
    return _open(
      name ?? path.split(RegExp(r'[\\/]')).last,
      () => File(path).readAsBytes(),
      path: path,
    );
  }

  /// Photos of the phone (JPEG and DNG), newest first. Null when the user
  /// refused access to the photos.
  Future<List<MediaItem>?> listMedia() async {
    try {
      final r = await _media.invokeListMethod<Map>('list');
      if (r == null) return null;
      final items = [for (final m in r) MediaItem.fromMap(m)];
      items.sort((a, b) => b.date.compareTo(a.date));
      return items;
    } on PlatformException catch (e) {
      _say(e.message ?? 'Accès aux photos impossible.');
      return null;
    }
  }

  final _thumbs = <String, Future<Uint8List?>>{};

  Future<Uint8List?> thumbnail(String uri) => _thumbs.putIfAbsent(
    uri,
    () => _media
        .invokeMethod<Uint8List>('thumbnail', {'uri': uri, 'size': 256})
        .catchError((_) => null),
  );

  /// Opens the phone's camera. Returns true once the new photo is open.
  Future<bool> capture() async {
    try {
      final r = await _camera.invokeMapMethod<String, dynamic>('capture', {
        'raw': captureRaw,
      });
      if (r == null) return false;
      final raw = r['raw'] as bool? ?? false;
      if (raw != captureRaw) {
        captureRaw = raw;
        unawaited(_saveSettings());
      }
      final note = r['note'] as String?;
      if (note != null) _say(note);
      return await openPath(r['path'] as String);
    } on PlatformException catch (e) {
      _say(e.message ?? 'La prise de vue a échoué.');
      return false;
    }
  }

  void setCaptureRaw(bool raw) {
    _set(() => captureRaw = raw);
    _saveSettings();
  }

  Future<bool> _open(
    String name,
    Future<Uint8List> Function() read, {
    String? path,
  }) async {
    final ok = await _run('Ouverture de $name…', () async {
      final bytes = await read();
      final ph = await decodePhotoJob(bytes, name, noise);
      final preview = await previewJob(ph);
      final display = ph.isRaw
          ? await displayJob(preview, ph.space, null, true)
          : preview;
      final shown = await _toUiImage(display);
      // The chart of the previous photo becomes the profile for this one.
      final previous = chartProfile;
      if (previous != null && source == CorrectionSource.chart) {
        activeProfile = previous;
        unawaited(_rememberProfile(previous));
      }
      _set(() {
        photo = ph;
        photoPath = path;
        _previewSrc = preview;
        shownOriginal = shown;
        shownCorrected = null;
        chart = null;
        chartProfile = null;
        chartState = ChartState.searching;
        manual = null;
        source = CorrectionSource.profile;
        peekBefore = false;
        designating = false;
        zone = null;
        viewer.value = Matrix4.identity();
      });
      if (!ph.spaceFromIcc) {
        _say('Pas de profil ICC lisible dans la photo : sRGB supposé.');
      }
      final notes = ph.raw?.notes
          .where((n) => n.contains('non appliquée') || n.contains('ignoré'))
          .toList();
      if (notes != null && notes.isNotEmpty) _say(notes.join(' · '));
      if (path != null) {
        unawaited(_addRecent(path, name, ph.isRaw, thumbSource: display));
      }
      return true;
    });
    if (ok != true) return false;
    unawaited(_refreshCorrected());
    unawaited(_searchChart());
    return true;
  }

  // ------------------------------------------------------------ the chart

  Future<void> _searchChart() async {
    final ph = photo;
    if (ph == null) return;
    _set(() => chartState = ChartState.searching);
    ChartMeasurement? m;
    try {
      m = await measureAutoJob(ph);
    } catch (_) {
      m = null;
    }
    if (!identical(ph, photo)) return;
    if (m == null) {
      _set(() => chartState = ChartState.missing);
      return;
    }
    await _useMeasurement(m);
  }

  Future<void> _useMeasurement(ChartMeasurement m) async {
    unawaited(_storeInLibrary(m.profile));
    _set(() {
      chart = m.location;
      chartProfile = m.profile;
      chartState = ChartState.found;
      source = CorrectionSource.chart;
    });
    await _refreshCorrected();
  }

  void startManual() => _set(() {
    designating = false;
    zone = null;
    manual = [];
  });
  void cancelManual() => _set(() => manual = null);

  void startDesignate() => _set(() {
    manual = null;
    zone = null;
    designating = true;
  });
  void cancelDesignate() => _set(() {
    designating = false;
    zone = null;
  });
  void setZone(math.Rectangle<double> r) => _set(() => zone = r);
  void setVisible(math.Rectangle<double> r) => _visible = r;

  /// Searches the chart in the drawn zone, or in the part of the photo on
  /// screen when no zone was drawn.
  Future<void> searchZone() async {
    final ph = photo;
    var z = zone;
    if (ph == null) return;
    if (z == null || z.width < 8 || z.height < 8) {
      z =
          _visible ??
          math.Rectangle(
            0,
            0,
            ph.image.width.toDouble(),
            ph.image.height.toDouble(),
          );
    }
    final area = z;
    final m = await _run(
      'Recherche de la mire dans la zone…',
      () => measureZoneJob(ph, area),
    );
    if (!identical(ph, photo)) return;
    if (m == null) {
      _say(
        'Mire non trouvée dans cette zone. Entoure-la de plus près, '
        'ou place les 4 coins.',
      );
      return;
    }
    _set(() {
      designating = false;
      zone = null;
      // Back to the whole photo: the zoom chosen to designate the chart no
      // longer fits once the panel below the photo changes.
      viewer.value = Matrix4.identity();
    });
    await _useMeasurement(m);
  }

  Future<void> tapManual(math.Point<double> p) async {
    final pts = manual;
    final ph = photo;
    if (pts == null || ph == null || !idle) return;
    // A new list each time, so that the photo repaints the new point.
    final corners = [...pts, p];
    _set(() => manual = corners);
    if (corners.length < 4) return;
    _set(() => manual = null);
    final m = await _run(
      'Mesure de la mire…',
      () => measureManualJob(ph, corners),
    );
    if (m != null) {
      viewer.value = Matrix4.identity();
      await _useMeasurement(m);
    }
  }

  void setSource(CorrectionSource s) {
    if (s == source) return;
    _set(() => source = s);
    _refreshCorrected();
  }

  /// Sets how much of the correction is applied, on the profile in use.
  void setMix(CorrectionMix m) {
    if (source == CorrectionSource.chart && chartProfile != null) {
      _set(() => chartProfile = chartProfile!.withMix(m));
    } else if (activeProfile != null) {
      _set(() => activeProfile = activeProfile!.withMix(m));
      _rememberProfile(activeProfile);
    } else {
      return;
    }
    _refreshCorrected();
  }

  // ------------------------------------------------------------ profiles

  /// Loads a profile file from anywhere (the kept ones are in [library]).
  Future<void> loadProfile() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: 'Charger un profil (.json)',
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    if (files.isEmpty) return;
    if (!files.first.name.toLowerCase().endsWith('.json')) {
      _say('Un profil est un fichier .json.');
      return;
    }
    await _run('Chargement du profil…', () async {
      final text = utf8.decode(await files.first.readAsBytes());
      final p = ColorProfile.fromJson(jsonDecode(text) as Map<String, dynamic>);
      _set(() {
        activeProfile = p;
        source = CorrectionSource.profile;
      });
      await _rememberProfile(p);
      await _storeInLibrary(p);
      await _refreshCorrected();
    });
  }

  Future<void> exportProfile() async {
    final p = usedProfile ?? activeProfile;
    if (p == null) return;
    final base = baseName(p.sourceName ?? 'profil');
    final bytes = Uint8List.fromList(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(p.toJson())),
    );
    final uri = await FilePicker.saveFile(
      dialogTitle: 'Enregistrer le profil',
      fileName: '${base}_profil.json',
      bytes: bytes,
      mimeType: 'application/json',
    );
    if (uri != null) _say('Profil enregistré.');
  }

  void forgetProfile() {
    _set(() {
      activeProfile = null;
      if (source == CorrectionSource.profile) shownCorrected = null;
    });
    _rememberProfile(null);
  }

  // ------------------------------------------------------------ saving

  /// Rough size of the saved file, in megabytes.
  double estimatedSizeMb(RawOutput? format) {
    final ph = photo;
    if (ph == null) return 0;
    final px = ph.image.width * ph.image.height;
    if (format == RawOutput.tiff16AdobeRgb) return px * 5.5 / 1e6;
    if (format == RawOutput.jpegSrgb) return px * 1.1 / 1e6;
    return ph.bytes.length / 1e6;
  }

  String suggestedName(RawOutput? format) {
    final tiff = format == RawOutput.tiff16AdobeRgb;
    return '${baseName(photo?.name ?? 'photo')}_calibree.${tiff ? 'tif' : 'jpg'}';
  }

  /// Corrects the photo at full definition and asks where to save it.
  Future<bool> savePhoto(RawOutput? format) async {
    final ph = photo, p = usedProfile;
    if (ph == null || p == null) return false;
    final q = quality;
    final raw = ph.raw;
    final fmt = raw == null ? null : (format ?? RawOutput.tiff16AdobeRgb);
    final out = await _run('Correction en pleine définition…', () async {
      if (raw != null) return correctRawJob(raw, p, fmt!, q);
      return correctJpegJob(ph.bytes, p, q);
    });
    if (out == null) return false;
    final tiff = fmt == RawOutput.tiff16AdobeRgb;
    final uri = await FilePicker.saveFile(
      dialogTitle: 'Enregistrer la photo corrigée',
      fileName: suggestedName(fmt),
      bytes: out,
      mimeType: tiff ? 'image/tiff' : 'image/jpeg',
    );
    if (uri == null) return false;
    // The chart of this photo becomes the profile for the next ones.
    if (source == CorrectionSource.chart) {
      _set(() => activeProfile = p);
      unawaited(_rememberProfile(p));
    }
    final path = photoPath;
    if (path != null) {
      unawaited(
        _addRecent(path, ph.name ?? 'photo', ph.isRaw, corrected: true),
      );
    }
    _say('Photo enregistrée.');
    return true;
  }
}

/// A profile kept by the app, in its support folder.
class StoredProfile {
  final String path;
  final ColorProfile profile;
  StoredProfile(this.path, this.profile);
}

/// A photo of the phone's gallery.
class MediaItem {
  final String uri;
  final String name;
  final bool raw;
  final DateTime date;
  MediaItem(this.uri, this.name, this.raw, this.date);

  static MediaItem fromMap(Map m) {
    final taken = (m['taken'] as num?)?.toInt() ?? 0;
    final modified = (m['modified'] as num?)?.toInt() ?? 0;
    final name = m['name'] as String? ?? 'photo';
    return MediaItem(
      m['uri'] as String,
      name,
      (m['mime'] as String? ?? '').contains('dng') ||
          name.toLowerCase().endsWith('.dng'),
      DateTime.fromMillisecondsSinceEpoch(taken > 0 ? taken : modified * 1000),
    );
  }
}
