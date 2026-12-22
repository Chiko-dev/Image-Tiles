import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../engine/export_name.dart';
import '../engine/source_image.dart';
import '../platform/exports.dart' as exports;
import '../platform/platform.dart' as platform;
import 'theme.dart';

Future<T?> showPanel<T>(BuildContext context, Widget child) =>
    showModalBottomSheet<T>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Tint.panel,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (context) => child,
    );

String formatDate(DateTime d) {
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${d.day} ${months[d.month - 1]} ${d.year}';
}

const _title = TextStyle(fontSize: 20, fontWeight: FontWeight.w700);
const _note = TextStyle(color: Tint.muted, height: 1.4);

enum ExportAction { save, print, share, download }

/// What the user decided in the export panel.
class ExportChoice {
  const ExportChoice(this.action, this.folder, this.files);
  final ExportAction action;

  /// Name of the new folder for this export.
  final String folder;
  final List<ExportFile> files;
}

/// Asks who the piece is for and when, then what to do with the sheets.
class ExportPanel extends StatefulWidget {
  const ExportPanel({
    super.key,
    required this.heading,
    required this.size,
    required this.artName,
    required this.stencil,
    required this.cutout,
    required this.overlaps,
    required this.sharpened,
    required this.exactPng,
    required this.format,
    required this.files,
    required this.make,
  });

  final String heading;
  final String size;
  final String artName;
  final bool stencil;
  final bool cutout;

  /// Whether there are matching marks to explain.
  final bool overlaps;
  final bool sharpened;

  /// Whether PNG sheets can hold the art's own pixels.
  final bool exactPng;

  /// The format to start with, and its finished [files].
  final ExportFormat format;
  final List<ExportFile> files;

  /// Called when the user switches to the other format.
  final Future<List<ExportFile>> Function(ExportFormat format) make;

  @override
  State<ExportPanel> createState() => _ExportPanelState();
}

class _ExportPanelState extends State<ExportPanel> {
  final _client = TextEditingController();
  DateTime _date = DateUtils.dateOnly(DateTime.now());
  late final _location = exports.folderName();
  late ExportFormat _format = widget.format;
  late final _made = {widget.format: widget.files};
  String? _problem;

  /// Files are made here, before a button is pressed, because browsers only
  /// allow sharing right after a tap.
  Future<void> _choose(ExportFormat format) async {
    setState(() {
      _format = format;
      _problem = null;
    });
    if (_made.containsKey(format)) return;
    try {
      final files = await widget.make(format);
      if (mounted) setState(() => _made[format] = files);
    } on Object catch (e) {
      if (!mounted || _format != format) return;
      setState(
        () => _problem = e is ImageProblem
            ? e.message
            : 'The images could not be made. Close other apps or tabs and try '
                  'again, or choose PDF.',
      );
    }
  }

  @override
  void dispose() {
    _client.dispose();
    super.dispose();
  }

  String get _folder =>
      exportFolderName(_client.text, _date, art: widget.artName);

  bool get _ready => _made.containsKey(_format);

  void _finish(ExportAction action) =>
      Navigator.pop(context, ExportChoice(action, _folder, _made[_format]!));

