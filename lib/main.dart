import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'ui/app_state.dart';
import 'ui/desktop_screen.dart';
import 'ui/parts.dart';
import 'ui/phone_screens.dart';

/// A photo path given on the command line (Windows "Ouvrir avec") is opened
/// at start-up.
void main(List<String> args) {
  final state = AppState();
  state.init().then((_) {
    if (args.isNotEmpty) state.openPath(args.first);
  });
  runApp(CalibrationApp(state: state));
}

class CalibrationApp extends StatelessWidget {
  final AppState state;
  const CalibrationApp({super.key, required this.state});

  /// CALIBRATION_LAYOUT=phone shows the phone screens on a computer, to
  /// check them during development.
  static bool get _desktop =>
      Platform.environment['CALIBRATION_LAYOUT'] != 'phone' &&
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Calibration couleur',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF3B6EA8),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      builder: (context, child) => MessageListener(state: state, child: child!),
      home: _desktop ? DesktopScreen(state: state) : HomeScreen(state: state),
    );
  }
}
