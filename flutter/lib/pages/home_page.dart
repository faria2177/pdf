import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../ds/services/scan_effect_choice.dart';
import '../services/app_lock.dart';
import '../services/file_service.dart';
import '../services/intent_service.dart';
import '../services/recent_store.dart';
import '../widgets/dialogs.dart';
import '../widgets/laser_convert.dart';
import '../widgets/organize_dialogs.dart';
import '../widgets/share_small.dart';

import '../editor/crop_pdf_page.dart';
import '../editor/edit_text_page.dart';
import '../editor/pdf_editor_page.dart';
import '../editor/smart_erase_page.dart';
import '../scan/id_card_page.dart';
import '../scan/image_filters.dart';
import '../scan/scan_review_page.dart';
import '../scan/scan_service.dart';
import '../services/folder_lock.dart';
import '../services/update_service.dart';
import 'reminders_page.dart';
import 'update_page.dart';
import 'wifi_transfer_page.dart';
import 'compress_page.dart';
import 'home_widgets.dart';
import 'tool_source_page.dart';
import '../widgets/result_actions.dart' show formatBytes;
import 'image_viewer_page.dart';
import 'tools/extract_text_page.dart';
import 'tools/export_page.dart';
import 'tools/fill_form_page.dart';
import 'tools/unlock_page.dart';
import 'tools/page_numbers_page.dart';
import 'tools/ocr_page.dart';
import 'tools/pdf_to_excel_page.dart';
import 'tools/pdf_to_images_page.dart';
import 'tools/pdf_to_word_page.dart';
import 'tools/resize_image_page.dart';
import 'organize_page.dart';
import 'settings_page.dart';
import 'protect_page.dart';
import 'redact_page.dart';
import 'split_page.dart';
import 'document_page.dart';
import 'search_page.dart';
import 'viewer_page.dart';

