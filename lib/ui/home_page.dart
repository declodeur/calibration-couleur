import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../core/engine.dart';
import 'jobs.dart';
import 'mix_sheet.dart';
import 'photo_view.dart';
import 'report_sheet.dart';

/// Where the current profile comes from.
enum ProfileOrigin { measured, loaded, remembered }

class HomePage extends StatefulWidget {
  final String? initialPath;
  const HomePage({super.key, this.initialPath});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Photo? _photo;
  img.Image? _previewSrc; // downscaled upright pixels
  ui.Image? _shownOriginal;
  ui.Image? _shownCorrected;
  bool _showCorrected = true;

  ColorProfile? _profile;
  ProfileOrigin? _origin;
  String? _profileLabel;
  ChartLocation? _chart;

  /// Corner centres placed by hand so far (image pixels), in the order
  /// patch 1, 7, 22, 28. Null when not placing corners.
  List<math.Point<double>>? _manual;

  String? _busy;
  int _quality = 95;

  static const _cornerHelp = [
    'Touche le centre du patch 1 (bleu, coin haut gauche de la mire)',
    'Touche le centre du patch 7 (jaune, coin haut droit)',
    'Touche le centre du patch 22 (blanc, coin bas gauche)',
    'Touche le centre du patch 28 (noir, coin bas droit)',
  ];

