import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../editor/pdf_editor_page.dart';
import '../scan/image_filters.dart';
import '../scan/scan_image.dart';
import '../scan/scan_service.dart';
import '../services/file_service.dart';
import '../services/pdf_open.dart';
import '../services/recent_store.dart';
import '../widgets/dialogs.dart';
import 'compress_page.dart';
import 'organize_page.dart';
import 'protect_page.dart';
import 'split_page.dart';
import 'tools/ocr_page.dart';
import 'tools/pdf_to_excel_page.dart';
import 'tools/pdf_to_images_page.dart';
import 'tools/pdf_to_word_page.dart';
import 'viewer_page.dart';

/// CamScanner-style document view: every page as a numbered thumbnail, tap to
/// read, long-press to select pages (share / rotate / extract / delete), and
/// the common actions in a bottom bar.
class DocumentPage extends StatefulWidget {
  const DocumentPage({required this.path, required this.name, super.key});

  final String path;
  final String name;

  @override
  State<DocumentPage> createState() => _DocumentPageState();
}

class _DocumentPageState extends State<DocumentPage> {
  late String _path = widget.path;
  late String _name = widget.name;
  PdfDocument? _doc;
  Object? _error;
  int _version = 0; // bumps after every change so thumbnails redraw
  final Set<int> _selected = {}; // 0-based page indexes
  bool _selecting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  @override
  void dispose() {
    _doc?.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    try {
      final doc = await openPdfDocument(context, _path);
      if (!mounted) {
        doc.dispose();
        return;
      }
      final old = _doc;
      setState(() {
        _doc = doc;
        _error = null;
        _version++;
      });
      await old?.dispose();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  int get _count => _doc?.pages.length ?? 0;

  // ------------------------------------------------------------ page edits

  /// Writes [pages] (proxies of the open document and/or others) back to the
  /// file and reopens it.
  Future<void> _rewrite(List<PdfPage> pages, String label, {List<PdfDocument> extra = const []}) async {
    final bytes = await withProgress(context, label, () async {
      final out = await PdfDocument.createNew(sourceName: _name);
      try {
        out.pages = pages;
        return await out.encodePdf();
      } finally {
        await out.dispose();
        for (final d in extra) {
          await d.dispose();
        }
      }
    });
    if (bytes == null || !mounted) return;
    final old = _doc;
    setState(() => _doc = null);
    await old?.dispose();
    await File(_path).writeAsBytes(bytes, flush: true);
    await RecentStore.instance.add(_path, _name);
    _selected.clear();
    _selecting = false;
    await _open();
  }

  Future<Uint8List?> _pagesPdf(List<int> indexes) async {
    final doc = _doc!;
    return withProgress(context, 'Preparing pages…', () async {
      final out = await PdfDocument.createNew(sourceName: 'pages.pdf');
      try {
        out.pages = [for (final i in indexes) doc.pages[i]];
        return await out.encodePdf();
      } finally {
        await out.dispose();
      }
    });
  }

  List<int> get _sortedSelection => _selected.toList()..sort();

  Future<void> _rotateSelected() async {
    final doc = _doc!;
    final pages = [
      for (var i = 0; i < doc.pages.length; i++)
        _selected.contains(i) ? doc.pages[i].rotatedTo(doc.pages[i].rotation.rotateCW90) : doc.pages[i],
    ];
    await _rewrite(pages, 'Rotating…');
  }

  Future<void> _deleteSelected() async {
    final doc = _doc!;
    if (_selected.length >= doc.pages.length) {
      toast(context, 'A PDF needs at least one page');
      return;
    }
    final n = _selected.length;
    if (!await confirm(context, 'Delete $n page${n == 1 ? '' : 's'} from this PDF?', ok: 'Delete', title: 'Delete pages')) {
      return;
    }
    await _rewrite([for (var i = 0; i < doc.pages.length; i++) if (!_selected.contains(i)) doc.pages[i]], 'Deleting pages…');
  }

  Future<void> _shareSelected() async {
    final pages = _sortedSelection;
    final bytes = await _pagesPdf(pages);
    if (bytes == null || !mounted) return;
    final base = FileService.withoutExtension(_name);
    await FileService.shareBytes([(bytes, '${base}_pages ${pages.map((i) => i + 1).join(',')}.pdf')]);
  }

  Future<void> _extractSelected() async {
    final pages = _sortedSelection;
    final bytes = await _pagesPdf(pages);
    if (bytes == null || !mounted) return;
    final base = FileService.withoutExtension(_name);
    final r = await RecentStore.instance.addBytes(bytes, '${base}_pages ${pages.map((i) => i + 1).join(',')}.pdf');
    if (mounted) toast(context, 'Saved ${r.name} to Recent');
  }

  /// Scan more pages (camera or gallery) and add them at the end.
  Future<void> _addPages() async {
    final shots = await ScanService.scanDocuments(context);
    if (shots.isEmpty || !mounted) return;
    final doc = _doc!;
    final added = <PdfDocument>[];
    final ok = await withProgress(context, 'Adding ${shots.length} page${shots.length == 1 ? '' : 's'}…', () async {
      final width = doc.pages.isEmpty ? 595.0 : doc.pages.first.width;
      for (final shot in shots) {
        final img = await renderScanImage(ScanImage(shot, filter: ScanFilter.enhance), maxSide: 2000);
        final jpeg = await imageToJpeg(img, 88);
        final h = width * img.height / img.width;
        img.dispose();
        added.add(await PdfDocument.createFromJpegData(jpeg, width: width, height: h, sourceName: 'add_${added.length}'));
      }
      return true;
    });
    ScanService.deleteQuietly(shots);
    if (ok != true || !mounted) {
      for (final d in added) {
        await d.dispose();
      }
      return;
    }
    await _rewrite([...doc.pages, for (final d in added) d.pages.first], 'Saving…', extra: added);
  }

  // ------------------------------------------------------------ file actions

  Future<void> _rename() async {
    final current = FileService.withoutExtension(_name);
    final v = await askText(context, title: 'Rename', initial: current, hint: 'File name', okLabel: 'Rename');
    final name = v?.trim() ?? '';
    if (name.isEmpty || name == current || !mounted) return;
    final item = RecentStore.instance.items.where((e) => e.path == _path).firstOrNull ??
        RecentFile(path: _path, name: _name, openedAt: DateTime.now());
    try {
      final old = _doc;
      setState(() => _doc = null);
      await old?.dispose();
      final updated = await RecentStore.instance.rename(item, name);
      _path = updated.path;
      _name = updated.name;
      await _open();
    } catch (e) {
      if (mounted) toast(context, "Couldn't rename: $e");
      await _open();
    }
  }

  Future<void> _push(Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
    // tools may have changed nothing here, but the file could be edited in place
    if (mounted) await _open();
  }

  Future<void> _more() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (id, icon, label) in const [
                ('read', Icons.chrome_reader_mode_outlined, 'Open in reader'),
                ('rename', Icons.drive_file_rename_outline, 'Rename'),
                ('organize', Icons.dashboard_customize_outlined, 'Organize pages'),
                ('split', Icons.call_split, 'Split PDF'),
                ('compress', Icons.compress, 'Compress'),
                ('protect', Icons.lock_outline, 'Protect with password'),
                ('ocr', Icons.document_scanner_outlined, 'OCR (make text searchable)'),
                ('excel', Icons.table_chart_outlined, 'PDF to Excel'),
                ('jpg', Icons.image_outlined, 'PDF to JPG'),
                ('sign', Icons.draw_outlined, 'Sign'),
                ('delete', Icons.delete_outline, 'Delete document'),
              ])
                ListTile(leading: Icon(icon), title: Text(label), onTap: () => Navigator.pop(sheet, id)),
            ],
          ),
        ),
      ),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'read':
        await _push(ViewerPage(path: _path, name: _name));
      case 'rename':
        await _rename();
      case 'organize':
        await _push(OrganizePage(sources: [PickedFile(_path, _name)], title: 'Organize pages', outputName: _name));
      case 'split':
        await _push(SplitPage(path: _path, name: _name, extractMode: false));
      case 'compress':
        await _push(CompressPage(path: _path, name: _name));
      case 'protect':
        await _push(ProtectPage(path: _path, name: _name));
      case 'ocr':
        await _push(OcrPage(path: _path, name: _name));
      case 'excel':
        await _push(PdfToExcelPage(path: _path, name: _name));
      case 'jpg':
        await _push(PdfToImagesPage(path: _path, name: _name));
      case 'sign':
        await _push(PdfEditorPage(path: _path, name: _name, mode: EditorMode.sign));
      case 'delete':
        if (await confirm(context, '"$_name" will be deleted from this app.', ok: 'Delete', title: 'Delete document?')) {
          final item = RecentStore.instance.items.where((e) => e.path == _path).firstOrNull;
          final old = _doc;
          setState(() => _doc = null);
          await old?.dispose();
          if (item != null) await RecentStore.instance.remove(item);
          if (mounted) Navigator.of(context).pop();
        }
    }
  }

  // ------------------------------------------------------------ UI

  void _toggle(int i) => setState(() {
        if (!_selected.remove(i)) _selected.add(i);
        if (_selected.isEmpty) _selecting = false;
      });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final doc = _doc;
    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selecting) {
          setState(() {
            _selecting = false;
            _selected.clear();
          });
        }
      },
      child: Scaffold(
        appBar: _selecting ? _selectionBar() : _normalBar(scheme),
        bottomNavigationBar: doc == null ? null : (_selecting ? _selectionActions() : _actions()),
        body: _error != null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text("Couldn't open: $_error")))
            : doc == null
                ? const Center(child: CircularProgressIndicator())
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      mainAxisSpacing: 14,
                      crossAxisSpacing: 14,
                      childAspectRatio: .66,
                    ),
                    itemCount: _count,
                    itemBuilder: (context, i) => _tile(doc, i, scheme),
                  ),
      ),
    );
  }

  PreferredSizeWidget _normalBar(ColorScheme scheme) => AppBar(
        titleSpacing: 0,
        title: InkWell(
          onTap: _rename,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              FileService.withoutExtension(_name),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                decoration: TextDecoration.underline,
                decorationStyle: TextDecorationStyle.dashed,
                decorationColor: scheme.outline,
              ),
            ),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Select pages',
            icon: const Icon(Icons.check_box_outlined),
            onPressed: _count == 0 ? null : () => setState(() => _selecting = true),
          ),
          IconButton(
            tooltip: 'Read',
            icon: const Icon(Icons.chrome_reader_mode_outlined),
            onPressed: _count == 0 ? null : () => _push(ViewerPage(path: _path, name: _name)),
          ),
        ],
      );

  PreferredSizeWidget _selectionBar() => AppBar(
        leading: IconButton(
          tooltip: 'Done',
          icon: const Icon(Icons.close),
          onPressed: () => setState(() {
            _selecting = false;
            _selected.clear();
          }),
        ),
        title: Text(_selected.isEmpty ? 'Select pages' : '${_selected.length} selected'),
        actions: [
          TextButton(
            onPressed: () => setState(() {
              if (_selected.length == _count) {
                _selected.clear();
              } else {
                _selected.addAll(List.generate(_count, (i) => i));
              }
            }),
            child: Text(_selected.length == _count ? 'None' : 'All'),
          ),
        ],
      );

  Widget _tile(PdfDocument doc, int i, ColorScheme scheme) {
    final page = doc.pages[i];
    final picked = _selected.contains(i);
    return GestureDetector(
      onTap: () {
        if (_selecting) {
          _toggle(i);
        } else {
          _push(ViewerPage(path: _path, name: _name, initialPage: i + 1));
        }
      },
      onLongPress: () => setState(() {
        _selecting = true;
        _selected.add(i);
      }),
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: page.width / page.height,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border.all(color: picked ? scheme.primary : scheme.outlineVariant, width: picked ? 3 : 1),
                    boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 4, offset: Offset(0, 1))],
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      PdfPageView(key: ValueKey('$_version-$i'), document: doc, pageNumber: i + 1, maximumDpi: 60),
                      if (_selecting)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Icon(
                            picked ? Icons.check_circle : Icons.circle_outlined,
                            color: picked ? scheme.primary : scheme.outline,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text((i + 1).toString().padLeft(2, '0'), style: Theme.of(context).textTheme.titleMedium),
        ],
      ),
    );
  }

  Widget _bar(List<(IconData, String, VoidCallback?)> items) => SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainer,
            border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
          ),
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              for (final (icon, label, onTap) in items)
                Expanded(
                  child: InkWell(
                    onTap: onTap,
                    borderRadius: BorderRadius.circular(12),
                    child: Opacity(
                      opacity: onTap == null ? .4 : 1,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(icon, size: 26),
                            const SizedBox(height: 4),
                            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );

  Widget _actions() => _bar([
        (Icons.add_a_photo_outlined, 'Add', _addPages),
        (Icons.edit_document, 'Edit PDF', () => _push(PdfEditorPage(path: _path, name: _name))),
        (Icons.share_outlined, 'Share', () => FileService.shareFiles([(_path, _name)])),
        (Icons.description_outlined, 'To Word', () => _push(PdfToWordPage(path: _path, name: _name))),
        (Icons.more_vert, 'More', _more),
      ]);

  Widget _selectionActions() {
    final any = _selected.isNotEmpty;
    return _bar([
      (Icons.share_outlined, 'Share', any ? _shareSelected : null),
      (Icons.rotate_right, 'Rotate', any ? _rotateSelected : null),
      (Icons.file_copy_outlined, 'Extract', any ? _extractSelected : null),
      (Icons.delete_outline, 'Delete', any ? _deleteSelected : null),
    ]);
  }
}
