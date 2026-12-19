import 'package:material_ui/material_ui.dart';

import 'ui/home_page.dart';

/// A JPEG path given on the command line (Windows "Ouvrir avec") is opened
/// at start-up.
void main(List<String> args) {
  runApp(CalibrationApp(initialPath: args.isEmpty ? null : args.first));
}

class CalibrationApp extends StatelessWidget {
  final String? initialPath;
  const CalibrationApp({super.key, this.initialPath});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Calibration couleur',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF3B6EA8), brightness: Brightness.dark),
        useMaterial3: true,
      ),
      home: HomePage(initialPath: initialPath),
    );
  }
}