  @override
  void initState() {
    super.initState();
    _loadRememberedProfile();
    final path = widget.initialPath;
    if (path != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openPath(path));
    }
  }

  // ---------------------------------------------------------------- helpers

  Future<T?> _run<T>(String message, Future<T> Function() job) async {
    setState(() => _busy = message);
    try {
      return await job();
    } catch (e) {
      _toast('Erreur : $e');
      return null;
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<ui.Image> _toUiImage(img.Image im) {
    final rgba = im.convert(numChannels: 4, alpha: 255);
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(rgba.toUint8List(), im.width, im.height,
        ui.PixelFormat.rgba8888, c.complete);
    return c.future;
  }

  Future<File> _rememberedFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}dernier_profil.json');
  }

  Future<void> _loadRememberedProfile() async {
    try {
      final f = await _rememberedFile();
      if (!await f.exists()) return;
      final p = ColorProfile.fromJson(
          jsonDecode(await f.readAsString()) as Map<String, dynamic>);
      if (!mounted) return;
      setState(() {
        _profile = p;
        _origin = ProfileOrigin.remembered;
        _profileLabel = p.sourceName;
      });
    } catch (_) {
      // A broken remembered profile is simply ignored.
    }
  }

  Future<void> _rememberProfile(ColorProfile p) async {
    try {
      final f = await _rememberedFile();
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode(p.toJson()));
    } catch (_) {}
  }

  Future<void> _refreshCorrected() async {
    final src = _previewSrc, photo = _photo, profile = _profile;
    if (src == null || photo == null || profile == null) {
      setState(() => _shownCorrected = null);
      return;
    }
    final corrected =
        await displayJob(src, photo.space, profile, photo.isRaw);
    final shown = await _toUiImage(corrected);
    if (mounted) setState(() => _shownCorrected = shown);
  }

  // ---------------------------------------------------------------- actions

  Future<void> _openPhoto() async {
    // Android does not know every RAW MIME type: list all files there and
    // check the extension here.
    final files = await FilePicker.pickFiles(
      dialogTitle: 'Ouvrir une photo JPEG ou RAW (DNG)',
      type: Platform.isAndroid ? FileType.any : FileType.custom,
      allowedExtensions:
          Platform.isAndroid ? null : const ['jpg', 'jpeg', 'dng'],
    );
    if (files.isEmpty) return;
    final file = files.first;
    final ext = file.name.toLowerCase().split('.').last;
    if (!const ['jpg', 'jpeg', 'dng'].contains(ext)) {
      _toast('Formats acceptés : JPEG et DNG.');
      return;
    }
    await _openBytes(file.name, file.readAsBytes);
  }

  Future<void> _openPath(String path) => _openBytes(
      path.split(RegExp(r'[\\/]')).last, () => File(path).readAsBytes());

  Future<void> _openBytes(
      String name, Future<Uint8List> Function() read) async {
    await _run('Ouverture de $name…', () async {
      final bytes = await read();
      final photo = await decodePhotoJob(bytes, name);
      final image = photo.image;
      final preview = await previewJob(image);
      final shown = await _toUiImage(photo.isRaw
          ? await displayJob(preview, photo.space, null, true)
          : preview);
      setState(() {
        _photo = photo;
        _previewSrc = preview;
        _shownOriginal = shown;
        _shownCorrected = null;
        _chart = null;
        _manual = null;
        if (_origin == ProfileOrigin.measured) {
          // A chart measured on the previous photo stays usable as a
          // profile, it is just not "this photo's" chart any more.
          _origin = ProfileOrigin.remembered;
        }
      });
      if (!photo.spaceFromIcc) {
        _toast('Pas de profil ICC lisible dans la photo : sRGB supposé.');
      }
      _warnKindMismatch();
      final notes = photo.raw?.notes
          .where((n) => n.contains('non appliquée') || n.contains('ignoré'))
          .toList();
      if (notes != null && notes.isNotEmpty) _toast(notes.join(' · '));
      await _refreshCorrected();
    });
  }

  Future<void> _measureAuto() async {
    final photo = _photo;
    if (photo == null) return;
    final m = await _run('Recherche de la mire…',
        () => measureAutoJob(photo));
    if (!mounted) return;
    if (m == null) {
      _toast('Mire non trouvée automatiquement. Place les 4 coins à la main.');
      setState(() => _manual = []);
      return;
    }
    await _useMeasurement(m);
  }

  Future<void> _useMeasurement(ChartMeasurement m) async {
    final profile = m.profile;
    setState(() {
      _chart = m.location;
      _profile = profile;
      _origin = ProfileOrigin.measured;
      _profileLabel = _photo?.name;
      _showCorrected = true;
    });
    unawaited(_rememberProfile(profile));
    await _run('Correction de l\'aperçu…', _refreshCorrected);
    if (mounted) _showReport();
  }

  Future<void> _onManualTap(math.Point<double> p) async {
    final pts = _manual;
    final photo = _photo;
    if (pts == null || photo == null) return;
    setState(() => pts.add(p));
    if (pts.length < 4) return;
    final corners = List<math.Point<double>>.from(pts);
    setState(() => _manual = null);
    final m = await _run('Mesure de la mire…',
        () => measureManualJob(photo, corners));
    if (m != null) await _useMeasurement(m);
  }

  Future<void> _loadProfile() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: 'Charger un profil',
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    if (files.isEmpty) return;
    await _run('Chargement du profil…', () async {
      final text = utf8.decode(await files.first.readAsBytes());
      final p = ColorProfile.fromJson(jsonDecode(text) as Map<String, dynamic>);
      setState(() {
        _profile = p;
        _origin = ProfileOrigin.loaded;
        _profileLabel = files.first.name;
        _chart = null;
        _showCorrected = true;
      });
      unawaited(_rememberProfile(p));
      _warnKindMismatch();
      await _refreshCorrected();
    });
  }

  Future<void> _saveProfile() async {
    final p = _profile;
    if (p == null) return;
    final base = _baseName(p.sourceName ?? 'profil');
    final bytes = Uint8List.fromList(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(p.toJson())));
    final uri = await FilePicker.saveFile(
      dialogTitle: 'Enregistrer le profil',
      fileName: '${base}_profil.json',
      bytes: bytes,
      mimeType: 'application/json',
    );
    if (uri != null) _toast('Profil enregistré.');
  }

  Future<void> _savePhoto() async {
    final photo = _photo, profile = _profile;
    if (photo == null || profile == null) return;
    final quality = _quality;
    final raw = photo.raw;
    RawOutput? format;
    if (raw != null) {
      format = await _askRawFormat();
      if (format == null) return;
    }
    final out = await _run('Correction de la photo en pleine définition…',
        () async {
      if (raw != null) return correctRawJob(raw, profile, format!, quality);
      return correctJpegJob(photo.bytes, profile, quality);
    });
    if (out == null) return;
    final tiff = format == RawOutput.tiff16AdobeRgb;
    final uri = await FilePicker.saveFile(
      dialogTitle: 'Enregistrer la photo corrigée',
      fileName:
          '${_baseName(photo.name ?? 'photo')}_calibree.${tiff ? 'tif' : 'jpg'}',
      bytes: out,
      mimeType: tiff ? 'image/tiff' : 'image/jpeg',
    );
    if (uri != null) _toast('Photo enregistrée.');
  }


  /// A profile measured on a JPEG does not suit a RAW file, and the reverse.
  void _warnKindMismatch() {
    final photo = _photo, p = _profile;
    if (photo == null || p == null) return;
    final kind = photo.isRaw ? 'raw' : 'jpeg';
    if (p.sourceKind != kind) {
      _toast(p.sourceKind == 'raw'
          ? 'Attention : ce profil a été mesuré sur un RAW, cette photo est un JPEG.'
          : 'Attention : ce profil a été mesuré sur un JPEG, cette photo est un RAW.');
    }
  }

  Future<RawOutput?> _askRawFormat() => showDialog<RawOutput>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Format d\'enregistrement'),
          children: [
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.pop(context, RawOutput.tiff16AdobeRgb),
              child: const ListTile(
                title: Text('TIFF 16 bits, Adobe RGB'),
                subtitle: Text('Toute la précision du RAW, pour la retouche'),
              ),
            ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, RawOutput.jpegSrgb),
              child: const ListTile(
                title: Text('JPEG, sRGB'),
                subtitle: Text('Léger, s\'affiche correctement partout'),
              ),
            ),
          ],
        ),
      );

  String _baseName(String name) {
    final i = name.lastIndexOf('.');
    return i > 0 ? name.substring(0, i) : name;
  }

  void _showReport() {
    final p = _profile;
    if (p == null) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ReportSheet(profile: p),
    );
  }

  void _showMix() {
    final p = _profile;
    if (p == null) return;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => MixSheet(
        initial: p.mix,
        onChanged: (m) {
          final current = _profile;
          if (current == null) return;
          final updated = current.withMix(m);
          setState(() {
            _profile = updated;
            _showCorrected = true;
          });
          unawaited(_rememberProfile(updated));
          unawaited(_refreshCorrected());
        },
      ),
    );
  }

  void _clearProfile() {
    setState(() {
      _profile = null;
      _origin = null;
      _profileLabel = null;
      _chart = null;
      _shownCorrected = null;
    });
    _rememberedFile().then((f) => f.exists().then((e) {
          if (e) f.delete();
        }));
  }

  // --------------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final hasPhoto = _photo != null;
    final hasProfile = _profile != null;
    final wide = MediaQuery.sizeOf(context).width > 800;
    final idle = _busy == null;

    final actions = <Widget>[
      _ActionButton(Icons.photo_library_outlined, 'Ouvrir une photo',
          idle ? _openPhoto : null),
      _ActionButton(Icons.auto_fix_high_outlined, 'Mesurer la mire',
          idle && hasPhoto ? _measureAuto : null),
      _ActionButton(Icons.ads_click, 'Placer les coins',
          idle && hasPhoto ? () => setState(() => _manual = []) : null),
      _ActionButton(Icons.tune, 'Doser la correction',
          idle && hasProfile ? _showMix : null),
      _ActionButton(Icons.file_open_outlined, 'Charger un profil',
          idle ? _loadProfile : null),
      _ActionButton(Icons.save_alt, 'Enregistrer le profil',
          idle && hasProfile ? _saveProfile : null),
      _ActionButton(Icons.save, 'Enregistrer la photo',
          idle && hasPhoto && hasProfile ? _savePhoto : null,
          filled: true),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Calibration couleur'),
        actions: [
          if (hasProfile)
            IconButton(
              tooltip: 'Rapport de mesure',
              icon: const Icon(Icons.analytics_outlined),
              onPressed: _showReport,
            ),
          PopupMenuButton<String>(
            tooltip: 'Options',
            onSelected: (v) {
              if (v == 'clear') _clearProfile();
              if (v.startsWith('q')) {
                setState(() => _quality = int.parse(v.substring(1)));
              }
            },
            itemBuilder: (_) => [
              for (final q in const [90, 95, 98, 100])
                CheckedPopupMenuItem(
                    value: 'q$q',
                    checked: _quality == q,
                    child: Text('Qualité JPEG $q')),
              const PopupMenuDivider(),
              PopupMenuItem(
                  value: 'clear',
                  enabled: hasProfile,
                  child: const Text('Oublier le profil')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          _statusBar(context),
          Expanded(
            child: wide
                ? Row(children: [
                    SizedBox(
                      width: 240,
                      child: ListView(
                          padding: const EdgeInsets.all(12),
                          children: [
                            for (final a in actions)
                              Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: a)
                          ]),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: _viewer()),
                  ])
                : _viewer(),
          ),
          if (!wide)
            SafeArea(
              top: false,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.all(8),
                child: Row(children: [
                  for (final a in actions)
                    Padding(padding: const EdgeInsets.only(right: 8), child: a)
                ]),
              ),
            ),
        ],
      ),
    );
  }

  Widget _statusBar(BuildContext context) {
    final theme = Theme.of(context);
    final p = _profile;
    final String profileText;
    if (p == null) {
      profileText = 'Aucun profil : mesure la mire ou charge un profil.';
    } else {
      final from = switch (_origin) {
        ProfileOrigin.measured => 'mesuré sur cette photo',
        ProfileOrigin.loaded => 'chargé depuis ${_profileLabel ?? 'un fichier'}',
        _ => 'précédent${_profileLabel != null ? ' (${_profileLabel!})' : ''}',
      };
      final de = p.report.isNotEmpty
          ? ' · ΔE moyen ${p.meanDeBefore.toStringAsFixed(1)} → ${p.meanDeAfter.toStringAsFixed(2)}'
          : '';
      final mix = p.mix.isFull
          ? ''
          : ' · dosage L ${(p.mix.lightness * 100).round()} %, '
              'T ${(p.mix.hue * 100).round()} %, S ${(p.mix.saturation * 100).round()} %';
      profileText = 'Profil $from$de$mix';
    }
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                _busy ??
                    (_manual != null
                        ? _cornerHelp[_manual!.length]
                        : profileText),
                style: theme.textTheme.bodyMedium,
              ),
            ),
            if (_busy != null)
              const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2)),
            if (_manual != null && _busy == null)
              TextButton(
                  onPressed: () => setState(() => _manual = null),
                  child: const Text('Annuler')),
            if (_shownCorrected != null && _manual == null && _busy == null)
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Avant')),
                  ButtonSegment(value: true, label: Text('Après')),
                ],
                selected: {_showCorrected},
                showSelectedIcon: false,
                onSelectionChanged: (s) =>
                    setState(() => _showCorrected = s.first),
              ),
          ],
        ),
      ),
    );
  }

  Widget _viewer() {
    final photo = _photo;
    if (photo == null || _shownOriginal == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            '1. Ouvre une photo JPEG.\n'
            '2. Mesure la mire qu\'elle contient, ou applique le profil '
            'd\'une photo précédente.\n'
            '3. Enregistre la photo corrigée : même définition, mêmes '
            'métadonnées.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final shown = (_showCorrected && _shownCorrected != null && _manual == null)
        ? _shownCorrected!
        : _shownOriginal!;
    return PhotoView(
      image: shown,
      fullWidth: photo.image.width,
      fullHeight: photo.image.height,
      chart: _manual == null ? _chart : null,
      manualPoints: _manual,
      onTap: _manual != null && _busy == null ? _onManualTap : null,
    );
  }
}

class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool filled;
  const _ActionButton(this.icon, this.label, this.onPressed,
      {this.filled = false});

  @override
  Widget build(BuildContext context) {
    return filled
        ? FilledButton.icon(
            onPressed: onPressed, icon: Icon(icon), label: Text(label))
        : OutlinedButton.icon(
            onPressed: onPressed, icon: Icon(icon), label: Text(label));
  }
}
