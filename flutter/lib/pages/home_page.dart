import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../ds/services/scan_effect_choice.dart';
import '../services/file_service.dart';
import '../services/intent_service.dart';
import '../services/recent_store.dart';
import '../widgets/dialogs.dart';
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
import '../services/thumbnail_service.dart';
import '../services/folder_lock.dart';
import '../services/update_service.dart';
import 'reminders_page.dart';
import 'update_page.dart';
import 'wifi_transfer_page.dart';
import 'compress_page.dart';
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

class _HomePageState extends State<HomePage> {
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

  Widget _filterChips(ColorScheme scheme) {
    final store = RecentStore.instance;
    final lock = FolderLock.instance;
    final all = lock.visible(store.items);
    int inFolder(String f) => store.items.where((r) => r.folder == f).length;
    int withTag(String t) => all.where((r) => r.tags.contains(t)).length;
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        children: [
          ChoiceChip(
            label: Text('All ${all.length}'),
            selected: _folder == null && _tag == null,
            onSelected: (_) => setState(() => _folder = _tag = null),
          ),
          for (final f in store.folders)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: GestureDetector(
                onLongPress: () => _folderActions(f),
                child: ChoiceChip(
                  avatar: Icon(
                      lock.isLocked(f) ? (lock.isOpen(f) ? Icons.lock_open : Icons.lock) : Icons.folder_outlined,
                      size: 18),
                  label: Text(lock.isLocked(f) && !lock.isOpen(f) ? f : '$f ${inFolder(f)}'),
                  selected: _folder == f,
                  onSelected: (on) {
                    if (on) {
                      _selectFolder(f);
                    } else {
                      setState(() => _folder = null);
                    }
                  },
                ),
              ),
            ),
          for (final t in store.tags)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: ChoiceChip(
                avatar: const Icon(Icons.sell_outlined, size: 16),
                label: Text('$t ${withTag(t)}'),
                selected: _tag == t,
                onSelected: (on) => setState(() {
                  _tag = on ? t : null;
                  _folder = null;
                }),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: ActionChip(
              avatar: Icon(Icons.create_new_folder_outlined, size: 18, color: scheme.primary),
              label: const Text('Folder'),
              onPressed: _newFolder,
            ),
          ),
        ],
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

  /// New version on GitHub: shown once per version when the app opens.
  Future<void> _checkUpdate() async {
    await UpdateService.instance.askNotificationPermission();
    final r = await UpdateService.instance.startupCheck();
    if (r != null && mounted && ModalRoute.of(context)?.isCurrent == true) await showUpdateSheet(context, r);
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

  Future<void> _organize() async {
    final f = await FileService.pickPdf();
    if (f == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => OrganizePage(sources: [f], title: 'Organize pages', outputName: f.name),
    ));
  }

