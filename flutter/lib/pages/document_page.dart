import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../ds/services/scan_effect_choice.dart';
import '../editor/edit_text_page.dart';
import 'reminders_page.dart';
import '../editor/pdf_editor_page.dart';
import '../editor/smart_erase_page.dart';
import '../scan/image_filters.dart';
import '../scan/scan_review_page.dart';
import '../scan/scan_service.dart';
import '../services/file_service.dart';
import '../services/pdf_open.dart';
import '../services/recent_store.dart';
import '../widgets/dialogs.dart';
import '../widgets/organize_dialogs.dart';
import '../widgets/share_sheet.dart';
import '../widgets/share_small.dart';
import 'compress_page.dart';
import 'doc_share_sheet.dart';
import 'organize_page.dart';
import 'protect_page.dart';
import 'split_page.dart';
import 'tools/export_page.dart';
import 'tools/fill_form_page.dart';
import 'tools/unlock_page.dart';
import 'tools/ocr_page.dart';
import 'tools/page_numbers_page.dart';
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

  /// Open document pages by file, so an editor's Save can return to the page.
  static final Map<String, ModalRoute<Object?>> _routes = {};
  static ModalRoute<Object?>? routeShowing(String path) => _routes[path];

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

  /// Arrange mode: drag pages into a new order; [_order] holds the original
  /// page indexes in their new positions.
  List<int>? _order;
  bool get _arranging => _order != null;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  ModalRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _register();
  }

  void _register() {
    final r = _route;
    if (r == null) return;
    DocumentPage._routes.removeWhere((_, v) => v == r);
    DocumentPage._routes[_path] = r;
  }

  @override
  void dispose() {
    final r = _route;
    DocumentPage._routes.removeWhere((_, v) => v == r);
    _doc?.dispose();
    _scroll.dispose();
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
    _order = null;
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

  /// Share: the whole-document sheet (apps row + "More Sharing Options"
  /// with PDF / Word / Images / Long Image, and Compress on some rows).
  Future<void> _share() async {
    final id = await showDocumentShareSheet(context, FileService.withoutExtension(_name));
    if (id == null || !mounted) return;
    switch (id) {
      case 'apps':
        final shown = await ShareSheet.show([_path], 'application/pdf');
        if (!shown) await FileService.shareFiles([(_path, _name)]);
      case 'more':
      case 'pdf':
        await FileService.shareFiles([(_path, _name)]);
      case 'word':
        await _push(PdfToWordPage(path: _path, name: _name));
      case 'images':
        await _push(PdfToImagesPage(path: _path, name: _name));
      case 'long':
        await _push(ExportPage(path: _path, name: _name, kind: ExportKind.longImage));
      case 'compress':
        await _push(CompressPage(path: _path, name: _name));
    }
  }

  /// Scan more pages (camera or gallery) and add them at the end.
  /// Add: camera → the scan review (filters, crop…) → ✓ adds the new pages
  /// at the end of this document (CamScanner's flow).
  Future<void> _addPages() async {
    final shots = await ScanService.scanDocuments(context);
    if (shots.isEmpty || !mounted) return;
    final chosen = ScanEffectChoice.take() ?? ScanFilter.enhance;
    final bytes = await Navigator.of(context).push<Uint8List>(MaterialPageRoute(
      builder: (_) => ScanReviewPage(images: shots, initialFilter: chosen, append: true),
    ));
    if (bytes == null || !mounted || _doc == null) return;
    final added = await PdfDocument.openData(bytes, sourceName: 'added.pdf');
    await _rewrite([..._doc!.pages, ...added.pages], 'Saving…', extra: [added]);
  }

  // ------------------------------------------------------------ arrange

  void _startArrange() => setState(() {
        _selecting = false;
        _selected.clear();
        _order = List.generate(_count, (i) => i);
      });

  bool get _orderChanged {
    final o = _order;
    if (o == null) return false;
    for (var i = 0; i < o.length; i++) {
      if (o[i] != i) return true;
    }
    return false;
  }

  Future<void> _finishArrange({required bool save}) async {
    final o = _order;
    if (o == null) return;
    if (!save || !_orderChanged) {
      setState(() => _order = null);
      return;
    }
    final doc = _doc!;
    await _rewrite([for (final i in o) doc.pages[i]], 'Saving page order…');
  }

  void _movePage(int from, int to) => setState(() {
        final o = _order!;
        final v = o.removeAt(from);
        o.insert(to.clamp(0, o.length), v);
      });

  /// Scrolls the grid while a page is dragged near its top or bottom edge.
  void _autoScroll(Offset global) {
    if (!_scroll.hasClients) return;
    final h = MediaQuery.of(context).size.height;
    const zone = 110.0;
    double delta = 0;
    if (global.dy < zone + kToolbarHeight) delta = -18;
    if (global.dy > h - zone - 80) delta = 18;
    if (delta == 0) return;
    final pos = _scroll.position;
    _scroll.jumpTo((pos.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent));
  }

  Future<void> _moveToFolder() async {
    final item = RecentStore.instance.byPath(_path);
    final c = await pickFolder(context, current: item?.folder);
    if (c == null || !mounted) return;
    if (item == null) await RecentStore.instance.add(_path, _name);
    await RecentStore.instance.setFolder([_path], c.folder);
    if (mounted) toast(context, c.folder == null ? 'Removed from folder' : 'Moved to ${c.folder}');
  }

  Future<void> _editTags() async {
    final item = RecentStore.instance.byPath(_path);
    final t = await editTags(context, item?.tags ?? const []);
    if (t == null || !mounted) return;
    if (item == null) await RecentStore.instance.add(_path, _name);
    await RecentStore.instance.setTags(_path, t);
    if (mounted) toast(context, t.isEmpty ? 'Tags removed' : 'Tags: ${t.join(', ')}');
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
      _register();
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
                ('arrange', Icons.swap_vert, 'Arrange pages (drag)'),
                ('folder', Icons.drive_file_move_outline, 'Move to folder'),
                ('tags', Icons.sell_outlined, 'Tags'),
                ('organize', Icons.dashboard_customize_outlined, 'Organize pages'),
                ('split', Icons.call_split, 'Split PDF'),
                ('compress', Icons.compress, 'Compress'),
                ('protect', Icons.lock_outline, 'Protect with password'),
                ('unlock', Icons.lock_open, 'Remove password'),
                ('ocr', Icons.document_scanner_outlined, 'OCR (make text searchable)'),
                ('excel', Icons.table_chart_outlined, 'PDF to Excel'),
                ('jpg', Icons.image_outlined, 'PDF to JPG'),
                ('long', Icons.view_day_outlined, 'Long image (all pages in one JPG)'),
                ('pptx', Icons.slideshow_outlined, 'PDF to PowerPoint'),
                ('small', Icons.compress, 'Share small copy (email / upload)'),
                ('edittext', Icons.text_snippet_outlined, 'Edit Text'),
                ('erase', Icons.auto_fix_high_outlined, 'Smart Erase'),
                ('sign', Icons.draw_outlined, 'Sign'),
                ('stamp', Icons.approval_outlined, 'Stamp (Approved, Paid…)'),
                ('fill', Icons.edit_note, 'Fill form'),
                ('expiry', Icons.event_outlined, 'Expiry reminder'),
                ('numbers', Icons.format_list_numbered, 'Page numbers'),
                ('watermark', Icons.branding_watermark_outlined, 'Watermark'),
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
      case 'arrange':
        _startArrange();
      case 'folder':
        await _moveToFolder();
      case 'tags':
        await _editTags();
      case 'organize':
        await _push(OrganizePage(sources: [PickedFile(_path, _name)], title: 'Organize pages', outputName: _name));
      case 'split':
        await _push(SplitPage(path: _path, name: _name, extractMode: false));
      case 'compress':
        await _push(CompressPage(path: _path, name: _name));
      case 'protect':
        await _push(ProtectPage(path: _path, name: _name));
      case 'unlock':
        await _push(UnlockPage(path: _path, name: _name));
      case 'ocr':
        await _push(OcrPage(path: _path, name: _name));
      case 'excel':
        await _push(PdfToExcelPage(path: _path, name: _name));
      case 'jpg':
        await _push(PdfToImagesPage(path: _path, name: _name));
      case 'long':
        await _push(ExportPage(path: _path, name: _name, kind: ExportKind.longImage));
      case 'pptx':
        await _push(ExportPage(path: _path, name: _name, kind: ExportKind.pptx));
      case 'small':
        await shareSmallCopy(context, _path, _name);
      case 'edittext':
        await _push(EditTextPage(path: _path, name: _name));
      case 'erase':
        await _push(SmartErasePage(path: _path, name: _name));
      case 'sign':
        await _push(PdfEditorPage(path: _path, name: _name, mode: EditorMode.sign));
      case 'stamp':
        await _push(PdfEditorPage(path: _path, name: _name, mode: EditorMode.stamp));
      case 'fill':
        await _push(FillFormPage(path: _path, name: _name));
      case 'expiry':
        await editExpiryReminder(context, _path, _name);
      case 'numbers':
        await _push(PageNumbersPage(path: _path, name: _name));
      case 'watermark':
        await _push(PageNumbersPage(path: _path, name: _name, watermarkFirst: true));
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
      canPop: !_selecting && !_arranging,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_arranging) {
          if (!_orderChanged ||
              await confirm(context, 'Discard the new page order?', ok: 'Discard', title: 'Arrange pages')) {
            if (mounted) setState(() => _order = null);
          }
          return;
        }
        if (_selecting) {
          setState(() {
            _selecting = false;
            _selected.clear();
          });
        }
      },
      child: Scaffold(
        appBar: _arranging ? _arrangeBar() : (_selecting ? _selectionBar() : _normalBar(scheme)),
        bottomNavigationBar: doc == null || _arranging ? null : (_selecting ? _selectionActions() : _actions()),
        body: _error != null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text("Couldn't open: $_error")))
            : doc == null
                ? const Center(child: CircularProgressIndicator())
                : GridView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      mainAxisSpacing: 14,
                      crossAxisSpacing: 14,
                      childAspectRatio: .66,
                    ),
                    itemCount: _count + (_arranging || _selecting ? 0 : 1),
                    itemBuilder: (context, i) => i >= _count
                        ? _addTile(scheme)
                        : (_arranging ? _arrangeTile(doc, i, scheme) : _tile(doc, i, scheme)),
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
            tooltip: 'Arrange pages',
            icon: const Icon(Icons.swap_vert),
            onPressed: _count < 2 ? null : _startArrange,
          ),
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

  PreferredSizeWidget _arrangeBar() => AppBar(
        leading: IconButton(
          tooltip: 'Cancel',
          icon: const Icon(Icons.close),
          onPressed: () => _finishArrange(save: false),
        ),
        title: const Text('Drag pages to reorder'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              onPressed: () => _finishArrange(save: true),
              child: const Text('Done'),
            ),
          ),
        ],
      );

  Widget _thumb(PdfDocument doc, int page, ColorScheme scheme, {bool highlight = false}) {
    final p = doc.pages[page];
    return AspectRatio(
      aspectRatio: p.width / p.height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: highlight ? scheme.primary : scheme.outlineVariant, width: highlight ? 3 : 1),
          boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 4, offset: Offset(0, 1))],
        ),
        child: PdfPageView(key: ValueKey('$_version-$page'), document: doc, pageNumber: page + 1, maximumDpi: 60),
      ),
    );
  }

  /// Tile in arrange mode: long-press (briefly) and drag onto another page's
  /// place. Shows the new position and, when moved, the old page number.
  Widget _arrangeTile(PdfDocument doc, int pos, ColorScheme scheme) {
    final page = _order![pos];
    return DragTarget<int>(
      onWillAcceptWithDetails: (d) => d.data != pos,
      onAcceptWithDetails: (d) => _movePage(d.data, pos),
      builder: (context, candidates, _) {
        final over = candidates.isNotEmpty;
        final tile = Column(
          children: [
            Expanded(child: Center(child: _thumb(doc, page, scheme, highlight: over))),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.drag_indicator, size: 18, color: scheme.outline),
                Text((pos + 1).toString().padLeft(2, '0'), style: Theme.of(context).textTheme.titleMedium),
                if (page != pos)
                  Text('  (was ${page + 1})', style: TextStyle(fontSize: 12, color: scheme.outline)),
              ],
            ),
          ],
        );
        return LayoutBuilder(
          builder: (context, box) => LongPressDraggable<int>(
            data: pos,
            delay: const Duration(milliseconds: 150),
            onDragUpdate: (d) => _autoScroll(d.globalPosition),
            feedback: SizedBox(
              width: box.maxWidth * .9,
              height: box.maxHeight * .8,
              child: Material(
                color: Colors.transparent,
                elevation: 8,
                child: Center(child: _thumb(doc, page, scheme, highlight: true)),
              ),
            ),
            childWhenDragging: Opacity(opacity: .25, child: tile),
            child: tile,
          ),
        );
      },
    );
  }

  /// Last grid cell: scan more pages into this document.
  Widget _addTile(ColorScheme scheme) => Column(children: [
        Expanded(
          child: Material(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _addPages,
              child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.add_a_photo_outlined, size: 36, color: scheme.onSurfaceVariant),
                  const SizedBox(height: 8),
                  Text('Add Pages', style: TextStyle(color: scheme.onSurfaceVariant)),
                ]),
              ),
            ),
          ),
        ),
        const SizedBox(height: 22),
      ]);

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
        (Icons.edit_document, 'Edit', () => _push(PdfEditorPage(path: _path, name: _name))),
        (Icons.share_outlined, 'Share', _share),
        (Icons.description_outlined, 'To Word', () => _push(PdfToWordPage(path: _path, name: _name))),
        (Icons.draw_outlined, 'Sign', () => _push(PdfEditorPage(path: _path, name: _name, mode: EditorMode.sign))),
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