  Future<void> _pickDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(today.year - 1),
      lastDate: DateTime(today.year + 5, 12, 31),
      helpText: 'Tattoo date',
    );
    if (picked != null && mounted) setState(() => _date = picked);
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.heading, style: _title),
          const SizedBox(height: 6),
          Text(
            'Prints at ${widget.size}, '
            '${widget.cutout ? 'without its background, ' : ''}'
            '${widget.stencil ? 'as a stencil, ' : ''}'
            '${widget.sharpened
                ? 'sharpened'
                : _format == ExportFormat.png && !widget.exactPng
                ? 'turned to your angle'
                : 'in full original quality'}. '
            'If your printer asks about size, choose 100% or Actual size, not Fit to page.',
            style: _note,
          ),
          if (widget.overlaps) ...[
            const SizedBox(height: 10),
            const Text(
              'Cut along the dashed lines. Start with A1 and lay each next '
              'sheet over the edge of the one before, 1 on 1 and 2 on 2, then '
              'tape.',
              style: _note,
            ),
          ],
          const SizedBox(height: 16),
          SegmentedButton<ExportFormat>(
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(
              minimumSize: const Size(0, 48),
              foregroundColor: Tint.text,
              side: const BorderSide(color: Tint.line),
            ),
            segments: const [
              ButtonSegment(
                value: ExportFormat.pdf,
                icon: Icon(Icons.picture_as_pdf_outlined),
                label: Text('One PDF'),
              ),
              ButtonSegment(
                value: ExportFormat.png,
                icon: Icon(Icons.photo_library_outlined),
                label: Text('PNG images'),
              ),
            ],
            selected: {_format},
            onSelectionChanged: (s) => _choose(s.single),
          ),
          if (_format == ExportFormat.png && !widget.exactPng) ...[
            const SizedBox(height: 10),
            const Text(
              'At this angle the PNG images have to be redrawn, which changes '
              'their pixels slightly. One PDF keeps the originals.',
              style: _note,
            ),
          ],
          if (_problem != null) ...[
            const SizedBox(height: 10),
            Text(_problem!, style: _note.copyWith(color: Tint.low)),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _client,
            textCapitalization: TextCapitalization.words,
            autocorrect: false,
            inputFormatters: [LengthLimitingTextInputFormatter(60)],
            decoration: const InputDecoration(
              labelText: 'Client name',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.person_outline),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _pickDate,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 56),
              alignment: Alignment.centerLeft,
              foregroundColor: Tint.text,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            icon: const Icon(Icons.event_outlined),
            label: Text('Tattoo date: ${formatDate(_date)}'),
          ),
          const SizedBox(height: 14),
          FutureBuilder(
            future: _location,
            builder: (context, location) => Text(
              location.data == null
                  ? 'New folder: $_folder'
                  : 'New folder: ${location.data} / $_folder',
              style: _note,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _ready ? () => _finish(ExportAction.save) : null,
            style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
            icon: _ready || _problem != null
                ? const Icon(Icons.create_new_folder_outlined)
                : const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
            label: Text(
              _ready || _problem != null ? 'Save export' : 'Making the images',
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              if (platform.canPrint && _format == ExportFormat.pdf)
                _other(ExportAction.print, Icons.print_outlined, 'Print'),
              if (platform.canShare)
                _other(
                  ExportAction.share,
                  Icons.ios_share,
                  platform.canPrint ? 'Share' : 'Print or share',
                ),
              if (platform.canDownload && _format == ExportFormat.pdf)
                _other(
                  ExportAction.download,
                  Icons.download_outlined,
                  'Download PDF',
                ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _other(ExportAction action, IconData icon, String text) =>
      TextButton.icon(
        onPressed: _ready ? () => _finish(action) : null,
        style: TextButton.styleFrom(
          foregroundColor: Tint.text,
          minimumSize: const Size(0, 48),
        ),
        icon: Icon(icon),
        label: Text(text),
      );
}

/// Where exports go.
class ExportOptions extends StatefulWidget {
  const ExportOptions({super.key});

  @override
  State<ExportOptions> createState() => _ExportOptionsState();
}

class _ExportOptionsState extends State<ExportOptions> {
  late var _name = exports.folderName();
  bool _failed = false;

  Future<void> _change() async {
    try {
      final chosen = await exports.chooseFolder();
      if (!mounted) return;
      setState(() {
        _failed = false;
        if (chosen) _name = exports.folderName();
      });
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Export folder', style: _title),
          const SizedBox(height: 14),
          FutureBuilder(
            future: _name,
            builder: (context, name) => Row(
              children: [
                const Icon(Icons.folder_outlined, color: Tint.accent),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    name.connectionState != ConnectionState.done
                        ? ''
                        : name.data ?? 'Not chosen yet',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (exports.canChooseFolder)
                  FilledButton(
                    onPressed: _change,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 48),
                    ),
                    child: Text(name.data == null ? 'Choose' : 'Change'),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text(
            _failed
                ? 'That folder cannot be used. Try another one.'
                : exports.folderHint,
            style: _note,
          ),
          const SizedBox(height: 8),
          const Text(
            'Every export gets its own folder in here, named after the client '
            'and the tattoo date.',
            style: _note,
          ),
        ],
      ),
    ),
  );
}

/// What to do with a saved export.
enum SavedAction { open, print, share }

/// The exports made so far.
class ExportsPanel extends StatefulWidget {
  const ExportsPanel({
    super.key,
    required this.onAction,
    required this.onBrowse,
  });

  final void Function(SavedExport export, SavedAction action) onAction;
  final VoidCallback onBrowse;

  @override
  State<ExportsPanel> createState() => _ExportsPanelState();
}

class _ExportsPanelState extends State<ExportsPanel> {
  late final _all = exports.listExports();
  late final _name = exports.folderName();

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.75,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
            child: FutureBuilder(
              future: _name,
              builder: (context, name) => Row(
                children: [
                  Expanded(
                    child: Text(
                      name.data == null ? 'Exports' : 'Exports in ${name.data}',
                      style: _title,
                    ),
                  ),
                  if (exports.canBrowse && name.data != null)
                    TextButton.icon(
                      onPressed: widget.onBrowse,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 48),
                      ),
                      icon: const Icon(Icons.folder_open_outlined),
                      label: const Text('Open folder'),
                    ),
                ],
              ),
            ),
          ),
          Flexible(
            child: FutureBuilder(
              future: _all,
              builder: (context, all) {
                if (all.hasError) {
                  return const _Message(
                    'The folder could not be read. Choose it again with the '
                    'options button next to Export.',
                  );
                }
                final items = all.data;
                if (items == null) {
                  return const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                if (items.isEmpty) {
                  return const _Message(
                    'Nothing here yet. Press Export and save your first piece.',
                  );
                }
                return ListView.builder(
                  shrinkWrap: true,
                  itemCount: items.length,
                  itemBuilder: (context, i) => _row(items[i]),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );

  Widget _row(SavedExport e) => ListTile(
    contentPadding: const EdgeInsets.only(left: 20, right: 8),
    leading: Icon(
      e.format == ExportFormat.pdf
          ? Icons.picture_as_pdf_outlined
          : Icons.photo_library_outlined,
    ),
    title: Text(e.folder),
    subtitle: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
    onTap: () => widget.onAction(
      e,
      platform.canOpen ? SavedAction.open : SavedAction.share,
    ),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (platform.canPrint && e.format == ExportFormat.pdf)
          IconButton(
            tooltip: 'Print',
            onPressed: () => widget.onAction(e, SavedAction.print),
            icon: const Icon(Icons.print_outlined),
          ),
        if (platform.canShare)
          IconButton(
            tooltip: platform.canPrint ? 'Share' : 'Print or share',
            onPressed: () => widget.onAction(e, SavedAction.share),
            icon: const Icon(Icons.ios_share),
          ),
      ],
    ),
  );
}

class _Message extends StatelessWidget {
  const _Message(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
    child: Text(text, style: _note),
  );
}