  Future<void> _combine() async {
    final files = await FileService.pickPdfsOrImages();
    if (files.isEmpty || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => OrganizePage(sources: files, title: 'Combine files', outputName: 'Combined.pdf'),
    ));
  }

  Future<void> _images() async {
    final files = await FileService.pickImages();
    if (files.isEmpty || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => OrganizePage(sources: files, title: 'Images to PDF', outputName: 'Images.pdf'),
    ));
  }

  Future<void> _split({required bool extract}) async {
    final f = await FileService.pickPdf();
    if (f == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => SplitPage(path: f.path, name: f.name, extractMode: extract),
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

  void _more() {
    void go(Widget Function(String, String) page) => _pickThen(page);
    final sections = <(String, List<_Tool>)>[
      (
        'Convert',
        [
          _Tool(Icons.image_outlined, 'Images to PDF', '', _images),
          _Tool(Icons.description_outlined, 'PDF to Word', '', () => go((p, n) => PdfToWordPage(path: p, name: n))),
          _Tool(Icons.table_chart_outlined, 'PDF to Excel', '', () => go((p, n) => PdfToExcelPage(path: p, name: n))),
          _Tool(Icons.photo_library_outlined, 'PDF to JPG', '', () => go((p, n) => PdfToImagesPage(path: p, name: n))),
          _Tool(Icons.view_day_outlined, 'Long image', '',
              () => go((p, n) => ExportPage(path: p, name: n, kind: ExportKind.longImage))),
          _Tool(Icons.slideshow_outlined, 'PDF to PPT', '', () => go((p, n) => ExportPage(path: p, name: n, kind: ExportKind.pptx))),
          _Tool(Icons.text_snippet_outlined, 'Extract text', '', () => go((p, n) => ExtractTextPage(path: p, name: n))),
        ]
      ),
      (
        'Edit & sign',
        [
          _Tool(Icons.edit_document, 'Edit PDF', '', () => go((p, n) => PdfEditorPage(path: p, name: n))),
          _Tool(Icons.text_snippet_outlined, 'Edit Text', '', () => go((p, n) => EditTextPage(path: p, name: n))),
          _Tool(Icons.auto_fix_high_outlined, 'Smart Erase', '', () => go((p, n) => SmartErasePage(path: p, name: n))),
          _Tool(Icons.crop, 'Crop pages', '', () => go((p, n) => CropPdfPage(path: p, name: n))),
          _Tool(Icons.draw_outlined, 'Sign PDF', '',
              () => go((p, n) => PdfEditorPage(path: p, name: n, mode: EditorMode.sign))),
          _Tool(Icons.format_color_fill, 'Redact PDF', '', () => go((p, n) => RedactPage(path: p, name: n))),
          _Tool(Icons.document_scanner_outlined, 'OCR PDF', '', () => go((p, n) => OcrPage(path: p, name: n))),
          _Tool(Icons.edit_note, 'Fill form', '', () => go((p, n) => FillFormPage(path: p, name: n))),
          _Tool(Icons.format_list_numbered, 'Page numbers', '', () => go((p, n) => PageNumbersPage(path: p, name: n))),
          _Tool(Icons.branding_watermark_outlined, 'Watermark', '',
              () => go((p, n) => PageNumbersPage(path: p, name: n, watermarkFirst: true))),
          _Tool(Icons.approval_outlined, 'Stamp', '', () => go((p, n) => PdfEditorPage(path: p, name: n, mode: EditorMode.stamp))),
        ]
      ),
      (
        'Optimize & secure',
        [
          _Tool(Icons.compress, 'Compress PDF', '', () => go((p, n) => CompressPage(path: p, name: n))),
          _Tool(Icons.lock_outline, 'Protect PDF', '', () => go((p, n) => ProtectPage(path: p, name: n))),
          _Tool(Icons.lock_open, 'Remove password', '', () => go((p, n) => UnlockPage(path: p, name: n))),
          _Tool(Icons.content_cut, 'Extract pages', '', () => _split(extract: true)),
          _Tool(Icons.photo_size_select_large, 'Resize image', '', _resizeImages),
          _Tool(Icons.wifi_tethering, 'Wi-Fi transfer', '',
              () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const WifiTransferPage()))),
        ]
      ),
    ];
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) {
        final scheme = Theme.of(sheet).colorScheme;
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.72,
          maxChildSize: 0.95,
          builder: (_, scroll) => ListView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Text('All tools', style: Theme.of(sheet).textTheme.titleLarge),
              for (final (title, tools) in sections) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 18, bottom: 8),
                  child: Text(title.toUpperCase(),
                      style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w700, fontSize: 12, letterSpacing: 0.8)),
                ),
                GridView.count(
                  crossAxisCount: 4,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 0.82,
                  children: [
                    for (final t in tools)
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () {
                          Navigator.pop(sheet);
                          t.onTap();
                        },
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 52,
                              height: 52,
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Icon(t.icon, color: scheme.onPrimaryContainer, size: 26),
                            ),
                            const SizedBox(height: 6),
                            Text(t.title,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Future<void> _resizeImages() async {
    final files = await FileService.pickImages();
    if (files.isEmpty || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ResizeImagePage(files: files)));
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_selecting) {
          setState(_selected.clear);
          return;
        }
        final exit = await showDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
            icon: const Icon(Icons.exit_to_app),
            title: const Text('Exit CamStudio?'),
            content: const Text('Your files stay in Recent.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Exit')),
            ],
          ),
        );
        if (exit == true) await SystemNavigator.pop();
      },
      child: _buildHome(context),
    );
  }

  Widget _buildHome(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final store = RecentStore.instance;
    if (_folder != null && !store.folders.contains(_folder)) _folder = null;
    if (_tag != null && !store.tags.contains(_tag)) _tag = null;
    final recent = _visible;
    final tools = <_Tool>[
      _Tool(Icons.picture_as_pdf_outlined, 'Open PDF', 'Read, search, bookmarks', _open),
      _Tool(Icons.compress, 'Compress PDF', 'Smaller files for email', () => _pickThen((p, n) => CompressPage(path: p, name: n))),
      _Tool(Icons.dashboard_customize_outlined, 'Organize pages', 'Reorder, rotate, delete, insert', _organize),
      _Tool(Icons.merge_type, 'Combine files', 'Merge PDFs and images', _combine),
      _Tool(Icons.call_split, 'Split PDF', 'Every N pages or by ranges', () => _split(extract: false)),
      _Tool(Icons.apps, 'More', 'Images to PDF, Word, Excel, sign…', _more),
    ];

    // Drop selections whose files have gone.
    _selected.removeWhere((path) => !store.items.any((r) => r.path == path));
    return Scaffold(
      appBar: _selecting
          ? AppBar(
              leading: IconButton(
                tooltip: 'Cancel',
                icon: const Icon(Icons.close),
                onPressed: () => setState(_selected.clear),
              ),
              title: Text('${_selected.length} selected'),
              actions: [
                IconButton(
                  tooltip: _selected.length == recent.length ? 'Select none' : 'Select all',
                  icon: Icon(_selected.length == recent.length ? Icons.deselect : Icons.select_all),
                  onPressed: () => setState(() {
                    if (_selected.length == recent.length) {
                      _selected.clear();
                    } else {
                      _selected.addAll(recent.map((r) => r.path));
                    }
                  }),
                ),
                IconButton(tooltip: 'Move to folder', icon: const Icon(Icons.drive_file_move_outline), onPressed: _moveSelected),
                IconButton(tooltip: 'Share', icon: const Icon(Icons.share_outlined), onPressed: _shareSelected),
                IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: _deleteSelected),
              ],
            )
          : AppBar(
              title: const Text('CamStudio'),
              actions: [
                IconButton(
                  tooltip: 'Search documents',
                  icon: const Icon(Icons.search),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SearchPage())),
                ),
                IconButton(
                  tooltip: 'Settings',
                  icon: ValueListenableBuilder<AppRelease?>(
                    valueListenable: UpdateService.instance.available,
                    builder: (_, r, _) => Badge(isLabelVisible: r != null, child: const Icon(Icons.settings_outlined)),
                  ),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsPage())),
                ),
              ],
            ),
      body: CustomScrollView(
        slivers: [
          // The two things people open the app for: big buttons on top.
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            sliver: SliverToBoxAdapter(
              // Both buttons get exactly the same standard size, whatever their text.
              child: SizedBox(
                height: 132,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _BigAction(icon: Icons.document_scanner, title: 'Scan', subtitle: 'Documents', onTap: _scan)),
                    const SizedBox(width: 12),
                    Expanded(child: _BigAction(icon: Icons.badge_outlined, title: 'ID Card', subtitle: 'Front & back', onTap: _idCard)),
                  ],
                ),
              ),
            ),
          ),
          const SliverPadding(
            padding: EdgeInsets.fromLTRB(20, 12, 20, 4),
            sliver: SliverToBoxAdapter(child: Text('Tools', style: TextStyle(fontWeight: FontWeight.w600))),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 220,
                mainAxisExtent: 96,
                crossAxisSpacing: 4,
                mainAxisSpacing: 4,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) => _ToolCard(tool: tools[i]),
                childCount: tools.length,
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 20, 8, 4),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  const Expanded(child: Text('Recent', style: TextStyle(fontWeight: FontWeight.w600))),
                  if (recent.isNotEmpty && !_selecting)
                    TextButton.icon(
                      onPressed: () => setState(() => _selected.add(recent.first.path)),
                      icon: const Icon(Icons.checklist, size: 18),
                      label: const Text('Select'),
                    ),
                  if (store.items.isNotEmpty && !_selecting && _folder == null && _tag == null)
                    TextButton(
                      onPressed: () async {
                        if (await confirm(context, 'Remove all recent files from this app?', ok: 'Clear')) {
                          await RecentStore.instance.clear();
                        }
                      },
                      child: const Text('Clear'),
                    ),
                ],
              ),
            ),
          ),
          if (store.items.isNotEmpty) SliverToBoxAdapter(child: _filterChips(scheme)),
          if (recent.isEmpty)
            SliverPadding(
              padding: const EdgeInsets.all(24),
              sliver: SliverToBoxAdapter(
                child: Center(
                  child: Text(
                    store.items.isEmpty
                        ? 'Files you open appear here.'
                        : _folder != null
                            ? 'This folder is empty. Long-press a document → Move to folder.'
                            : 'No documents with this tag.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.grey),
                  ),
                ),
              ),
            )
          else
            SliverList.builder(
              itemCount: recent.length,
              itemBuilder: (context, i) {
                final r = recent[i];
                final picked = _selected.contains(r.path);
                return ListTile(
                  selected: picked,
                  selectedTileColor: scheme.secondaryContainer.withValues(alpha: .55),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  leading: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      _RecentThumb(key: ValueKey(r.path), item: r),
                      if (picked)
                        Positioned(
                          right: -4,
                          bottom: -4,
                          child: CircleAvatar(
                            radius: 11,
                            backgroundColor: scheme.primary,
                            child: Icon(Icons.check, size: 15, color: scheme.onPrimary),
                          ),
                        ),
                    ],
                  ),
                  title: Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: r.isPdf
                      ? FutureBuilder<int?>(
                          key: ValueKey('n${r.path}'),
                          future: ThumbnailService.pageCount(r.path),
                          builder: (context, snap) {
                            final n = snap.data;
                            final pages = n == null ? '' : ' · $n page${n == 1 ? '' : 's'}';
                            return Text('PDF$pages · ${_size(r.path)}${_ago(r.openedAt)}${_meta(r)}',
                                maxLines: 1, overflow: TextOverflow.ellipsis);
                          },
                        )
                      : Text('${r.ext.toUpperCase()} · ${_size(r.path)}${_ago(r.openedAt)}${_meta(r)}',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => _selecting ? _toggle(r) : _openRecent(r),
                  onLongPress: () => _selecting ? _toggle(r) : _recentActions(r),
                  trailing: _selecting
                      ? Checkbox(value: picked, onChanged: (_) => _toggle(r))
                      : IconButton(
                          tooltip: 'Options',
                          icon: const Icon(Icons.more_vert),
                          onPressed: () => _recentActions(r),
                        ),
                );
              },
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }

  /// " · Office · #bill" (folder only when not already filtering by it).
  String _meta(RecentFile r) {
    final parts = [
      if (r.folder != null && _folder == null) r.folder!,
      for (final t in r.tags) '#$t',
    ];
    return parts.isEmpty ? '' : ' · ${parts.join(' ')}';
  }

  static String _size(String path) {
    try {
      final b = File(path).lengthSync();
      final s = b < 1024 * 1024 ? '${(b / 1024).toStringAsFixed(0)} KB' : '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
      return '$s · ';
    } catch (_) {
      return '';
    }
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

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'Just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    if (d.inDays < 30) return '${d.inDays} d ago';
    return '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
  }
}

