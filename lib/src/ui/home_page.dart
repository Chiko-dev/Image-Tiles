import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../engine/paper.dart';
import '../engine/source_image.dart';
import 'artwork.dart';
import 'board.dart';
import 'board_view.dart';
import 'native.dart';
import 'paper_picker.dart';
import 'sheet_slider.dart';
import 'theme.dart';
import 'tutorial.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.prefs});

  final SharedPreferences prefs;

  @override
  State<HomePage> createState() => HomePageState();
}

class HomePageState extends State<HomePage> {
  late final board = Board(
    Sheet(
      paper: PaperSize.byName(_prefs.getString('paper')),
      marginMm: _prefs.getDouble('margin') ?? Sheet.defaultMarginMm,
    ),
  );
  late bool _inches = _prefs.getBool('inches') ?? false;
  final _exportKey = GlobalKey();
  bool _teaching = false;

  /// Text of the blocking progress panel, or null when idle.
  String? _busy;

  SharedPreferences get _prefs => widget.prefs;

  @override
  void initState() {
    super.initState();
    unawaited(
      Native.listenForImages((path) async {
        await open(path, path.split('/').last);
      }),
    );
  }

  @override
  void dispose() {
    board.dispose();
    super.dispose();
  }

  // Opening -----------------------------------------------------------------

