import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../engine/export_name.dart';
import '../engine/layout.dart';
import '../engine/paper.dart';
import '../engine/png_tiles.dart' show keepsPixels;
import '../engine/source_image.dart';
import '../engine/stencil.dart' show StencilStyle;
import '../platform/exports.dart' as exports;
import '../platform/platform.dart' as platform;
import 'artwork.dart';
import 'board.dart';
import 'board_painter.dart' show formatAngle;
import 'board_view.dart';
import 'close_up.dart';
import 'export_sheets.dart';
import 'paper_picker.dart';
import 'sharpen_slider.dart';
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
      overlapMm: _prefs.getBool('overlap') ?? false ? Sheet.joinOverlapMm : 0,
    ),
  );
  late bool _inches = _prefs.getBool('inches') ?? false;
  final _exportKey = GlobalKey();
  bool _teaching = false;

  /// Whether the before and after close-up is on screen.
  bool _comparing = false;
  Timer? _compareEnd;

  /// Text of the blocking progress panel, or null when idle.
  String? _busy;

  SharedPreferences get _prefs => widget.prefs;

  @override
  void initState() {
    super.initState();
    unawaited(
      platform.listenForImages((name, bytes) async => open(bytes, name)),
    );
  }

  @override
  void dispose() {
    _compareEnd?.cancel();
    board.dispose();
    super.dispose();
  }

  // Opening -----------------------------------------------------------------

  Future<void> _choose() async {
    final photos = platform.hasSeparatePhotoPicker ? await _askWhere() : false;
    if (photos == null) return;
    try {
      final picked = await platform.pickImage(photos: photos);
      if (picked != null) await open(picked.$2, picked.$1);
    } on Exception {
      _say('That image could not be loaded. Try saving it to Files first.');
    }
  }

  Future<bool?> _askWhere() => showModalBottomSheet<bool>(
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
            subtitle: const Text('Exports from any art app, or cloud storage'),
            onTap: () => Navigator.pop(context, false),
          ),
          const SizedBox(height: 12),
        ],
      ),
    ),
  );

  @visibleForTesting
  Future<void> open(Uint8List bytes, String name) async {
    if (!mounted) return;
    setState(() => _busy = 'Opening your art');
    try {
      final art = await Artwork.open(bytes, name);
      if (!mounted) return art.dispose();
      setState(() {
        board.setArt(art);
        _teaching = !(_prefs.getBool('taught') ?? false);
      });
    } on ImageProblem catch (e) {
      _say(e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  void _taught() {
    unawaited(_prefs.setBool('taught', true));
    setState(() => _teaching = false);
  }

  /// The style that the switch turns on: the one used last.
  StencilStyle get _style => StencilStyle.values.firstWhere(
    (s) => s.name == _prefs.getString('stencil'),
    orElse: () => StencilStyle.texture,
  );

  Future<void> _setStencil(StencilStyle? style) => _attempt(() async {
    if (style != null) unawaited(_prefs.setString('stencil', style.name));
    await _whileBusy(
      style != null ? 'Making the stencil' : 'Back to the original',
      () => board.setStencil(style),
    );
  });

  Future<void> _setCutout(bool on) => _attempt(() async {
    const working = 'Removing the background';
    await _whileBusy(
      on ? working : 'Back to the original',
      () => board.setCutout(
        on,
        onProgress: (done) {
          if (!mounted || _busy == null) return;
          setState(
            () => _busy = done < 1
                ? 'First time only: downloading, ${(done * 100).floor()}%'
                : working,
          );
        },
      ),
    );
  });

  void _setOverlaps(bool on) {
    board.setOverlaps(on);
    unawaited(_prefs.setBool('overlap', on));
    if (on && board.count == 1) {
      _say('The marks appear when the art covers two or more sheets.');
    }
  }

  void _compare(bool dragging) {
    _compareEnd?.cancel();
    if (dragging) {
      setState(() => _comparing = true);
    } else {
      _compareEnd = Timer(
        const Duration(seconds: 3),
        () => setState(() => _comparing = false),
      );
    }
  }

  // Exporting ---------------------------------------------------------------

  Rect get _exportAnchor {
    final box = _exportKey.currentContext!.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// The PDF is made before the menu opens, because browsers only allow
  /// sharing right after a tap.
  Future<void> _export() async {
    final art = board.art!;
    final layout = board.layout;
    final sharpen = board.canSharpen ? board.sharpen : 0.0;
    final base =
        '${_baseName(art.name)} - ${layout.cols}x${layout.rows} '
        '${layout.sheet.paper.name}${board.cutout ? ' cutout' : ''}'
        '${board.stencil != null ? ' stencil' : ''}'
        '${sharpen > 0 ? ' sharpened' : ''}';
    var format = ExportFormat.values.firstWhere(
      (f) => f.name == _prefs.getString('format'),
      orElse: () => ExportFormat.pdf,
    );
    final anchor = _exportAnchor;
    await _attempt(() async {
      final sheets = layout.count == 1 ? '1 sheet' : '${layout.count} sheets';
      final files = await _whileBusy(
        sharpen > 0 ? 'Sharpening $sheets' : 'Making $sheets',
        () async {
          try {
            return await _makeFiles(art, layout, base, format, sharpen);
          } on ImageProblem {
            if (format == ExportFormat.pdf) rethrow;
            // Some art is too large for PNG sheets here. The PDF still works.
            format = ExportFormat.pdf;
            return _makeFiles(art, layout, base, format, sharpen);
          }
        },
      );
      if (!mounted) return;
      final choice = await showPanel<ExportChoice>(
        context,
        ExportPanel(
          heading: layout.count == 1
              ? '1 ${layout.sheet.paper.name} sheet'
              : '${layout.count} ${layout.sheet.paper.name} sheets',
          size: formatSize(
            layout.drawingSize.$1,
            layout.drawingSize.$2,
            inches: _inches,
          ),
          artName: _baseName(art.name),
          stencil: board.stencil != null,
          cutout: board.cutout,
          overlaps: board.overlaps && layout.count > 1,
          sharpened: sharpen > 0,
          exactPng: keepsPixels(layout),
          format: format,
          files: files,
          make: (f) => _makeFiles(art, layout, base, f, sharpen),
        ),
      );
      if (choice == null) return;
      final chosen = choice.files;
      unawaited(_prefs.setString('format', chosen.first.format.name));
      switch (choice.action) {
        case ExportAction.save:
          await _save(choice.folder, chosen);
        case ExportAction.print:
          await platform.printPdf(chosen.single, anchor);
        case ExportAction.share:
          await platform.shareFiles(chosen, anchor);
        case ExportAction.download:
          platform.downloadPdf(chosen.single);
      }
    });
  }

  static Future<List<ExportFile>> _makeFiles(
    Artwork art,
    TileLayout layout,
    String name,
    ExportFormat format,
    double sharpen,
  ) async {
    switch (format) {
      case ExportFormat.pdf:
        final pdf = await art.exportPdf(layout, sharpen: sharpen);
        return [ExportFile('$name.pdf', format, pdf)];
      case ExportFormat.png:
        final sheets = await art.exportPngs(layout, sharpen: sharpen);
        return [
          for (final (i, png) in sheets.indexed)
            ExportFile(
              '$name - '
              '${TileLayout.label(i % layout.cols, i ~/ layout.cols)}.png',
              format,
              png,
            ),
        ];
    }
  }

  Future<void> _save(String folder, List<ExportFile> files) async {
    if (await exports.folderName() == null && !await exports.chooseFolder()) {
      _say('Not saved. Choose a folder for your exports first.');
      return;
    }
    final saved = await _whileBusy(
      'Saving',
      () => exports.saveExport(folder, files),
    );
    _say('Saved in the folder $saved');
  }

  void _showExports() {
    unawaited(
      showPanel<void>(
        context,
        ExportsPanel(
          onAction: (export, action) => _attempt(() async {
            final anchor = _exportAnchor;
            switch (action) {
              case SavedAction.open:
                await platform.openFiles(exports.readExport(export));
              case SavedAction.print:
                final files = await exports.readExport(export);
                await platform.printPdf(files.single, anchor);
              case SavedAction.share:
                final files = await exports.readExport(export);
                await platform.shareFiles(files, anchor);
            }
          }),
          onBrowse: () => _attempt(() async {
            final picked = await exports.browseFolder();
            if (picked != null) {
              await platform.openFiles(Future.value([picked]));
            }
          }),
        ),
      ),
    );
  }

  Future<T> _whileBusy<T>(String text, Future<T> Function() work) async {
    setState(() => _busy = text);
    try {
      return await work();
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// Turns anything that goes wrong into a message the user can act on.
  Future<void> _attempt(Future<void> Function() work) async {
    try {
      await work();
    } on ImageProblem catch (e) {
      _say(e.message);
    } on PlatformException catch (e) {
      _say(e.message ?? 'That did not work. Try Share instead.');
    } on Object {
      _say(
        'That did not work. Check the export folder in the options next to '
        'Export, and that there is free space.',
      );
    }
  }

  static String _baseName(String name) {
    final dot = name.lastIndexOf('.');
    return safeFileName(
      dot > 0 ? name.substring(0, dot) : name,
      fallback: 'Image Tiles',
    );
  }

  // Interface ---------------------------------------------------------------

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          // Above the controls, so that the exports button stays reachable.
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 172),
        ),
      );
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
        'Your art is never compressed, and every original pixel goes to the '
        'printer as it is unless you turn on Sharpen, Stencil or '
        'Remove background.\n\n'
        'Printing bigger spreads those pixels over more paper. From 200 up '
        'looks sharp close by, 100 to 200 is fine for stencils, and below '
        '100 lines start to look soft.\n\n'
        'The Sharpen slider redraws soft edges for large prints. It cannot add '
        'detail that was never drawn, so a bigger canvas in your art app is '
        'still the best way to a sharp large print.',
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
            ListenableBuilder(
              listenable: board,
              builder: (context, _) => TweenAnimationBuilder<double>(
                // Makes room for the switches.
                tween: Tween(end: board.art == null ? 192 : 244),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 250),
                curve: Curves.easeInOut,
                builder: (context, bottom, _) => BoardView(
                  board: board,
                  padding: safe + EdgeInsets.fromLTRB(20, 72, 20, bottom),
                ),
              ),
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
                    if (board.art != null)
                      Positioned(
                        left: 12,
                        right: 12,
                        bottom: 184,
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: _switches(),
                          ),
                        ),
                      ),
                    if (_comparing && board.canSharpen)
                      Positioned(
                        left: 12,
                        right: 12,
                        bottom: 184,
                        child: IgnorePointer(
                          child: Center(child: CloseUp(board: board)),
                        ),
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
      onPressed: _choose,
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
        FilledButton.tonalIcon(
          onPressed: _choosePaper,
          style: _quiet,
          icon: const Icon(Icons.description_outlined, size: 20),
          label: Text(board.sheet.paper.name),
        ),
        Expanded(
          child: board.art == null
              ? const SizedBox.shrink()
              : FittedBox(
                  fit: BoxFit.scaleDown,
                  child: _DetailPill(ppi: board.ppi, onTap: _explainDetail),
                ),
        ),
        IconButton.filled(
          onPressed: () => showPanel<void>(context, const ExportOptions()),
          tooltip: 'Export options',
          style: IconButton.styleFrom(
            backgroundColor: Tint.panel,
            foregroundColor: Tint.text,
            minimumSize: const Size(48, 48),
          ),
          icon: const Icon(Icons.tune),
        ),
        const SizedBox(width: 8),
        FilledButton(
          key: _exportKey,
          onPressed: board.art == null ? null : _export,
          style: FilledButton.styleFrom(
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 18),
          ),
          child: const Text('Export'),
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
      constraints: const BoxConstraints(maxWidth: 700),
      child: Row(
        children: [
          _corner('Exports', Icons.folder_open_outlined, _showExports),
          const SizedBox(width: 8),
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
                    SharpenSlider(board: board, onDragging: _compare),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _stencilSwitch(),
              const SizedBox(height: 8),
              _corner(
                'Open an image',
                Icons.add_photo_alternate_outlined,
                _choose,
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _switches() => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 8,
    children: [
      if (platform.canCutOut)
        _switch(
          'Remove background',
          Icons.content_cut,
          board.cutout,
          _setCutout,
        ),
      _switch('Matching marks', Icons.join_inner, board.overlaps, _setOverlaps),
      if (board.stencil != null) _styles(),
    ],
  );

  Widget _switch(
    String label,
    IconData icon,
    bool on,
    ValueChanged<bool> onChanged,
  ) {
    final color = on ? Tint.onAccent : Tint.accent;
    return Semantics(
      toggled: on,
      child: TextButton.icon(
        onPressed: () => onChanged(!on),
        style: TextButton.styleFrom(
          backgroundColor: on ? Tint.accent : Tint.panel,
          foregroundColor: on ? Tint.onAccent : Tint.text,
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        icon: Icon(icon, size: 20, color: color),
        label: Text(label),
      ),
    );
  }

  Widget _styles() => SegmentedButton<StencilStyle>(
    showSelectedIcon: false,
    style: SegmentedButton.styleFrom(
      backgroundColor: Tint.panel,
      minimumSize: const Size(0, 44),
    ),
    segments: [
      for (final style in StencilStyle.values)
        ButtonSegment(value: style, label: Text(style.label)),
    ],
    selected: {board.stencil!},
    onSelectionChanged: (picked) => _setStencil(picked.single),
  );

  double get _cornerWidth => MediaQuery.sizeOf(context).width < 430 ? 52 : 64;

  Widget _stencilSwitch() {
    final on = board.stencil != null;
    final color = board.art == null
        ? Tint.muted
        : on
        ? Tint.onAccent
        : Tint.accent;
    return Semantics(
      toggled: on,
      child: TextButton(
        onPressed: board.art == null
            ? null
            : () => _setStencil(on ? null : _style),
        style: TextButton.styleFrom(
          backgroundColor: on ? Tint.accent : Tint.panel,
          fixedSize: Size(_cornerWidth, 64),
          minimumSize: Size.zero,
          padding: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.draw_outlined, size: 24, color: color),
            const SizedBox(height: 3),
            Text(
              'Stencil',
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _corner(String label, IconData icon, VoidCallback onPressed) {
    return IconButton.filled(
      onPressed: onPressed,
      tooltip: label,
      iconSize: 28,
      style: IconButton.styleFrom(
        backgroundColor: Tint.panel,
        foregroundColor: Tint.accent,
        minimumSize: Size(_cornerWidth, 64),
        padding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      icon: Icon(icon),
    );
  }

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
                : formatSize(
                        board.layout.drawingSize.$1,
                        board.layout.drawingSize.$2,
                        inches: _inches,
                      ) +
                      (board.angle % 360 == 0
                          ? ''
                          : '  ${formatAngle(board.angle)}'),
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