class _Tool {
  const _Tool(this.icon, this.title, this.subtitle, this.onTap);
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
}

class _ToolCard extends StatelessWidget {
  const _ToolCard({required this.tool});
  final _Tool tool;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: tool.onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Icon(tool.icon, color: scheme.primary, size: 30),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tool.title, style: const TextStyle(fontWeight: FontWeight.w600), maxLines: 1),
                    const SizedBox(height: 2),
                    Text(tool.subtitle, style: Theme.of(context).textTheme.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Preview for a Recent entry: first page for PDFs, the picture for images, a file badge otherwise.
class _RecentThumb extends StatefulWidget {
  const _RecentThumb({required this.item, super.key});
  final RecentFile item;

  @override
  State<_RecentThumb> createState() => _RecentThumbState();
}

class _RecentThumbState extends State<_RecentThumb> {
  late final Future<File?>? _thumb = widget.item.isPdf ? ThumbnailService.thumbnailFor(widget.item.path) : null;

  Widget _badge(ColorScheme scheme) {
    final (icon, color) = switch (widget.item.ext) {
      'docx' || 'doc' => (Icons.description, const Color(0xFF2B579A)),
      'xlsx' || 'xls' => (Icons.table_chart, const Color(0xFF217346)),
      'pptx' || 'ppt' => (Icons.slideshow, const Color(0xFFD24726)),
      'txt' => (Icons.notes, const Color(0xFF616161)),
      'zip' => (Icons.folder_zip, const Color(0xFFF57C00)),
      _ => (Icons.insert_drive_file, scheme.outline),
    };
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, color: color, size: 24),
        Text(widget.item.ext.toUpperCase(),
            style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: color)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final Widget child;
    if (widget.item.isImage) {
      child = Image.file(File(widget.item.path), fit: BoxFit.cover, cacheWidth: 120, gaplessPlayback: true,
          errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: scheme.outline));
    } else if (widget.item.isPdf) {
      child = FutureBuilder<File?>(
        future: _thumb,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 1.5)));
          }
          final f = snap.data;
          if (f == null) return Icon(Icons.lock_outline, size: 20, color: scheme.outline);
          return Image.file(f, fit: BoxFit.cover, alignment: Alignment.topCenter, gaplessPlayback: true);
        },
      );
    } else {
      child = _badge(scheme);
    }
    return Container(
      width: 44,
      height: 58,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: scheme.outlineVariant),
        boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 2, offset: Offset(0, 1))],
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// Large primary button on the home screen (Scan / ID Card).
class _BigAction extends StatelessWidget {
  const _BigAction({required this.icon, required this.title, required this.subtitle, required this.onTap});
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.primaryContainer,
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 40, color: scheme.onPrimaryContainer),
              const SizedBox(height: 8),
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(color: scheme.onPrimaryContainer)),
              const SizedBox(height: 2),
              Text(subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.onPrimaryContainer.withValues(alpha: .8), fontSize: 13)),
            ],
          ),
        ),
      ),
    );
  }
}
