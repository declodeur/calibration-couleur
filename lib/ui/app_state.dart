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
import '../core/live_check.dart';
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

  /// Corner patch centres being adjusted by hand (image pixels), in the
  /// order patch 1, 7, 22, 28. Null when not adjusting.
  List<math.Point<double>>? corners;

  /// Visible part of the photo at full definition, when zoomed in closer
  /// than the preview allows.
  PhotoDetail? detail;
  Timer? _detailTimer;
  int _detailRun = 0;

  /// Photos lined up for one correction (batch), or opened on the computer.
  List<BatchItem> batch = [];
  bool batchRunning = false;
  bool _batchStop = false;

  /// Photos sent by another app, for the screens to open.
  final _incoming = StreamController<List<SharedPhoto>>.broadcast();
  Stream<List<SharedPhoto>> get incoming => _incoming.stream;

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

  bool get canCapture => Platform.isAndroid;
  bool get idle => busy == null;

  ColorProfile? get usedProfile =>
      source == CorrectionSource.chart ? chartProfile : activeProfile;

  /// Why [p] does not suit the open photo, null if it does.
  String? mismatch(ColorProfile? p) => p == null ? null : photo?.mismatch(p);

  /// Shown converted to sRGB.
  static bool _wide(Photo ph) => ph.isRaw || ph.fromTiff;

  void _say(String text) => _messages.add(text);
  void say(String text) => _say(text);

  void _set(void Function() change) {
    change();
    notifyListeners();
  }

  @override
  void dispose() {
    viewer.dispose();
    _detailTimer?.cancel();
    _messages.close();
    _incoming.close();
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
    if (Platform.isAndroid) {
      _camera.setMethodCallHandler(_viewfinder);
      _media.setMethodCallHandler((call) async {
        if (call.method == 'shared') _receive(call.arguments as List?);
      });
      try {
        _receive(await _media.invokeListMethod<Map>('takeShared'));
      } catch (_) {}
    }
  }

  void _receive(List? items) {
    final list = [
      for (final m in items ?? const [])
        SharedPhoto((m as Map)['uri'] as String, m['name'] as String?),
    ];
    if (list.isNotEmpty) _incoming.add(list);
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

  /// Keeps a copy of a profile in the app.
  Future<void> _storeInLibrary(ColorProfile p) async {
    try {
      final dir = await _libraryDir();
      // One profile per photo: measuring the same photo again replaces it.
      // A profile the user named stays.
      for (final old in library.where(
        (sp) =>
            p.sourceName != null &&
            sp.profile.name == null &&
            sp.profile.sourceName == p.sourceName,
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
      // The 30 latest are kept, and every named one.
      final unnamed = library.where((sp) => sp.profile.name == null);
      for (final old in unnamed.skip(30).toList()) {
        try {
          await File(old.path).delete();
          library.remove(old);
        } catch (_) {}
      }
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

  /// Gives a kept profile a name; an empty one brings back the date.
  Future<void> renameStoredProfile(StoredProfile sp, String name) async {
    final clean = name.trim();
    final p = sp.profile.named(clean.isEmpty ? null : clean);
    try {
      await File(sp.path).writeAsString(jsonEncode(p.toJson()));
    } catch (e) {
      _say('Nom non enregistré : $e');
      return;
    }
    await _loadLibrary();
    if (activeProfile?.created == p.created) {
      activeProfile = activeProfile!.named(p.name);
      await _rememberProfile(activeProfile);
    }
    if (chartProfile?.created == p.created) {
      chartProfile = chartProfile!.named(p.name);
    }
    notifyListeners();
  }

  /// The kept copy of a profile, if it is still there.
  StoredProfile? storedOf(ColorProfile? p) => p == null
      ? null
      : library.where((sp) => sp.profile.created == p.created).firstOrNull;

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
    detail = null;
    final corrected = await displayJob(src, ph.space, p, _wide(ph));
    final shown = await _toUiImage(corrected);
    if (identical(ph, photo) && identical(p, usedProfile)) {
      _set(() => shownCorrected = shown);
      _requestDetail();
    }
  }

  // ------------------------------------------------------------ zoom

  /// Told by the photo view: the part on screen and how many screen pixels
  /// one photo pixel takes.
  void setVisible(math.Rectangle<double> r, double screenScale) {
    if (_visible == r && _screenScale == screenScale) return;
    _visible = r;
    _screenScale = screenScale;
    _requestDetail();
  }

  double _screenScale = 0;

  /// Replaces the preview by the photo's own pixels where the user zoomed.
  void _requestDetail() {
    _detailTimer?.cancel();
    final ph = photo, src = _previewSrc, v = _visible;
    if (ph == null || src == null || v == null) return;
    // Preview pixels are enough at this zoom.
    if (_screenScale * ph.image.width < src.width * 1.15 ||
        src.width == ph.image.width && !ph.isRaw) {
      if (detail != null) {
        scheduleMicrotask(() => _set(() => detail = null));
      }
      return;
    }
    _detailTimer = Timer(const Duration(milliseconds: 220), () async {
      final run = ++_detailRun;
      final x = v.left.floor().clamp(0, ph.image.width - 1);
      final y = v.top.floor().clamp(0, ph.image.height - 1);
      final w = math.min(v.width.ceil() + 1, ph.image.width - x);
      final h = math.min(v.height.ceil() + 1, ph.image.height - y);
      if (w < 2 || h < 2 || w * h > 9000000) return;
      final p = usedProfile;
      final part = ph.region(x, y, w, h);
      final before = await displayJob(part, ph.space, null, _wide(ph));
      final after = p == null
          ? null
          : await displayJob(part, ph.space, p, _wide(ph));
      final a = await _toUiImage(before);
      final b = after == null ? null : await _toUiImage(after);
      if (run != _detailRun || !identical(ph, photo)) return;
      if (!identical(p, usedProfile)) return;
      _set(() => detail = PhotoDetail(math.Rectangle(x, y, w, h), a, b));
    });
  }

  static String baseName(String name) {
    final i = name.lastIndexOf('.');
    return i > 0 ? name.substring(0, i) : name;
  }

  // ------------------------------------------------------------ opening

  /// Lets the user pick a photo. Returns true once it is open.
  Future<bool> pickPhoto() async {
    // Android does not know every RAW MIME type: list all files there and
    // check the extension here.
    final files = await FilePicker.pickFiles(
      dialogTitle: 'Ouvrir une photo (JPEG, TIFF ou RAW)',
      initialDirectory: Platform.isAndroid ? null : lastFolder,
      type: Platform.isAndroid ? FileType.any : FileType.custom,
      allowedExtensions: Platform.isAndroid ? null : photoTypes,
    );
    if (files.isEmpty) return false;
    final file = files.first;
    final ext = file.name.toLowerCase().split('.').last;
    if (!photoTypes.contains(ext)) {
      _say('Formats acceptés : JPEG, TIFF et RAW (DNG, CR2).');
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
    final given = path.startsWith('content://')
        ? 'photo'
        : path.split(RegExp(r'[\\/]')).last;
    return _open(name ?? given, () => _read(path), path: path);
  }

  /// Photos of the phone (JPEG, TIFF and RAW), newest first. Null when the user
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

  LiveCheck? _lastCheck;

  /// The camera screen asks about the chart in its viewfinder.
  Future<Map<String, Object>?> _viewfinder(MethodCall call) async {
    if (call.method != 'check') throw MissingPluginException();
    final a = call.arguments as Map;
    final r = await viewfinderJob(
      a['rgb'] as Uint8List,
      a['width'] as int,
      a['height'] as int,
      _lastCheck,
    );
    _lastCheck = r;
    if (r == null) return null;
    return {
      'corners': [
        for (final c in r.corners) ...[c.x, c.y],
      ],
      'exposure': r.exposure,
      'warnings': r.warnings,
    };
  }

  /// Averages a burst into its first picture, then puts it in the gallery.
  /// The first picture alone is kept if that fails.
  Future<void> _finishBurst(String path, List<String> frames) async {
    await _run('Fusion des ${frames.length + 1} photos…', () async {
      try {
        await mergeBurstJob(path, frames);
      } catch (e) {
        _say('Rafale non fusionnée : la première photo est gardée.');
      }
      for (final f in frames) {
        await File(f).delete().catchError((_) => File(f));
      }
      try {
        await _media.invokeMethod('save', {
          'path': path,
          'name': path.split('/').last,
          'mime': 'image/x-adobe-dng',
          'original': true,
        });
      } on PlatformException catch (e) {
        _say('Original non copié dans la galerie : ${e.message}');
      }
    });
  }

  /// Opens the phone's camera. Returns true once the new photo is open.
  Future<bool> capture() async {
    _lastCheck = null;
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
      final path = r['path'] as String;
      final frames = (r['burst'] as List?)?.cast<String>() ?? const [];
      if (frames.isNotEmpty) await _finishBurst(path, frames);
      return await openPath(path);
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
      final display = _wide(ph)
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
        corners = null;
        detail = null;
        _visible = null;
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

  /// Shows the four handles, from the position found or, without one, in
  /// the middle of the view.
  void startCorners() {
    final ph = photo;
    if (ph == null) return;
    var c = chart?.cornerCenters;
    if (c == null) {
      final v =
          zone ??
          _visible ??
          math.Rectangle(
            0.0,
            0.0,
            ph.image.width.toDouble(),
            ph.image.height.toDouble(),
          );
      // The chart is twice as long as it is wide, between corner patches.
      final cx = v.left + v.width / 2, cy = v.top + v.height / 2;
      final hw = math.min(v.width * 0.33, v.height * 0.66), hh = hw / 2;
      c = [
        math.Point(cx - hw, cy - hh),
        math.Point(cx + hw, cy - hh),
        math.Point(cx - hw, cy + hh),
        math.Point(cx + hw, cy + hh),
      ];
    }
    _set(() {
      designating = false;
      zone = null;
      corners = c;
    });
  }

  void cancelCorners() => _set(() => corners = null);

  void moveCorner(int i, math.Point<double> p) {
    final c = corners, ph = photo;
    if (c == null || ph == null) return;
    final inside = math.Point(
      p.x.clamp(0.0, ph.image.width - 1.0),
      p.y.clamp(0.0, ph.image.height - 1.0),
    );
    _set(() => corners = [...c]..[i] = inside);
  }

  /// The handle let go settles on the centre of its patch.
  void releaseCorner(int i) {
    final c = corners, ph = photo;
    if (c == null || ph == null) return;
    // Pitch near this corner, from its two sides.
    final (across, down) = (i ^ 1, i ^ 2);
    final pitch = math.min(
      c[i].distanceTo(c[across]) / 6,
      c[i].distanceTo(c[down]) / 3,
    );
    moveCorner(i, snapToPatch(ph.pixels, c[i], pitch));
  }

  /// Turns the numbering by a quarter: the same four points, but patch 1 on
  /// the next one.
  void rotateCorners() {
    final c = corners;
    if (c == null) return;
    _set(() => corners = [c[2], c[0], c[3], c[1]]);
  }

  Future<void> validateCorners() async {
    final c = corners, ph = photo;
    if (c == null || ph == null || !idle) return;
    final m = await _run('Mesure de la mire…', () => measureManualJob(ph, c));
    if (m == null || !identical(ph, photo)) return;
    if ((m.profile.meanDeLeaveOneOut ?? 0) > 15) {
      _say(
        'Les couleurs ne correspondent pas à la mire : vérifie que la '
        'poignée 1 est sur le bleu, ou touche « Pivoter ».',
      );
      return;
    }
    viewer.value = Matrix4.identity();
    _set(() => corners = null);
    await _useMeasurement(m);
  }

  void startDesignate() => _set(() {
    corners = null;
    zone = null;
    designating = true;
  });
  void cancelDesignate() => _set(() {
    designating = false;
    zone = null;
  });
  void setZone(math.Rectangle<double> r) => _set(() => zone = r);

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

  // ------------------------------------------------------------ noise

  /// Develops the open RAW photo again with another noise reduction. The
  /// chart and the profile do not change.
  Future<void> setNoise(NoiseSettings n) async {
    noise = n;
    unawaited(_saveSettings());
    final ph = photo;
    if (ph == null || !ph.isRaw || ph.raw!.noise == n) {
      notifyListeners();
      return;
    }
    await _run('Réduction du bruit…', () async {
      final next = await decodePhotoJob(ph.bytes, ph.name ?? 'photo', n);
      final preview = await previewJob(next);
      final shown = await _toUiImage(
        await displayJob(preview, next.space, null, true),
      );
      if (!identical(ph, photo)) return;
      _set(() {
        photo = next;
        _previewSrc = preview;
        shownOriginal = shown;
      });
      await _refreshCorrected();
    });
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

  /// The correction as a .cube table for photo and video editors.
  Future<void> exportCube() async {
    final p = usedProfile;
    if (p == null) return;
    if (p.sourceKind == 'raw') {
      _say(
        'Un profil RAW part des données du capteur, qu\'un autre logiciel '
        'n\'affiche pas ainsi. Mesure la mire sur un JPEG pour un .cube.',
      );
      return;
    }
    final name = p.name ?? baseName(p.sourceName ?? 'profil');
    final uri = await FilePicker.saveFile(
      dialogTitle: 'Enregistrer la table .cube',
      fileName: '${name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}.cube',
      bytes: Uint8List.fromList(utf8.encode(profileToCube(p, name))),
      mimeType: 'application/octet-stream',
    );
    if (uri != null) _say('Table .cube enregistrée (sRGB, 33 points).');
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
    final tiff = _isTiffOut(format, photo?.fromTiff ?? false);
    return '${baseName(photo?.name ?? 'photo')}_calibree.${tiff ? 'tif' : 'jpg'}';
  }

  Future<Uint8List?> _corrected(RawOutput? fmt) {
    final ph = photo!, p = usedProfile!, q = quality;
    final raw = ph.raw;
    return _run('Correction en pleine définition…', () async {
      if (raw != null) return correctRawJob(raw, p, fmt!, q);
      return correctInPlaceJob(ph.bytes, p, q);
    });
  }

  /// JPEG and TIFF photos keep their format (no [format] for them).
  static bool _isTiffOut(RawOutput? format, bool tiffPhoto) =>
      format == RawOutput.tiff16AdobeRgb || format == null && tiffPhoto;

  static String _mimeOf(bool tiff) => tiff ? 'image/tiff' : 'image/jpeg';

  /// Android: writes bytes to Images / Calibration couleur, and opens the
  /// share sheet on them if asked.
  Future<void> _toGallery(
    Uint8List bytes,
    String name,
    String mime, {
    bool share = false,
  }) async {
    final dir = await getTemporaryDirectory();
    final f = File(
      '${dir.path}/export_${DateTime.now().microsecondsSinceEpoch}',
    );
    await f.writeAsBytes(bytes);
    try {
      await _media.invokeMethod('save', {
        'path': f.path,
        'name': name,
        'mime': mime,
        'share': share,
      });
    } finally {
      await f.delete();
    }
  }

  /// Android: sends the corrected photo, as a JPEG, to another app.
  Future<void> sharePhoto() async {
    final ph = photo;
    if (ph == null || usedProfile == null || !idle) return;
    final fmt = ph.isRaw ? RawOutput.jpegSrgb : null;
    final out = await _corrected(fmt);
    if (out == null) return;
    try {
      await _toGallery(
        out,
        suggestedName(fmt),
        _mimeOf(_isTiffOut(fmt, ph.fromTiff)),
        share: true,
      );
      _keepChartProfile();
    } on PlatformException catch (e) {
      _say('Partage impossible : ${e.message}');
    }
  }

  /// The chart of this photo becomes the profile for the next ones.
  void _keepChartProfile() {
    final p = usedProfile;
    if (source != CorrectionSource.chart || p == null) return;
    _set(() => activeProfile = p);
    unawaited(_rememberProfile(p));
  }

  // ------------------------------------------------------------ batch

  static const photoTypes = ['jpg', 'jpeg', 'dng', 'cr2', 'tif', 'tiff'];
  static bool isPhotoName(String name) =>
      photoTypes.contains(name.toLowerCase().split('.').last);
  static bool _isRawName(String name) =>
      RegExp(r'\.(dng|cr2)$', caseSensitive: false).hasMatch(name);

  /// Adds photos to the batch, once each. Returns how many were added.
  int addToBatch(Iterable<(String path, String name)> photos) {
    var added = 0, refused = 0;
    final list = [...batch];
    for (final (path, name) in photos) {
      if (!isPhotoName(name)) {
        refused++;
        continue;
      }
      if (list.any((b) => b.path == path)) continue;
      list.add(BatchItem(path, name, _isRawName(name)));
      added++;
    }
    if (refused > 0) {
      _say(
        refused == 1
            ? 'Un fichier ignoré : ce n\'est pas une photo prise en charge.'
            : '$refused fichiers ignorés : ce ne sont pas des photos prises '
                  'en charge.',
      );
    }
    _set(() => batch = list);
    return added;
  }

  void removeFromBatch(BatchItem b) {
    if (!batchRunning) _set(() => batch = [...batch]..remove(b));
  }

  void clearBatch() {
    if (!batchRunning) _set(() => batch = []);
  }

  Future<void> pickBatch() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: 'Ajouter des photos',
      initialDirectory: Platform.isAndroid ? null : lastFolder,
      type: Platform.isAndroid ? FileType.any : FileType.custom,
      allowedExtensions: Platform.isAndroid ? null : photoTypes,
    );
    addToBatch([
      for (final f in files)
        if (f.path != null) (f.path!, f.name),
    ]);
  }

  Future<Uint8List> _read(String path) async {
    if (!path.startsWith('content://')) return File(path).readAsBytes();
    final b = await _media.invokeMethod<Uint8List>('read', {'uri': path});
    if (b == null) throw 'fichier illisible';
    return b;
  }

  final _batchThumbs = <String, Future<Uint8List?>>{};
  Future<void> _thumbQueue = Future.value();

  Future<Uint8List?> batchThumbnail(BatchItem b) {
    if (b.path.startsWith('content://')) return thumbnail(b.path);
    return _batchThumbs.putIfAbsent(b.path, () {
      // One at a time, to leave the processor to the work in progress.
      final next = _thumbQueue
          .then<Uint8List?>((_) => thumbnailJob(b.path))
          .catchError((_) => null);
      _thumbQueue = next.then((_) {});
      return next;
    });
  }

  void stopBatch() => _batchStop = true;

  /// Corrects every waiting photo of the batch with [p], one after the
  /// other. The originals are not touched.
  Future<void> runBatch(ColorProfile p, RawOutput format) async {
    if (batchRunning || batch.isEmpty) return;
    _batchStop = false;
    _set(() {
      batchRunning = true;
      for (final b in batch) {
        if (b.state != BatchState.done) b.reset();
      }
    });
    var done = 0, failed = 0;
    for (final b in [...batch]) {
      if (_batchStop) break;
      if (b.state == BatchState.done) continue;
      if (p.sourceKind != (b.raw ? 'raw' : 'jpeg')) {
        _set(
          () => b.fail(
            b.raw
                ? 'RAW : le profil vient d\'un JPEG'
                : '${b.kind} : le profil vient d\'un RAW',
          ),
        );
        failed++;
        continue;
      }
      _set(() => b.state = BatchState.running);
      try {
        final out = await correctFileJob(
          await _read(b.path),
          p,
          format,
          noise,
          quality,
        );
        final fmt = b.raw ? format : null;
        final tiff = _isTiffOut(fmt, b.kind == 'TIFF');
        final ext = tiff ? 'tif' : 'jpg';
        final name = '${baseName(b.name)}_calibree.$ext';
        if (Platform.isAndroid) {
          await _toGallery(out, name, _mimeOf(tiff));
        } else {
          await _writeBeside(b.path, name, out);
        }
        _set(() => b.state = BatchState.done);
        done++;
      } on PlatformException catch (e) {
        _set(() => b.fail(e.message ?? 'échec'));
        failed++;
      } catch (e) {
        _set(() => b.fail(e is FormatException ? e.message : '$e'));
        failed++;
      }
    }
    _set(() => batchRunning = false);
    _say(
      [
        '$done ${done > 1 ? 'photos corrigées' : 'photo corrigée'}',
        if (failed > 0) '$failed non traitée${failed > 1 ? 's' : ''}',
        if (_batchStop) 'arrêté',
      ].join(' · '),
    );
  }

  /// Windows: in a "Calibrées" folder next to the original. An existing
  /// file is never replaced.
  static Future<void> _writeBeside(
    String original,
    String name,
    Uint8List bytes,
  ) async {
    final sep = Platform.pathSeparator;
    final dir = Directory('${File(original).parent.path}${sep}Calibrées');
    await dir.create();
    final dot = name.lastIndexOf('.');
    var f = File('${dir.path}$sep$name');
    for (var i = 2; await f.exists(); i++) {
      f = File(
        '${dir.path}$sep${name.substring(0, dot)} ($i)${name.substring(dot)}',
      );
    }
    await f.writeAsBytes(bytes);
  }

  /// Corrects the photo at full definition and asks where to save it.
  Future<bool> savePhoto(RawOutput? format) async {
    final ph = photo, p = usedProfile;
    if (ph == null || p == null) return false;
    final fmt = ph.isRaw ? (format ?? RawOutput.tiff16AdobeRgb) : null;
    final out = await _corrected(fmt);
    if (out == null) return false;
    final uri = await FilePicker.saveFile(
      dialogTitle: 'Enregistrer la photo corrigée',
      fileName: suggestedName(fmt),
      bytes: out,
      mimeType: _mimeOf(_isTiffOut(fmt, ph.fromTiff)),
    );
    if (uri == null) return false;
    _keepChartProfile();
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

/// Pixels of the photo at full definition, over the preview.
class PhotoDetail {
  final math.Rectangle<int> area; // photo pixels
  final ui.Image before;
  final ui.Image? after;
  PhotoDetail(this.area, this.before, this.after);
}

/// A photo sent by another app.
class SharedPhoto {
  final String uri;
  final String? name;
  SharedPhoto(this.uri, this.name);
}

enum BatchState { waiting, running, done, failed }

/// One photo of a batch.
class BatchItem {
  final String path, name;
  final bool raw;
  String get kind => raw
      ? 'RAW'
      : RegExp(r'\.tiff?$', caseSensitive: false).hasMatch(name)
      ? 'TIFF'
      : 'JPEG';
  BatchState state = BatchState.waiting;
  String? error;
  BatchItem(this.path, this.name, this.raw);

  void reset() {
    state = BatchState.waiting;
    error = null;
  }

  void fail(String why) {
    state = BatchState.failed;
    error = why;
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
      RegExp('dng|cr2').hasMatch(m['mime'] as String? ?? '') ||
          RegExp(r'\.(dng|cr2)$', caseSensitive: false).hasMatch(name),
      DateTime.fromMillisecondsSinceEpoch(taken > 0 ? taken : modified * 1000),
    );
  }
}
