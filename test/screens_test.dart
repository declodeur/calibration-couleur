import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:calibration_couleur/core/engine.dart';
import 'package:calibration_couleur/ui/app_state.dart';
import 'package:calibration_couleur/ui/batch_screen.dart';
import 'package:calibration_couleur/ui/desktop_screen.dart';
import 'package:calibration_couleur/ui/noise_screen.dart';
import 'package:calibration_couleur/ui/parts.dart';
import 'package:calibration_couleur/ui/phone_screens.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// Opens the screens on a real photo and checks that nothing overflows.
/// SCREENS_OUT=folder also writes pictures of them; SCREENS_PHOTO=file uses
/// that photo instead of a drawn chart.
void main() {
  final out = Platform.environment['SCREENS_OUT'];
  final photo = Platform.environment['SCREENS_PHOTO'];
  late Directory dir;
  final key = GlobalKey();

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('ecrans');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => dir.path,
        );
    // The test font is much wider than the real one.
    final fonts =
        '${File(Platform.resolvedExecutable).parent.parent.parent.parent.path}'
        '/artifacts/material_fonts';
    for (final (family, files) in [
      ('Roboto', ['Roboto-Regular', 'Roboto-Medium', 'Roboto-Bold']),
      ('MaterialIcons', ['MaterialIcons-Regular']),
    ]) {
      final l = FontLoader(family);
      for (final f in files) {
        final file = [
          File('$fonts/$f.ttf'),
          File('$fonts/$f.otf'),
        ].firstWhere((x) => x.existsSync());
        l.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
      }
      await l.load();
    }
  });

  tearDownAll(() => dir.delete(recursive: true));

  String chartPhoto() {
    if (photo != null) return photo;
    final im = img.Image(width: 1200, height: 900)
      ..clear(img.ColorRgb8(150, 130, 105));
    img.fillRect(
      im,
      x1: 240,
      y1: 190,
      x2: 960,
      y2: 610,
      color: img.ColorRgb8(238, 236, 232),
    );
    for (final p in ChartSpec.patches) {
      img.fillRect(
        im,
        x1: 256 + p.col * 100,
        y1: 206 + p.row * 100,
        x2: 256 + p.col * 100 + 87,
        y2: 206 + p.row * 100 + 87,
        color: img.ColorRgb8(p.rgb98[0], p.rgb98[1], p.rgb98[2]),
      );
    }
    return (File(
      '${dir.path}/mire.jpg',
    )..writeAsBytesSync(img.encodeJpg(im))).path;
  }

  Future<void> shoot(WidgetTester t, String name) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(t.takeException(), isNull, reason: name);
    if (out == null) return;
    final box =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await t.runAsync(() async {
      final im = await box.toImage(pixelRatio: 1.5);
      final data = await im.toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  Widget app(AppState s, Widget home) => RepaintBoundary(
    key: key,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        fontFamily: 'Roboto',
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF3B6EA8),
          brightness: Brightness.dark,
        ),
      ),
      builder: (_, child) => MessageListener(state: s, child: child!),
      home: home,
    ),
  );

  Future<void> until(WidgetTester t, bool Function() ok) async {
    for (var i = 0; i < 300 && !ok(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(ok(), isTrue);
  }

  Future<AppState> opened(WidgetTester t) async {
    final s = AppState();
    final path = chartPhoto();
    await t.runAsync(() => s.openPath(path));
    await until(
      t,
      () =>
          s.chartState != ChartState.searching &&
          s.shownCorrected != null &&
          s.library.isNotEmpty,
    );
    return s;
  }

  testWidgets('téléphone', (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final s = await opened(t);
    await t.pumpWidget(app(s, HomeScreen(state: s)));
    await shoot(t, 'accueil');
    await t.pumpWidget(app(s, PhotoScreen(state: s)));
    await shoot(t, 'photo');
    expect(find.textContaining('Fiabilité'), findsOneWidget);
    for (final tool in ['Couleur', 'Lumière', 'Mire']) {
      await t.tap(find.text(tool));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await shoot(t, 'outil_$tool');
      await t.tapAt(const Offset(195, 90));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
    }

    // A handle dragged a little off its patch comes back on it.
    s.startCorners();
    await t.pump();
    await t.pump();
    final before = s.corners![0];
    s.moveCorner(0, math.Point(before.x + 12, before.y - 9));
    s.releaseCorner(0);
    expect(s.corners![0].distanceTo(before), lessThan(6));
    final box = t.getRect(find.byType(InteractiveViewer));
    final fit = math.min(
      box.width / s.photo!.image.width,
      box.height / s.photo!.image.height,
    );
    final k = fit * s.viewer.value.getMaxScaleOnAxis();
    final at =
        box.topLeft +
        MatrixUtils.transformPoint(
          s.viewer.value,
          box.size.center(Offset.zero) +
              Offset(
                (before.x - s.photo!.image.width / 2) * fit,
                (before.y - s.photo!.image.height / 2) * fit,
              ),
        );
    final g = await t.startGesture(at);
    await t.pump();
    await g.moveBy(const Offset(-40, 30));
    await t.pump();
    expect(s.corners![0].x, lessThan(before.x - 20 / k));
    await shoot(t, 'coins');
    await g.up();
    s.moveCorner(0, before);
    await t.pump();
    s.rotateCorners();
    expect(s.corners![1], before);
    s.cancelCorners();
    s.startDesignate();
    await shoot(t, 'zone');
    s.cancelDesignate();

    s.addToBatch([
      (s.photoPath!, 'IMG_1.jpg'),
      ('/tmp/absente.dng', 'IMG_2.dng'),
    ]);
    await t.pumpWidget(app(s, BatchScreen(state: s)));
    await until(t, () => true);
    await shoot(t, 'lot');
    if (s.photo!.isRaw) {
      await t.pumpWidget(app(s, NoiseScreen(state: s)));
      await until(
        t,
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      await t.tap(find.text('Manuel'));
      await shoot(t, 'bruit');
    }
  });

  testWidgets('petit téléphone, gros caractères', (t) async {
    t.view.physicalSize = const Size(340, 680);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final s = await opened(t);
    await t.pumpWidget(app(s, HomeScreen(state: s)));
    await shoot(t, 'petit_accueil');
    await t.pumpWidget(app(s, PhotoScreen(state: s)));
    await shoot(t, 'petit_photo');
    s.startCorners();
    await t.pump();
    await shoot(t, 'petit_coins');
  });

  testWidgets('ordinateur', (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final s = await opened(t);
    s.addToBatch([(s.photoPath!, 'mire.jpg'), ('/tmp/b.dng', 'b.dng')]);
    await t.pumpWidget(app(s, DesktopScreen(state: s)));
    await until(t, () => true);
    await shoot(t, 'windows');
    if (s.photo!.image.width > 2048) {
      await t.tap(find.widgetWithText(OutlinedButton, '100 %'));
      await until(t, () => s.detail != null);
      await shoot(t, 'windows_100');
    }
  });
}