/// Opens [path] in the viewer. Files from outside the app's library are copied in first
/// so they can be reopened later from "Recent".
Future<void> openPdfInViewer(BuildContext context, String path, {String? name}) async {
  final displayName = name ?? FileService.displayName(path);
  var libPath = path;
  if (!path.contains('/library/')) {
    try {
      libPath = await FileService.importPath(path, displayName);
    } catch (e) {
      if (context.mounted) toast(context, "Couldn't open: $e");
      return;
    }
  }
  await RecentStore.instance.add(libPath, displayName);
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ViewerPage(path: libPath, name: displayName)));
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  /// Paths of Recent entries picked in multi-select mode.
  final Set<String> _selected = {};
  bool get _selecting => _selected.isNotEmpty;

  /// Recent filter: one folder or one tag (both null = all documents).
  String? _folder;
  String? _tag;

  List<RecentFile> get _visible => [
        for (final r in FolderLock.instance.visible(RecentStore.instance.items))
          if ((_folder == null || r.folder == _folder) && (_tag == null || r.tags.contains(_tag))) r
      ];

  /// Opens a folder; a locked one asks for its PIN first.
  Future<void> _selectFolder(String f) async {
    final lock = FolderLock.instance;
    if (lock.isLocked(f) && !lock.isOpen(f)) {
      final pin = await askPin(context, title: 'Open "$f"', message: 'This folder is locked.', okLabel: 'Open');
      if (pin == null || !mounted) return;
      if (!lock.open(f, pin)) {
        toast(context, 'Wrong PIN');
        return;
      }
    }
    setState(() {
      _folder = f;
      _tag = null;
    });
  }

  Future<void> _lockFolder(String folder) async {
    final lock = FolderLock.instance;
    if (lock.isLocked(folder)) {
      final pin = await askPin(context, title: 'Remove lock', message: 'Enter the PIN of "$folder".', okLabel: 'Remove');
      if (pin == null || !mounted) return;
      if (!lock.check(folder, pin)) {
        toast(context, 'Wrong PIN');
        return;
      }
      await lock.removeLock(folder);
      if (mounted) toast(context, '"$folder" is no longer locked');
      return;
    }
    final a = await askPin(context,
        title: 'Lock "$folder"',
        message: 'Choose a PIN (4–8 digits) for this folder. Its documents are hidden everywhere until you open it with this PIN.',
        okLabel: 'Next');
    if (a == null || !mounted) return;
    final b = await askPin(context, title: 'Confirm PIN', okLabel: 'Lock');
    if (b == null || !mounted) return;
    if (a != b) {
      toast(context, "PINs don't match");
      return;
    }
    await lock.lock(folder, a);
    if (mounted) toast(context, '"$folder" locked');
  }

  Future<void> _moveSelected() async {
    final items = _selectedItems;
    if (items.isEmpty) return;
    final common = items.every((r) => r.folder == items.first.folder) ? items.first.folder : null;
    final c = await pickFolder(context, current: common,
        title: 'Move ${items.length} file${items.length == 1 ? '' : 's'} to');
    if (c == null || !mounted) return;
    await RecentStore.instance.setFolder(items.map((r) => r.path), c.folder);
    if (!mounted) return;
    setState(_selected.clear);
    toast(context, c.folder == null ? 'Removed from folder' : 'Moved to ${c.folder}');
  }

  Future<void> _moveOne(RecentFile r) async {
    final c = await pickFolder(context, current: r.folder);
    if (c == null || !mounted) return;
    await RecentStore.instance.setFolder([r.path], c.folder);
    if (mounted) toast(context, c.folder == null ? 'Removed from folder' : 'Moved to ${c.folder}');
  }

  Future<void> _tagOne(RecentFile r) async {
    final t = await editTags(context, r.tags);
    if (t == null || !mounted) return;
    await RecentStore.instance.setTags(r.path, t);
  }

  Future<void> _newFolder() async {
    final name = (await askText(context, title: 'New folder', hint: 'Folder name', okLabel: 'Create'))?.trim();
    if (name == null || name.isEmpty || !mounted) return;
    await RecentStore.instance.createFolder(name);
    if (!mounted) return;
    setState(() {
      _folder = name;
      _tag = null;
    });
  }

  void _folderActions(String folder) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(folder, style: Theme.of(sheet).textTheme.titleMedium),
            ),
            ListTile(
              leading: Icon(FolderLock.instance.isLocked(folder) ? Icons.lock_open : Icons.lock_outline),
              title: Text(FolderLock.instance.isLocked(folder) ? 'Remove PIN lock' : 'Lock with PIN'),
              subtitle: FolderLock.instance.isLocked(folder) ? null : const Text('Hide its documents behind a PIN of their own'),
              onTap: () {
                Navigator.pop(sheet);
                _lockFolder(folder);
              },
            ),
            if (FolderLock.instance.isLocked(folder) && FolderLock.instance.isOpen(folder))
              ListTile(
                leading: const Icon(Icons.lock),
                title: const Text('Close folder now'),
                onTap: () {
                  Navigator.pop(sheet);
                  FolderLock.instance.close(folder);
                  if (_folder == folder) setState(() => _folder = null);
                },
              ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('Rename folder'),
              onTap: () async {
                Navigator.pop(sheet);
                final v = (await askText(context, title: 'Rename folder', initial: folder, okLabel: 'Rename'))?.trim();
                if (v == null || v.isEmpty || v == folder) return;
                await RecentStore.instance.renameFolder(folder, v);
                await FolderLock.instance.renamed(folder, v);
                if (mounted && _folder == folder) setState(() => _folder = v);
              },
            ),
            ListTile(
              leading: Icon(Icons.folder_delete_outlined, color: Theme.of(sheet).colorScheme.error),
              title: Text('Delete folder', style: TextStyle(color: Theme.of(sheet).colorScheme.error)),
              subtitle: const Text('Documents inside are kept'),
              onTap: () async {
                Navigator.pop(sheet);
                if (!await confirm(context, 'Delete the folder "$folder"? The documents in it stay in Recent.',
                    ok: 'Delete', title: 'Delete folder?')) {
                  return;
                }
                await RecentStore.instance.deleteFolder(folder);
                await FolderLock.instance.removeLock(folder);
                if (mounted && _folder == folder) setState(() => _folder = null);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _toggle(RecentFile r) => setState(() {
        if (!_selected.remove(r.path)) _selected.add(r.path);
      });

  List<RecentFile> get _selectedItems =>
      [for (final r in RecentStore.instance.items) if (_selected.contains(r.path)) r];

  Future<void> _shareSelected() async {
    final items = [for (final r in _selectedItems) if (File(r.path).existsSync()) r];
    if (items.isEmpty) return;
    try {
      await FileService.shareFiles([for (final r in items) (r.path, r.name)]);
      if (mounted) setState(_selected.clear);
    } catch (e) {
      if (mounted) toast(context, "Couldn't share: $e");
    }
  }

  Future<void> _deleteSelected() async {
    final items = _selectedItems;
    if (items.isEmpty) return;
    final ok = await confirm(
      context,
      '${items.length} file${items.length == 1 ? '' : 's'} will be deleted from this app. '
      'Original files you opened elsewhere are not touched.',
      ok: 'Delete',
      title: 'Delete files?',
    );
    if (!ok) return;
    for (final r in items) {
      await RecentStore.instance.remove(r);
    }
    if (mounted) {
      setState(_selected.clear);
      toast(context, 'Deleted ${items.length} file${items.length == 1 ? '' : 's'}');
    }
  }

  @override
  void initState() {
    super.initState();
    RecentStore.instance.addListener(_changed);
    FolderLock.instance.addListener(_lockChanged);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final pending = IntentService.instance.takePending();
      if (pending != null && mounted) openPdfInViewer(context, pending);
      _shortcut();
      _checkUpdate();
    });
    IntentService.instance.shortcut.addListener(_shortcut);
  }

  /// Launcher shortcuts: long-press the app icon → Scan / ID card / Open PDF / Search.
  void _shortcut() {
    if (!mounted || IntentService.instance.shortcut.value == null) return;
    final a = IntentService.instance.takeShortcut();
    Navigator.of(context).popUntil((r) => r.isFirst);
    switch (a) {
      case 'scan':
        _scan();
      case 'idcard':
        _idCard();
      case 'open':
        _open();
      case 'search':
        Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SearchPage()));
      case 'update': // tapped the "new version" notification
        _openUpdate();
      case 'reminders': // tapped an expiry notification
        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RemindersPage()));
    }
  }

  /// Back from the background: look for a new version again (the app often
  /// stays open for days, so "on start" alone was not enough).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkUpdate();
  }

  bool _updateBusy = false;

  /// New version on GitHub: offered when the app opens or comes back, again
  /// a day later if it is still not installed.
  Future<void> _checkUpdate() async {
    if (_updateBusy) return;
    _updateBusy = true;
    try {
      await UpdateService.instance.askNotificationPermission();
      final r = await UpdateService.instance.startupCheck();
      if (r == null) return;
      // Wait until the box can really be seen: not under the app lock, not
      // behind another page (a PDF opened from another app, a tool...).
      for (var i = 0; i < 400; i++) {
        if (!mounted) return;
        final free = ModalRoute.of(context)?.isCurrent == true && !AppLock.instance.locked;
        if (free) break;
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }
      if (!mounted || ModalRoute.of(context)?.isCurrent != true || AppLock.instance.locked) return;
      await showUpdateSheet(context, r);
    } finally {
      _updateBusy = false;
    }
  }

  Future<void> _openUpdate() async {
    var r = UpdateService.instance.available.value;
    try {
      r ??= await UpdateService.instance.check();
    } catch (_) {}
    if (!mounted) return;
    if (r != null) {
      await showUpdateSheet(context, r);
    } else {
      toast(context, "You're on the latest version");
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    RecentStore.instance.removeListener(_changed);
    FolderLock.instance.removeListener(_lockChanged);
    IntentService.instance.shortcut.removeListener(_shortcut);
    super.dispose();
  }

  void _lockChanged() {
    if (!mounted) return;
    setState(() {
      final f = _folder;
      if (f != null && FolderLock.instance.isLocked(f) && !FolderLock.instance.isOpen(f)) _folder = null;
    });
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _open() async {
    final f = await FileService.pickPdf();
    if (f == null || !mounted) return;
    await RecentStore.instance.add(f.path, f.name);
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ViewerPage(path: f.path, name: f.name)));
  }

  Future<void> _images() async {
    final files = await FileService.pickImages();
    if (files.isEmpty || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => OrganizePage(sources: files, title: 'Images to PDF', outputName: 'Images.pdf'),
    ));
  }

  /// Picks a PDF, then opens [builder]'s page for it.
  Future<void> _pickThen(Widget Function(String path, String name) builder) async {
    final f = await FileService.pickPdf();
    if (f == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => builder(f.path, f.name)));
  }

  Future<void> _scan() async {
    final images = await ScanService.scanDocuments(context);
    if (images.isEmpty || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ScanReviewPage(images: images, initialFilter: ScanEffectChoice.take() ?? ScanFilter.enhance),
    ));
  }

  Future<void> _idCard() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const IdCardPage()));
  }

  // ------------------------------------------------------------------ tabs

  /// 0 Home · 1 Files · 2 Tools · 3 Settings
  int _tab = 0;

  /// Files tab: grid or list, and the order.
  bool _grid = false;
  String _sort = 'date';

  /// Size of everything in the library (Files tab header).
  Future<(int, int)>? _usage;

  Future<(int, int)> _measure() async {
    var bytes = 0, n = 0;
    for (final r in RecentStore.instance.items) {
      try {
        bytes += File(r.path).lengthSync();
        n++;
      } catch (_) {}
    }
    return (bytes, n);
  }

  void _goTab(int i) => setState(() {
        _tab = i;
        if (i == 1) _usage = _measure();
      });

  Future<void> _resizeImages() async {
    final files = await FileService.pickImages();
    if (files.isEmpty || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ResizeImagePage(files: files)));
  }

  void _push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  /// Opens a tool through its start page (Scan / Gallery / Device / this app).
  void _source(IconData icon, String title, String description,
          Future<void> Function(BuildContext, List<PickedFile>) open, {bool multi = false}) =>
      _push(ToolSourcePage(
          spec: ToolSpec(title: title, description: description, icon: icon, open: open, multi: multi)));

  /// Runs the Tools tab entry called [title].
  void _toolNamed(String title) {
    for (final sec in _toolSections()) {
      for (final t in sec.tools) {
        if (t.title == title) return t.onTap();
      }
    }
  }

  Future<void> _pushIn(BuildContext ctx, Widget page) =>
      Navigator.of(ctx).push(MaterialPageRoute<void>(builder: (_) => page));

  /// Every tool of the app, grouped like the Tools tab shows them.
  List<ToolSection> _toolSections() {
    void go(Widget Function(String, String) page) => _pickThen(page);
    return [
      ToolSection('Scan', [
        HomeTool(Icons.document_scanner_outlined, 'Smart Scan', _scan),
        HomeTool(Icons.badge_outlined, 'ID Cards', _idCard, tone: 1),
        HomeTool(Icons.text_fields, 'Extract Text', () => _source(Icons.text_fields, 'Extract Text', 'Pull every word out of a document as editable, copyable text.', (ctx, f) => _pushIn(ctx, ExtractTextPage(path: f.first.path, name: f.first.name)))),
        HomeTool(Icons.find_in_page_outlined, 'OCR PDF', () => _source(Icons.find_in_page_outlined, 'OCR PDF', 'Make a scanned PDF searchable — recognise its text and keep it on the page.', (ctx, f) => _pushIn(ctx, OcrPage(path: f.first.path, name: f.first.name))), tone: 1),
      ]),
      ToolSection('Import', [
        HomeTool(Icons.image_outlined, 'Import Images', _images),
        HomeTool(Icons.drive_folder_upload_outlined, 'Import Files', _open, tone: 1),
        HomeTool(Icons.wifi_tethering, 'Wi-Fi Transfer', () => _push(const WifiTransferPage()), tone: 2),
      ]),
      ToolSection('Convert', [
        HomeTool(Icons.description_outlined, 'To Word', () => _source(Icons.description_outlined, 'To Word', 'Convert PDF to an editable Word document, keeping the layout as close as possible.', (ctx, f) => _pushIn(ctx, PdfToWordPage(path: f.first.path, name: f.first.name)))),
        HomeTool(Icons.table_chart_outlined, 'To Excel', () => _source(Icons.table_chart_outlined, 'To Excel', 'Turn tables in a PDF into an Excel sheet you can sort and calculate with.', (ctx, f) async {
          // the laser "scan" of the chosen file first, then the options
          if (await playLaserIntro(ctx, path: f.first.path, name: f.first.name) && ctx.mounted) {
            await _pushIn(ctx, PdfToExcelPage(path: f.first.path, name: f.first.name));
          }
        }), tone: 1),
        HomeTool(Icons.slideshow_outlined, 'To PPT', () => _source(Icons.slideshow_outlined, 'To PPT', 'Turn every page into a PowerPoint slide.', (ctx, f) => _pushIn(ctx, ExportPage(path: f.first.path, name: f.first.name, kind: ExportKind.pptx))),
            tone: 2),
        HomeTool(Icons.photo_library_outlined, 'PDF to Images', () => _source(Icons.photo_library_outlined, 'PDF to Images', 'Save each page as a high-quality picture.', (ctx, f) => _pushIn(ctx, PdfToImagesPage(path: f.first.path, name: f.first.name)))),
        HomeTool(Icons.view_day_outlined, 'PDF to Long',
            () => go((p, n) => ExportPage(path: p, name: n, kind: ExportKind.longImage)),
            tone: 1),
        HomeTool(Icons.collections_outlined, 'Images to PDF', _images, tone: 2),
      ]),
      ToolSection('Edit', [
        HomeTool(Icons.draw_outlined, 'Sign', () => _source(Icons.draw_outlined, 'Sign', 'Add your signature — draw it, type it or take it from a photo.', (ctx, f) => _pushIn(ctx, PdfEditorPage(path: f.first.path, name: f.first.name, mode: EditorMode.sign)))),
        HomeTool(Icons.edit_document, 'Edit PDF', () => _source(Icons.edit_document, 'Edit PDF', 'Add text, pictures, shapes and highlights anywhere on the page.', (ctx, f) => _pushIn(ctx, PdfEditorPage(path: f.first.path, name: f.first.name))), tone: 1),
        HomeTool(Icons.text_snippet_outlined, 'Edit Text', () => _source(Icons.text_snippet_outlined, 'Edit Text', 'Change words in a document while keeping the original font look.', (ctx, f) => _pushIn(ctx, EditTextPage(path: f.first.path, name: f.first.name))), tone: 2),
        HomeTool(Icons.auto_fix_high_outlined, 'Smart Erase', () => _source(Icons.auto_fix_high_outlined, 'Smart Erase', 'Wipe out text, marks or stains — AI fills the background.', (ctx, f) => _pushIn(ctx, SmartErasePage(path: f.first.path, name: f.first.name)))),
        HomeTool(Icons.crop, 'Crop', () => _source(Icons.crop, 'Crop', 'Trim the edges of pages to keep only what you need.', (ctx, f) => _pushIn(ctx, CropPdfPage(path: f.first.path, name: f.first.name))), tone: 1),
        HomeTool(Icons.branding_watermark_outlined, 'Add Watermark',
            () => _source(Icons.branding_watermark_outlined, 'Add Watermark', 'Put your own text mark across every page.', (ctx, f) => _pushIn(ctx, PageNumbersPage(path: f.first.path, name: f.first.name, watermarkFirst: true))),
            tone: 2),
        HomeTool(Icons.approval_outlined, 'Stamp', () => _source(Icons.approval_outlined, 'Stamp', 'Place an approved, paid, draft or custom stamp on pages.', (ctx, f) => _pushIn(ctx, PdfEditorPage(path: f.first.path, name: f.first.name, mode: EditorMode.stamp)))),
        HomeTool(Icons.format_list_numbered, 'Page Numbers', () => _source(Icons.format_list_numbered, 'Page Numbers', 'Number every page in the style and position you like.', (ctx, f) => _pushIn(ctx, PageNumbersPage(path: f.first.path, name: f.first.name))), tone: 1),
        HomeTool(Icons.edit_note, 'Fill Form', () => go((p, n) => FillFormPage(path: p, name: n)), tone: 2),
        HomeTool(Icons.format_color_fill, 'Redact', () => _source(Icons.format_color_fill, 'Redact', 'Black out private information for good.', (ctx, f) => _pushIn(ctx, RedactPage(path: f.first.path, name: f.first.name)))),
        HomeTool(Icons.merge_type, 'Merge Files', () => _source(Icons.merge_type, 'Merge Files', 'Combine several PDFs and pictures into one document.', (ctx, f) => _pushIn(ctx, OrganizePage(sources: f, title: 'Combine files', outputName: 'Combined.pdf')), multi: true), tone: 1),
        HomeTool(Icons.call_split, 'Split PDF', () => _source(Icons.call_split, 'Split PDF', 'Break a document into several smaller PDFs.', (ctx, f) => _pushIn(ctx, SplitPage(path: f.first.path, name: f.first.name, extractMode: false))), tone: 2),
        HomeTool(Icons.content_cut, 'Extract PDF Pages', () => _source(Icons.content_cut, 'Extract PDF Pages', 'Pick pages and save them as a new PDF.', (ctx, f) => _pushIn(ctx, SplitPage(path: f.first.path, name: f.first.name, extractMode: true)))),
        HomeTool(Icons.swap_vert, 'Reorder Pages', () => _source(Icons.swap_vert, 'Reorder Pages', 'Drag pages into a new order, rotate or remove them.', (ctx, f) => _pushIn(ctx, OrganizePage(sources: [f.first], title: 'Organize pages', outputName: f.first.name))), tone: 1),
        HomeTool(Icons.lock_outline, 'Lock', () => _source(Icons.lock_outline, 'Lock', 'Protect a PDF with a password.', (ctx, f) => _pushIn(ctx, ProtectPage(path: f.first.path, name: f.first.name))), tone: 2),
        HomeTool(Icons.lock_open, 'Unlock', () => _source(Icons.lock_open, 'Unlock', 'Remove the password from a PDF you can open.', (ctx, f) => _pushIn(ctx, UnlockPage(path: f.first.path, name: f.first.name)))),
        HomeTool(Icons.compress, 'Compress', () => _source(Icons.compress, 'Compress', 'Make a PDF smaller so it is easier to share.', (ctx, f) => _pushIn(ctx, CompressPage(path: f.first.path, name: f.first.name))), tone: 1),
      ]),
      ToolSection('Utilities', [
        HomeTool(Icons.photo_size_select_large, 'Resize Image', _resizeImages),
        HomeTool(Icons.manage_search, 'Search Documents', () => _push(const SearchPage()), tone: 1),
        HomeTool(Icons.event_outlined, 'Expiry Reminders', () => _push(const RemindersPage()), tone: 2),
        HomeTool(Icons.picture_as_pdf_outlined, 'Open PDF', _open),
        HomeTool(Icons.backup_outlined, 'Backup', () => _goTab(3), tone: 1),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final store = RecentStore.instance;
    if (_folder != null && !store.folders.contains(_folder)) _folder = null;
    if (_tag != null && !store.tags.contains(_tag)) _tag = null;
    _selected.removeWhere((path) => !store.items.any((r) => r.path == path));
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_selecting) {
          setState(_selected.clear);
          return;
        }
        if (_tab == 1 && (_folder != null || _tag != null)) {
          setState(() => _folder = _tag = null);
          return;
        }
        if (_tab != 0) {
          _goTab(0);
          return;
        }
        final exit = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            icon: const Icon(Icons.exit_to_app),
            title: const Text('Exit CamStudio?'),
            content: const Text('Your files stay in the app.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Exit')),
            ],
          ),
        );
        if (exit == true) await SystemNavigator.pop();
      },
      child: Scaffold(
        body: IndexedStack(
          index: _tab,
          children: [
            _homeTab(scheme),
            _filesTab(scheme),
            ToolsTab(sections: _toolSections(), onWhatsNew: () => _push(const ReleaseNotesPage())),
            const SettingsPage(),
          ],
        ),
        floatingActionButton: _tab <= 1 && !_selecting ? _scanButtons(scheme) : null,
        bottomNavigationBar: _selecting ? _selectionBar(scheme) : _navBar(scheme),
      ),
    );
  }

  Widget _navBar(ColorScheme scheme) => NavigationBar(
        height: 68,
        selectedIndex: _tab,
        onDestinationSelected: _goTab,
        destinations: [
          const NavigationDestination(icon: Icon(Icons.home_outlined, size: 21), selectedIcon: Icon(Icons.home, size: 21), label: 'Home'),
          const NavigationDestination(icon: Icon(Icons.description_outlined, size: 21), selectedIcon: Icon(Icons.description, size: 21), label: 'Files'),
          const NavigationDestination(icon: Icon(Icons.grid_view_outlined, size: 21), selectedIcon: Icon(Icons.grid_view_rounded, size: 21), label: 'Tools'),
          NavigationDestination(
            icon: ValueListenableBuilder<AppRelease?>(
              valueListenable: UpdateService.instance.available,
              builder: (_, r, _) => Badge(isLabelVisible: r != null, child: const Icon(Icons.settings_outlined, size: 21)),
            ),
            selectedIcon: const Icon(Icons.settings, size: 21),
            label: 'Setting',
          ),
        ],
      );

  Widget _selectionBar(ColorScheme scheme) {
    final all = _visible;
    Widget act(IconData i, String label, VoidCallback onTap) => Expanded(
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(i),
                const SizedBox(height: 4),
                Text(label, style: const TextStyle(fontSize: 12)),
              ]),
            ),
          ),
        );
    return Material(
      color: scheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
            child: Row(children: [
              Expanded(child: Text('${_selected.length} selected', style: const TextStyle(fontWeight: FontWeight.w600))),
              TextButton(
                onPressed: () => setState(() {
                  if (_selected.length == all.length) {
                    _selected.clear();
                  } else {
                    _selected.addAll(all.map((r) => r.path));
                  }
                }),
                child: Text(_selected.length == all.length ? 'Select none' : 'Select all'),
              ),
            ]),
          ),
          Row(children: [
            act(Icons.share_outlined, 'Share', _shareSelected),
            act(Icons.drive_file_move_outline, 'Move', _moveSelected),
            act(Icons.delete_outline, 'Delete', _deleteSelected),
            act(Icons.close, 'Cancel', () => setState(_selected.clear)),
          ]),
        ]),
      ),
    );
  }

  /// The two round camera buttons (ID Card above Scan).
  Widget _scanButtons(ColorScheme scheme) {
    Widget fab(String label, VoidCallback onTap, String tag) => SizedBox(
          width: 84,
          height: 84,
          child: FloatingActionButton(
            heroTag: tag,
            shape: const CircleBorder(),
            backgroundColor: scheme.primary,
            foregroundColor: scheme.onPrimary,
            onPressed: onTap,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.photo_camera, size: 26),
              Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            ]),
          ),
        );
    return Column(mainAxisSize: MainAxisSize.min, children: [
      fab('Id Card', _idCard, 'id'),
      const SizedBox(height: 14),
      fab('Scan', _scan, 'scan'),
    ]);
  }

  List<(String, VoidCallback)> _quickActions(RecentFile r) => [
        ('Share', () => _shareRecent(r)),
        if (r.isPdf)
          ('Tools', () => _docTools(r))
        else if (r.isImage)
          (
            'Save as PDF',
            () => _push(OrganizePage(sources: [PickedFile(r.path, r.name)], title: 'Images to PDF', outputName: '${FileService.withoutExtension(r.name)}.pdf'))
          )
        else
          ('Open with', () => _openExternally(r)),
        ('View', () => _openRecent(r)),
      ];

  DocRow _row(RecentFile r, {bool actions = false}) => DocRow(
        item: r,
        selected: _selected.contains(r.path),
        onTap: () => _selecting ? _toggle(r) : _openRecent(r),
        onLongPress: () => _selecting ? _toggle(r) : _recentActions(r),
        onCheck: () => _toggle(r),
        actions: actions && !_selecting ? _quickActions(r) : null,
      );

  Widget _homeTab(ColorScheme scheme) {
    final recent = FolderLock.instance.visible(RecentStore.instance.items);
    final quick = [
      HomeTool(Icons.document_scanner_outlined, 'Smart Scan', _scan),
      HomeTool(Icons.picture_as_pdf_outlined, 'PDF Tools', () => _goTab(2), tone: 1),
      HomeTool(Icons.image_outlined, 'Import Images', _images, tone: 2),
      HomeTool(Icons.drive_folder_upload_outlined, 'Import Files', _open),
      HomeTool(Icons.badge_outlined, 'ID Cards', _idCard, tone: 1),
      HomeTool(Icons.text_fields, 'Extract Text', () => _toolNamed('Extract Text'), tone: 2),
      HomeTool(Icons.edit_document, 'Edit PDF', () => _toolNamed('Edit PDF')),
      HomeTool(Icons.grid_view_rounded, 'All', () => _goTab(2), tone: 1),
    ];
    return SafeArea(
      child: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
            child: Row(children: [
              Expanded(child: SearchPill(onTap: () => _push(const SearchPage()))),
              IconButton(
                tooltip: 'Wi-Fi transfer',
                icon: Icon(Icons.wifi_tethering, color: scheme.primary, size: 26),
                onPressed: () => _push(const WifiTransferPage()),
              ),
            ]),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
          sliver: SliverToBoxAdapter(child: ToolGrid(tools: quick)),
        ),
        SliverToBoxAdapter(
          child: Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            ),
            padding: const EdgeInsets.fromLTRB(20, 16, 8, 4),
            child: Row(children: [
              const Expanded(child: Text('Recents', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700))),
              TextButton(
                onPressed: () => _goTab(1),
                child: const Row(mainAxisSize: MainAxisSize.min, children: [Text('View All'), Icon(Icons.chevron_right)]),
              ),
            ]),
          ),
        ),
        if (recent.isEmpty)
          SliverToBoxAdapter(
            child: Container(
              color: scheme.surfaceContainerLow,
              padding: const EdgeInsets.all(32),
              child: const Text('Scan or import a document — it appears here.',
                  textAlign: TextAlign.center, style: TextStyle(color: Colors.grey)),
            ),
          )
        else
          SliverList.builder(
            itemCount: recent.length.clamp(0, 30),
            itemBuilder: (context, i) => ColoredBox(
              color: scheme.surfaceContainerLow,
              child: Column(children: [
                _row(recent[i], actions: i == 0),
                if (i == 0) Divider(height: 1, indent: 16, endIndent: 16, color: scheme.outlineVariant),
              ]),
            ),
          ),
        SliverFillRemaining(
          hasScrollBody: false,
          child: Container(color: scheme.surfaceContainerLow, height: 200),
        ),
      ]),
    );
  }

  /// Folder / tag picker behind "All (n) ▾".
  void _pickFilter() {
    final store = RecentStore.instance;
    final lock = FolderLock.instance;
    final all = lock.visible(store.items);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              leading: const Icon(Icons.all_inbox_outlined),
              title: Text('All (${all.length})'),
              selected: _folder == null && _tag == null,
              onTap: () {
                Navigator.pop(sheet);
                setState(() => _folder = _tag = null);
              },
            ),
            for (final f in store.folders)
              ListTile(
                leading: Icon(lock.isLocked(f) ? (lock.isOpen(f) ? Icons.lock_open : Icons.lock) : Icons.folder_outlined),
                title: Text(f),
                selected: _folder == f,
                onTap: () {
                  Navigator.pop(sheet);
                  _selectFolder(f);
                },
              ),
            for (final t in store.tags)
              ListTile(
                leading: const Icon(Icons.sell_outlined),
                title: Text('#$t (${all.where((r) => r.tags.contains(t)).length})'),
                selected: _tag == t,
                onTap: () {
                  Navigator.pop(sheet);
                  setState(() {
                    _tag = t;
                    _folder = null;
                  });
                },
              ),
          ]),
        ),
      ),
    );
  }

  List<RecentFile> _sorted(List<RecentFile> items) {
    final l = [...items];
    switch (_sort) {
      case 'name':
        l.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      case 'size':
        int size(RecentFile r) {
          try {
            return File(r.path).lengthSync();
          } catch (_) {
            return 0;
          }
        }
        l.sort((a, b) => size(b).compareTo(size(a)));
      default:
        l.sort((a, b) => b.openedAt.compareTo(a.openedAt));
    }
    return l;
  }

  Widget _filesTab(ColorScheme scheme) {
    final store = RecentStore.instance;
    final lock = FolderLock.instance;
    final files = _sorted(_visible);
    final filtered = _folder != null || _tag != null;
    final label = _folder ?? (_tag != null ? '#$_tag' : 'All');
    Widget card(IconData icon, String text, VoidCallback onTap, Color color) => Expanded(
          child: Material(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Column(children: [
                  Icon(icon, size: 32, color: color),
                  const SizedBox(height: 8),
                  Text(text, style: const TextStyle(fontSize: 14)),
                ]),
              ),
            ),
          ),
        );
    return SafeArea(
      child: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(children: [
              Icon(Icons.folder_copy_outlined, size: 30, color: scheme.onSurface),
              const SizedBox(width: 10),
              FutureBuilder<(int, int)>(
                future: _usage ??= _measure(),
                builder: (context, snap) {
                  final (bytes, n) = snap.data ?? (0, 0);
                  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${formatBytes(bytes)} · $n files', style: const TextStyle(fontSize: 14)),
                    const SizedBox(height: 4),
                    SizedBox(
                      width: 120,
                      child: LinearProgressIndicator(
                        value: (bytes / (2 * 1024 * 1024 * 1024)).clamp(.02, 1),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ]);
                },
              ),
              const SizedBox(width: 12),
              Expanded(child: SearchPill(onTap: () => _push(const SearchPage()))),
            ]),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          sliver: SliverToBoxAdapter(
            child: Row(children: [
              card(Icons.drive_folder_upload, 'Import Files', _open, scheme.primary),
              const SizedBox(width: 10),
              card(Icons.image, 'Import Images', _images, scheme.tertiary),
              const SizedBox(width: 10),
              card(Icons.create_new_folder, 'Create Folder', _newFolder, scheme.secondary),
            ]),
          ),
        ),
        SliverToBoxAdapter(
          child: Container(
            color: scheme.surfaceContainerLow,
            padding: const EdgeInsets.fromLTRB(8, 10, 4, 4),
            child: Row(children: [
              if (filtered)
                IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => setState(() => _folder = _tag = null)),
              TextButton(
                onPressed: _pickFilter,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(label, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: scheme.onSurface)),
                  Text(' (${files.length})', style: TextStyle(fontSize: 18, color: scheme.onSurfaceVariant)),
                  Icon(Icons.arrow_drop_down, color: scheme.onSurface),
                ]),
              ),
              const Spacer(),
              PopupMenuButton<String>(
                tooltip: 'Sort',
                icon: const Icon(Icons.sort),
                initialValue: _sort,
                onSelected: (v) => setState(() => _sort = v),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'date', child: Text('Newest first')),
                  PopupMenuItem(value: 'name', child: Text('Name (A–Z)')),
                  PopupMenuItem(value: 'size', child: Text('Largest first')),
                ],
              ),
              IconButton(
                tooltip: _grid ? 'List' : 'Grid',
                icon: Icon(_grid ? Icons.view_list_outlined : Icons.grid_view_outlined),
                onPressed: () => setState(() => _grid = !_grid),
              ),
              IconButton(
                tooltip: 'Select',
                icon: const Icon(Icons.library_add_check_outlined),
                onPressed: files.isEmpty
                    ? null
                    : () => setState(() {
                          if (_selecting) {
                            _selected.clear();
                          } else {
                            _selected.add(files.first.path);
                          }
                        }),
              ),
            ]),
          ),
        ),
        if (!filtered)
          SliverToBoxAdapter(
            child: ColoredBox(
              color: scheme.surfaceContainerLow,
              child: Column(children: [
                for (final f in store.folders)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                    child: Material(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _selectFolder(f),
                        onLongPress: () => _folderActions(f),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
                          child: Row(children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(10)),
                              child: Icon(
                                lock.isLocked(f) ? (lock.isOpen(f) ? Icons.lock_open : Icons.lock) : Icons.folder,
                                color: scheme.onPrimary,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(child: Text(f, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w500))),
                            if (!lock.isLocked(f) || lock.isOpen(f))
                              Text('${store.items.where((r) => r.folder == f).length}',
                                  style: TextStyle(color: scheme.onSurfaceVariant)),
                            IconButton(icon: const Icon(Icons.more_vert), onPressed: () => _folderActions(f)),
                          ]),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        if (files.isEmpty)
          SliverToBoxAdapter(
            child: Container(
              color: scheme.surfaceContainerLow,
              padding: const EdgeInsets.all(32),
              child: Text(filtered ? 'Nothing here yet. Long-press a document → Move to folder.' : 'No documents yet.',
                  textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
            ),
          )
        else if (_grid)
          SliverToBoxAdapter(
            child: Container(
              color: scheme.surfaceContainerLow,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 130, childAspectRatio: .72),
                itemCount: files.length,
                itemBuilder: (context, i) {
                  final r = files[i];
                  return DocTile(
                    item: r,
                    selected: _selected.contains(r.path),
                    onTap: () => _selecting ? _toggle(r) : _openRecent(r),
                    onLongPress: () => _selecting ? _toggle(r) : _recentActions(r),
                  );
                },
              ),
            ),
          )
        else
          SliverList.builder(
            itemCount: files.length,
            itemBuilder: (context, i) => ColoredBox(color: scheme.surfaceContainerLow, child: _row(files[i])),
          ),
        SliverFillRemaining(
          hasScrollBody: false,
          child: Container(color: scheme.surfaceContainerLow, height: 200),
        ),
      ]),
    );
  }

  // ---------------------------------------------------------------- recent item actions

  void _recentActions(RecentFile r) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(r.name,
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(sheet).textTheme.titleMedium),
            ),
            ListTile(
              leading: const Icon(Icons.checklist),
              title: const Text('Select multiple'),
              onTap: () {
                Navigator.pop(sheet);
                setState(() => _selected.add(r.path));
              },
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('Rename'),
              onTap: () {
                Navigator.pop(sheet);
                _rename(r);
              },
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_move_outline),
              title: Text(r.folder == null ? 'Move to folder' : 'Folder: ${r.folder}'),
              onTap: () {
                Navigator.pop(sheet);
                _moveOne(r);
              },
            ),
            ListTile(
              leading: const Icon(Icons.sell_outlined),
              title: Text(r.tags.isEmpty ? 'Add tags' : 'Tags: ${r.tags.join(', ')}', maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () {
                Navigator.pop(sheet);
                _tagOne(r);
              },
            ),
            ListTile(
              leading: const Icon(Icons.open_in_new),
              title: const Text('Open with another app'),
              onTap: () {
                Navigator.pop(sheet);
                _openExternally(r);
              },
            ),
            ListTile(
              leading: const Icon(Icons.share_outlined),
              title: const Text('Share'),
              onTap: () {
                Navigator.pop(sheet);
                _shareRecent(r);
              },
            ),
            if (r.isPdf)
              ListTile(
                leading: const Icon(Icons.compress),
                title: const Text('Share small copy'),
                subtitle: const Text('For email and upload size limits'),
                onTap: () {
                  Navigator.pop(sheet);
                  shareSmallCopy(context, r.path, r.name);
                },
              ),
            if (r.isPdf)
              ListTile(
                leading: const Icon(Icons.apps),
                title: const Text('More tools'),
                subtitle: const Text('Sign, convert, compress, lock, edit…'),
                onTap: () {
                  Navigator.pop(sheet);
                  _docTools(r);
                },
              ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: Theme.of(sheet).colorScheme.error),
              title: Text('Delete', style: TextStyle(color: Theme.of(sheet).colorScheme.error)),
              onTap: () {
                Navigator.pop(sheet);
                _delete(r);
              },
            ),
            const SizedBox(height: 8),
          ],
        )),
      ),
    );
  }

  /// Every tool for one document, CamScanner style: no file picking needed.
  void _docTools(RecentFile r) {
    Future<void> open(Widget Function(String path, String name) page) async {
      if (!File(r.path).existsSync()) {
        toast(context, 'File not found');
        return;
      }
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page(r.path, r.name)));
    }

    final top = <(IconData, String, Color, VoidCallback)>[
      (Icons.draw_outlined, 'Sign', const Color(0xFF2E9E7A),
          () => open((p, n) => PdfEditorPage(path: p, name: n, mode: EditorMode.sign))),
      (Icons.share_outlined, 'Share', const Color(0xFF3B6FE0), () => FileService.shareFiles([(r.path, r.name)])),
      (Icons.photo_library_outlined, 'PDF to JPG', const Color(0xFF3B6FE0),
          () => open((p, n) => PdfToImagesPage(path: p, name: n))),
      (Icons.edit_document, 'Edit PDF', const Color(0xFF2E9E7A), () => open((p, n) => PdfEditorPage(path: p, name: n))),
    ];
    final sections = <(String, List<(IconData, String, VoidCallback)>)>[
      ('Convert', [
        (Icons.description_outlined, 'To Word', () => open((p, n) => PdfToWordPage(path: p, name: n))),
        (Icons.table_chart_outlined, 'To Excel', () => open((p, n) => PdfToExcelPage(path: p, name: n))),
        (Icons.slideshow_outlined, 'To PPT', () => open((p, n) => ExportPage(path: p, name: n, kind: ExportKind.pptx))),
        (Icons.view_day_outlined, 'Long image', () => open((p, n) => ExportPage(path: p, name: n, kind: ExportKind.longImage))),
      ]),
      ('Smart tools', [
        (Icons.text_snippet_outlined, 'Extract text', () => open((p, n) => ExtractTextPage(path: p, name: n))),
        (Icons.document_scanner_outlined, 'OCR', () => open((p, n) => OcrPage(path: p, name: n))),
        (Icons.compress, 'Compress', () => open((p, n) => CompressPage(path: p, name: n))),
        (Icons.chrome_reader_mode_outlined, 'Read', () => openPdfInViewer(context, r.path, name: r.name)),
      ]),
      ('Edit', [
        (Icons.text_snippet_outlined, 'Edit Text', () => open((p, n) => EditTextPage(path: p, name: n))),
        (Icons.auto_fix_high_outlined, 'Smart Erase', () => open((p, n) => SmartErasePage(path: p, name: n))),
        (Icons.approval_outlined, 'Stamp', () => open((p, n) => PdfEditorPage(path: p, name: n, mode: EditorMode.stamp))),
        (Icons.edit_note, 'Fill form', () => open((p, n) => FillFormPage(path: p, name: n))),
        (Icons.format_list_numbered, 'Page numbers', () => open((p, n) => PageNumbersPage(path: p, name: n))),
        (Icons.branding_watermark_outlined, 'Watermark',
            () => open((p, n) => PageNumbersPage(path: p, name: n, watermarkFirst: true))),
        (Icons.format_color_fill, 'Redact', () => open((p, n) => RedactPage(path: p, name: n))),
      ]),
      ('Manage', [
        (Icons.dashboard_customize_outlined, 'Pages', () => open((p, n) => DocumentPage(path: p, name: n))),
        (Icons.lock_outline, 'Lock', () => open((p, n) => ProtectPage(path: p, name: n))),
        (Icons.lock_open, 'Unlock', () => open((p, n) => UnlockPage(path: p, name: n))),
        (Icons.drive_file_move_outline, 'Move', () => _moveOne(r)),
        (Icons.sell_outlined, 'Tags', () => _tagOne(r)),
        (Icons.drive_file_rename_outline, 'Rename', () => _rename(r)),
      ]),
    ];
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) {
        final scheme = Theme.of(sheet).colorScheme;
        void run(VoidCallback f) {
          Navigator.pop(sheet);
          f();
        }

        Widget item(Widget circle, String label, VoidCallback f) => InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => run(f),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    circle,
                    const SizedBox(height: 6),
                    Text(label, textAlign: TextAlign.center, maxLines: 2, style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
            );
        Widget grid(List<Widget> children) => GridView.count(
              crossAxisCount: 4,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              childAspectRatio: .9,
              children: children,
            );
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(sheet).size.height * .85),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: Text(r.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(sheet).textTheme.titleMedium),
                ),
                grid([
                  for (final (icon, label, colour, f) in top)
                    item(
                        CircleAvatar(radius: 26, backgroundColor: colour, child: Icon(icon, color: Colors.white)),
                        label,
                        f),
                ]),
                for (final (title, tools) in sections) ...[
                  const Divider(height: 20),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                    child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                  grid([
                    for (final (icon, label, f) in tools)
                      item(
                          CircleAvatar(
                              radius: 24,
                              backgroundColor: scheme.surfaceContainerHighest,
                              child: Icon(icon, color: scheme.onSurface)),
                          label,
                          f),
                  ]),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _rename(RecentFile r) async {
    final current = FileService.withoutExtension(r.name);
    final v = await askText(context, title: 'Rename', initial: current, hint: 'File name', okLabel: 'Rename');
    final name = v?.trim() ?? '';
    if (name.isEmpty || name == current || !mounted) return;
    try {
      final updated = await RecentStore.instance.rename(r, name);
      if (mounted) toast(context, 'Renamed to ${updated.name}');
    } catch (e) {
      if (mounted) toast(context, "Couldn't rename: $e");
    }
  }

  /// PDFs open in the viewer, images in the image viewer, everything else
  /// (Word, Excel, text, ZIP) in another installed app.
  Future<void> _openRecent(RecentFile r) async {
    if (!File(r.path).existsSync()) {
      toast(context, 'File not found');
      await RecentStore.instance.remove(r, deleteFile: false);
      return;
    }
    if (r.isPdf) {
      await RecentStore.instance.add(r.path, r.name);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => DocumentPage(path: r.path, name: r.name)));
    } else if (r.isImage) {
      await RecentStore.instance.add(r.path, r.name);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ImageViewerPage(path: r.path, name: r.name)));
    } else {
      await _openExternally(r);
    }
  }

  Future<void> _openExternally(RecentFile r) async {
    final ok = await IntentService.openWith(r.path, r.name, FileService.mimeFor(r.name));
    if (!ok && mounted) {
      toast(context, 'No app found to open .${r.ext} files. Try Share instead.');
    }
  }

  Future<void> _shareRecent(RecentFile r) async {
    final f = File(r.path);
    if (!f.existsSync()) {
      toast(context, 'File not found');
      await RecentStore.instance.remove(r, deleteFile: false);
      return;
    }
    try {
      await FileService.shareFiles([(r.path, r.name)]);
    } catch (e) {
      if (mounted) toast(context, "Couldn't share: $e");
    }
  }

  Future<void> _delete(RecentFile r) async {
    final ok = await confirm(
      context,
      '"${r.name}" will be deleted from this app. '
      'The original file you opened (in Downloads, WhatsApp, etc.) is not touched.',
      ok: 'Delete',
      title: 'Delete file?',
    );
    if (!ok) return;
    await RecentStore.instance.remove(r);
    if (mounted) toast(context, 'Deleted ${r.name}');
  }

}