  Future<void> _chooseSource() async {
    final photos = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      backgroundColor: Tint.panel,
      constraints: const BoxConstraints(maxWidth: 520),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Photos'),
              subtitle: const Text('Art saved to your photo library'),
              onTap: () => Navigator.pop(context, true),
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: const Text('Files'),
              subtitle: const Text(
                'Exports from any art app, or cloud storage',
              ),
              onTap: () => Navigator.pop(context, false),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (photos == null) return;
    try {
      final picked = await FilePicker.pickFile(
        type: photos ? FileType.image : FileType.any,
        // The default lets iOS hand over a converted copy. This asks for the
        // original file.
        darwinOptions: const DarwinOptions(
          assetRepresentationMode: DarwinAssetRepresentationMode.current,
        ),
      );
      if (picked == null || !mounted) return;
      setState(() => _busy = 'Opening your art');
      final copy = await _keepCopy(picked.name, picked.readAsByteStream());
      await open(copy, picked.name);
    } on PlatformException catch (e) {
      _say('That image could not be loaded. ${e.message ?? ''}');
    } on FileSystemException {
      _say(
        'That image could not be copied. Check that your device has free space.',
      );
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// Pickers hand out temporary files that can vanish before the export.
  Future<String> _keepCopy(String name, Stream<Uint8List> bytes) async {
    final dir = await _artFolder();
    await dir.create(recursive: true);
    final file = File('${dir.path}/${DateTime.now().microsecondsSinceEpoch}');
    final out = file.openWrite();
    try {
      await out.addStream(bytes);
    } finally {
      await out.close();
    }
    return file.path;
  }

  /// Takes over the file at [path] and deletes it once it is replaced.
  @visibleForTesting
  Future<void> open(String path, String name) async {
    if (mounted) setState(() => _busy = 'Opening your art');
    try {
      final art = await Artwork.open(path, name);
      if (!mounted) return art.dispose();
      final previous = board.art?.path;
      setState(() {
        board.setArt(art);
        _teaching = !(_prefs.getBool('taught') ?? false);
      });
      if (previous != null && previous != path) _forget(previous);
      unawaited(_forgetEarlierSessions());
    } on ImageProblem catch (e) {
      _say(e.message);
      _forget(path);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  void _forget(String path) =>
      File(path).delete().then((_) {}, onError: (_) {});

  /// The last image of an earlier session has no one left to delete it.
  Future<void> _forgetEarlierSessions() async {
    try {
      final dir = await _artFolder();
      await for (final file in dir.list()) {
        final old = DateTime.now().difference((await file.stat()).modified);
        if (file.path != board.art?.path && old > const Duration(minutes: 10)) {
          await file.delete();
        }
      }
    } on Exception {
      // Only frees space, so it can wait for the next image.
    }
  }

  static Future<Directory> _artFolder() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/art');

  void _taught() {
    unawaited(_prefs.setBool('taught', true));
    setState(() => _teaching = false);
  }

  // Exporting ---------------------------------------------------------------

  Rect get _exportAnchor {
    final box = _exportKey.currentContext!.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Future<void> _export() async {
    final anchor = _exportAnchor;
    final action = await showModalBottomSheet<_ExportAction>(
      context: context,
      showDragHandle: true,
      backgroundColor: Tint.panel,
      constraints: const BoxConstraints(maxWidth: 520),
      isScrollControlled: true,
      builder: (context) => _ExportMenu(board: board, inches: _inches),
    );
    final art = board.art;
    if (action == null || art == null || !mounted) return;

    final layout = board.layout;
    final sheets = layout.count == 1 ? '1 sheet' : '${layout.count} sheets';
    setState(() => _busy = 'Making $sheets');
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/sheets');
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      dir.createSync(recursive: true);
      final name =
          '${_baseName(art.name)} - ${layout.cols}x${layout.rows} '
          '${layout.sheet.paper.name}.pdf';
      final path = '${dir.path}/$name';
      await art.export(layout, path);
      if (!mounted) return;
      setState(() => _busy = null);

      switch (action) {
        case _ExportAction.print:
          await Native.printPdf(
            path,
            name: name,
            pageWmm: layout.sheet.pageW,
            pageHmm: layout.sheet.pageH,
            pages: layout.count,
            anchor: anchor,
          );
        case _ExportAction.share:
          await SharePlus.instance.share(
            ShareParams(
              files: [XFile(path, mimeType: 'application/pdf')],
              sharePositionOrigin: anchor,
            ),
          );
        case _ExportAction.save:
          final saved = await FilePicker.saveFile(
            fileName: name,
            mimeType: 'application/pdf',
            bytes: await File(path).readAsBytes(),
          );
          if (saved != null) _say('Saved $name');
      }
    } on ImageProblem catch (e) {
      _say(e.message);
    } on FileSystemException {
      _say(
        'The sheets could not be written. Check that your device has free space.',
      );
    } on PlatformException catch (e) {
      _say(e.message ?? 'That did not work. Try Share instead.');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  static String _baseName(String name) {
    final dot = name.lastIndexOf('.');
    final base = (dot > 0 ? name.substring(0, dot) : name)
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ')
        .trim();
    if (base.isEmpty) return 'Image Tiles';
    return base.length > 60 ? base.substring(0, 60).trim() : base;
  }

  // Interface ---------------------------------------------------------------

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _choosePaper() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Tint.panel,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (context) => PaperPicker(
      sheet: board.sheet,
      inches: _inches,
      onSheet: (s) {
        board.setSheet(s);
        unawaited(_prefs.setString('paper', s.paper.name));
        unawaited(_prefs.setDouble('margin', s.marginMm));
      },
      onInches: (v) {
        setState(() => _inches = v);
        unawaited(_prefs.setBool('inches', v));
      },
    ),
  );

  void _explainDetail() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: Tint.panel,
      title: Text('${board.ppi.round()} pixels per inch'),
      content: const Text(
        'Your art is never resized or compressed. Every original pixel goes '
        'to the printer.\n\n'
        'Printing bigger spreads those pixels over more paper. From 200 up '
        'looks sharp close by, 100 to 200 is fine for stencils, and below '
        '100 lines start to look soft.\n\n'
        'For a sharper large print, use a bigger canvas in your art app and '
        'open that export here.',
        style: TextStyle(height: 1.4),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('OK'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            BoardView(
              board: board,
              padding: safe + const EdgeInsets.fromLTRB(20, 72, 20, 144),
            ),
            SafeArea(
              child: ListenableBuilder(
                listenable: board,
                builder: (context, _) => Stack(
                  children: [
                    if (board.art == null) Center(child: _emptyPrompt()),
                    Align(alignment: Alignment.topCenter, child: _topBar()),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: _bottomBar(),
                    ),
                  ],
                ),
              ),
            ),
            if (_teaching && board.art != null)
              Tutorial(
                image: board.art!.preview,
                sheet: board.sheet,
                aspect: board.art!.aspect,
                onDone: _taught,
              ),
            if (_busy != null) _Busy(_busy!),
          ],
        ),
      ),
    );
  }

  Widget _emptyPrompt() => Padding(
    padding: const EdgeInsets.only(bottom: 72),
    child: FilledButton.icon(
      onPressed: _chooseSource,
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 54),
        padding: const EdgeInsets.symmetric(horizontal: 24),
      ),
      icon: const Icon(Icons.add_photo_alternate_outlined),
      label: const Text('Open your art', style: TextStyle(fontSize: 16)),
    ),
  );

  Widget _topBar() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
    child: Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            heightFactor: 1,
            child: FilledButton.tonalIcon(
              onPressed: _choosePaper,
              style: _quiet,
              icon: const Icon(Icons.description_outlined, size: 20),
              label: Text(board.sheet.paper.name),
            ),
          ),
        ),
        if (board.art != null)
          _DetailPill(ppi: board.ppi, onTap: _explainDetail),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            heightFactor: 1,
            child: FilledButton(
              key: _exportKey,
              onPressed: board.art == null ? null : _export,
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
              child: const Text('Export'),
            ),
          ),
        ),
      ],
    ),
  );

  static final _quiet = FilledButton.styleFrom(
    backgroundColor: Tint.panel,
    foregroundColor: Tint.text,
    minimumSize: const Size(48, 48),
    padding: const EdgeInsets.symmetric(horizontal: 14),
  );

  Widget _bottomBar() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 620),
      child: Row(
        children: [
          Expanded(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Tint.panel,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 14, 8, 4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: _summary(),
                    ),
                    const SizedBox(height: 6),
                    SheetSlider(board: board),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          IconButton.filled(
            onPressed: _chooseSource,
            tooltip: 'Open an image',
            iconSize: 28,
            style: IconButton.styleFrom(
              backgroundColor: Tint.panel,
              foregroundColor: Tint.accent,
              minimumSize: const Size(64, 64),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
              ),
            ),
            icon: const Icon(Icons.add_photo_alternate_outlined),
          ),
        ],
      ),
    ),
  );

  Widget _summary() {
    final n = board.count;
    return Row(
      children: [
        Text(
          n == 1 ? '1 sheet' : '$n sheets',
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: Tint.accent,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            board.art == null
                ? 'No art yet'
                : formatSize(board.artW, board.artH, inches: _inches),
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Tint.muted,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

class _DetailPill extends StatelessWidget {
  const _DetailPill({required this.ppi, required this.onTap});

  final double ppi;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (word, color) = ppi >= 200
        ? ('Sharp', Tint.good)
        : ppi >= 100
        ? ('Good', Tint.fair)
        : ('Soft', Tint.low);
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
      child: Text.rich(
        TextSpan(
          text: word,
          style: TextStyle(color: color, fontWeight: FontWeight.w700),
          children: [
            TextSpan(
              text: '  ${ppi.round()} PPI',
              style: const TextStyle(
                color: Tint.text,
                fontWeight: FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _ExportAction { print, share, save }

class _ExportMenu extends StatelessWidget {
  const _ExportMenu({required this.board, required this.inches});

  final Board board;
  final bool inches;

  @override
  Widget build(BuildContext context) {
    final n = board.count;
    final paper = board.sheet.paper.name;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    n == 1 ? '1 $paper sheet' : '$n $paper sheets',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Prints at ${formatSize(board.artW, board.artH, inches: inches)} in '
                    'full original quality. If your printer asks about size, choose '
                    '100% or Actual size, not Fit to page.',
                    style: const TextStyle(color: Tint.muted, height: 1.4),
                  ),
                ],
              ),
            ),
            _tile(
              context,
              _ExportAction.print,
              Icons.print_outlined,
              'Print',
              'Send straight to a printer',
            ),
            _tile(
              context,
              _ExportAction.share,
              Icons.ios_share,
              'Share',
              'Send the PDF to another app or person',
            ),
            _tile(
              context,
              _ExportAction.save,
              Icons.download_outlined,
              'Save to device',
              'One PDF, one page per sheet',
            ),
          ],
        ),
      ),
    );
  }

  static Widget _tile(
    BuildContext context,
    _ExportAction action,
    IconData icon,
    String title,
    String detail,
  ) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
    leading: Icon(icon),
    title: Text(title),
    subtitle: Text(detail),
    onTap: () => Navigator.pop(context, action),
  );
}

class _Busy extends StatelessWidget {
  const _Busy(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    children: [
      const ModalBarrier(dismissible: false, color: Color(0xAA0E0E10)),
      Semantics(
        liveRegion: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Tint.panel,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox.square(
                  dimension: 22,
                  child: CircularProgressIndicator(strokeWidth: 3),
                ),
                const SizedBox(width: 16),
                Text(text, style: const TextStyle(fontSize: 16)),
              ],
            ),
          ),
        ),
      ),
    ],
  );
}
