import 'package:material_ui/material_ui.dart';

import '../core/engine.dart';
import 'app_state.dart';
import 'report_sheet.dart';
import 'tools.dart' show renameProfile;

const _months = [
  'janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', //
  'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.',
];

String frenchDate(DateTime d) {
  final hh = d.hour.toString().padLeft(2, '0');
  final mm = d.minute.toString().padLeft(2, '0');
  return '${d.day} ${_months[d.month - 1]}, $hh:$mm';
}

String profileTitle(ColorProfile p) =>
    p.name ?? 'Mire du ${frenchDate(p.created.toLocal())}';

/// For a narrow button: the name, or the day of the chart.
String shortProfileTitle(ColorProfile p) =>
    p.name ?? frenchDate(p.created.toLocal());

String deText(double v, {int digits = 1}) =>
    v.toStringAsFixed(digits).replaceAll('.', ',');

String profileDetail(ColorProfile p) {
  final parts = <String>[
    if (p.reliability != null) 'fiabilité ${p.reliability!.label}',
  ];
  final loo = p.meanDeLeaveOneOut;
  if (loo != null) parts.add('écart attendu ΔE ${deText(loo)}');
  parts.add(p.mix.isFull ? 'correction complète' : 'correction dosée');
  return parts.join(' · ');
}

void showReport(BuildContext context, ColorProfile p) {
  if (MediaQuery.sizeOf(context).width >= 900) {
    showDialog<void>(
      context: context,
      builder: (_) => ReportDialog(profile: p),
    );
    return;
  }
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => ReportSheet(profile: p),
  );
}

/// The 28 reference colours, as a small picture of the chart.
class ChartSwatch extends StatelessWidget {
  final double width;
  const ChartSwatch({super.key, this.width = 44});

  @override
  Widget build(BuildContext context) {
    final cell = (width - 6) / 7;
    return ExcludeSemantics(
      child: Container(
        width: width,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: const Color(0xFFECEBE7),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Wrap(
          children: [
            for (final p in ChartSpec.patches)
              Builder(
                builder: (_) {
                  final c = labToSrgb8(p.lab);
                  return Container(
                    width: cell,
                    height: cell,
                    color: Color.fromARGB(255, c[0], c[1], c[2]),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}

class KindBadge extends StatelessWidget {
  final bool raw;
  const KindBadge({super.key, required this.raw});
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        raw ? 'RAW' : 'JPEG',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: scheme.onSecondaryContainer,
        ),
      ),
    );
  }
}

/// Listens to [AppState.messages] and shows them as snack bars.
class MessageListener extends StatefulWidget {
  final AppState state;
  final Widget child;
  const MessageListener({super.key, required this.state, required this.child});

  @override
  State<MessageListener> createState() => _MessageListenerState();
}

class _MessageListenerState extends State<MessageListener> {
  late final _sub = widget.state.messages.listen((text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  });

  @override
  void initState() {
    super.initState();
    _sub;
  }

  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Kept profiles, newest first, and a way to load one from a file.
Future<void> showProfilePicker(BuildContext context, AppState state) {
  final wide = MediaQuery.sizeOf(context).width >= 900;
  Widget body(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) {
      final theme = Theme.of(context);
      final active = state.activeProfile;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('Choisir un profil', style: theme.textTheme.titleLarge),
          ),
          if (state.library.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Aucun profil gardé pour l\'instant : chaque mire mesurée '
                'est ajoutée ici.',
              ),
            ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final sp in state.library)
                  ListTile(
                    minTileHeight: 64,
                    leading: const ChartSwatch(),
                    title: Text(
                      profileTitle(sp.profile),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${sp.profile.sourceKind == 'raw' ? 'RAW' : 'JPEG'}'
                      '${sp.profile.name != null
                          ? ' · ${frenchDate(sp.profile.created.toLocal())}'
                          : sp.profile.sourceName != null
                          ? ' · ${sp.profile.sourceName}'
                          : ''}'
                      '${sp.profile.meanDeLeaveOneOut != null ? ' · ΔE ${deText(sp.profile.meanDeLeaveOneOut!)}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    selected:
                        active != null && active.created == sp.profile.created,
                    trailing: PopupMenuButton<void Function()>(
                      tooltip: 'Options du profil',
                      onSelected: (f) => f(),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: () => renameProfile(context, state, sp),
                          child: const Text('Renommer…'),
                        ),
                        PopupMenuItem(
                          value: () => state.deleteStoredProfile(sp),
                          child: const Text('Retirer de la liste'),
                        ),
                      ],
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      state.useStoredProfile(sp);
                    },
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              icon: const Icon(Icons.folder_open),
              label: const Text('Ouvrir un fichier .json…'),
              onPressed: () {
                Navigator.pop(context);
                state.loadProfile();
              },
            ),
          ),
        ],
      );
    },
  );
  if (wide) {
    return showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 640),
          child: Padding(
            padding: const EdgeInsets.only(top: 20),
            child: body(context),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.8,
      ),
      child: SafeArea(child: body(context)),
    ),
  );
}
