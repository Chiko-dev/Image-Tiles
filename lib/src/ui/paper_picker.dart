import 'package:material_ui/material_ui.dart';

import '../engine/paper.dart';
import 'theme.dart';

String formatLength(double mm, {required bool inches}) =>
    (inches ? mm / 25.4 : mm / 10).toStringAsFixed(1);

String formatSize(double wMm, double hMm, {required bool inches}) =>
    '${formatLength(wMm, inches: inches)} × ${formatLength(hMm, inches: inches)} '
    '${inches ? 'in' : 'cm'}';

/// Paper size, direction, border and units.
class PaperPicker extends StatefulWidget {
  const PaperPicker({
    super.key,
    required this.sheet,
    required this.inches,
    required this.onSheet,
    required this.onInches,
  });

  final Sheet sheet;
  final bool inches;
  final ValueChanged<Sheet> onSheet;
  final ValueChanged<bool> onInches;

  @override
  State<PaperPicker> createState() => _PaperPickerState();
}

class _PaperPickerState extends State<PaperPicker> {
  late var _sheet = widget.sheet;
  late var _inches = widget.inches;

  void _set(Sheet s) {
    setState(() => _sheet = s);
    widget.onSheet(s);
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const _Heading('Paper in your printer'),
          _papers(PaperSize.iso),
          const SizedBox(height: 10),
          _papers(PaperSize.us),
          const _Heading('Direction'),
          _choice<bool>(
            value: _sheet.landscape,
            options: const {false: 'Portrait', true: 'Landscape'},
            onChanged: (v) => _set(_sheet.copyWith(landscape: v)),
          ),
          const _Heading('White border'),
          _choice<int>(
            value: _sheet.marginMm.round(),
            options: const {0: 'None', 5: '5 mm', 10: '10 mm'},
            onChanged: (v) => _set(_sheet.copyWith(marginMm: v.toDouble())),
          ),
          const SizedBox(height: 8),
          const Text(
            'Most printers cannot print to the paper edge. The border keeps '
            'your art out of that edge, so trim it off and tape the sheets '
            'together. Choose None only for borderless printing.',
            style: TextStyle(color: Tint.muted, height: 1.4),
          ),
          const _Heading('Units'),
          _choice<bool>(
            value: _inches,
            options: const {false: 'Centimetres', true: 'Inches'},
            onChanged: (v) {
              setState(() => _inches = v);
              widget.onInches(v);
            },
          ),
        ],
      ),
    ),
  );

  Widget _papers(List<PaperSize> papers) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final p in papers)
        ChoiceChip(
          label: Text.rich(
            TextSpan(
              text: p.name,
              style: const TextStyle(fontWeight: FontWeight.w700),
              children: [
                TextSpan(
                  text: '  ${formatSize(p.shortMm, p.longMm, inches: _inches)}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w400,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          showCheckmark: false,
          selected: p.name == _sheet.paper.name,
          selectedColor: Tint.accent,
          labelStyle: TextStyle(
            color: p.name == _sheet.paper.name ? Tint.onAccent : Tint.text,
          ),
          onSelected: (_) => _set(_sheet.copyWith(paper: p)),
        ),
    ],
  );

  Widget _choice<T extends Object>({
    required T value,
    required Map<T, String> options,
    required ValueChanged<T> onChanged,
  }) => SegmentedButton<T>(
    showSelectedIcon: false,
    segments: [
      for (final MapEntry(:key, value: text) in options.entries)
        ButtonSegment(value: key, label: Text(text)),
    ],
    selected: {value},
    onSelectionChanged: (s) => onChanged(s.single),
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 10),
    child: Text(
      text,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
    ),
  );
}
