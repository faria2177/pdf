import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../ds/services/scan_effect_choice.dart';
import '../scan/image_filters.dart';
import '../scan/scan_image.dart';
import '../scan/scan_service.dart';
import '../services/file_service.dart';
import '../services/folder_lock.dart';
import '../services/recent_store.dart';
import '../widgets/dialogs.dart';
import 'home_widgets.dart';

/// What a tool needs to start: its name, a line about it, and what to do with
/// the chosen document(s).
class ToolSpec {
  const ToolSpec({
    required this.title,
    required this.description,
    required this.icon,
    required this.open,
    this.multi = false,
  });
  final String title;
  final String description;
  final IconData icon;

  /// Several documents (Merge) instead of one.
  final bool multi;

  /// Opens the tool for the chosen PDFs (images arrive already made into a PDF,
  /// except for multi tools, which take pictures as they are).
  final Future<void> Function(BuildContext context, List<PickedFile> files) open;
}

/// The page every tool starts from: what it does, then where the document
/// comes from — Scan, Gallery, Device — or a document already in the app.
class ToolSourcePage extends StatefulWidget {
  const ToolSourcePage({required this.spec, super.key});
  final ToolSpec spec;

  @override
  State<ToolSourcePage> createState() => _ToolSourcePageState();
}

class _ToolSourcePageState extends State<ToolSourcePage> {
  final Set<String> _picked = {};
  String? _busy;

  ToolSpec get spec => widget.spec;

  bool _usable(RecentFile r) => r.isPdf || r.isImage;

  Future<void> _go(List<PickedFile> files) async {
    if (files.isEmpty || !mounted) return;
    await spec.open(context, files);
    if (mounted) setState(_picked.clear);
  }

  /// Pictures -> one PDF in the library (single-document tools).
  Future<PickedFile?> _toPdf(List<String> images, String name, ScanFilter filter) async {
    setState(() => _busy = 'Making PDF…');
    final docs = <PdfDocument>[];
    try {
      for (var i = 0; i < images.length; i++) {
        setState(() => _busy = 'Making PDF… ${i + 1}/${images.length}');
        final (rgba, w, h) = await renderScan(ScanImage(images[i], filter: filter), maxSide: 2400);
        final jpeg = await rgbaToJpeg(rgba, w, h, 88);
        final pw = w > h ? 842.0 : 595.0;
        docs.add(await PdfDocument.createFromJpegData(jpeg, width: pw, height: pw * h / w, sourceName: 'img_$i'));
      }
      final out = await PdfDocument.createNew(sourceName: '$name.pdf');
      try {
        out.pages = [for (final d in docs) d.pages.first];
        final bytes = await out.encodePdf();
        final path = await FileService.storeInLibrary(bytes, '$name.pdf');
        await RecentStore.instance.add(path, '$name.pdf');
        return PickedFile(path, '$name.pdf');
      } finally {
        await out.dispose();
      }
    } catch (e) {
      if (mounted) toast(context, '$e');
      return null;
    } finally {
      for (final d in docs) {
        await d.dispose();
      }
      if (mounted) setState(() => _busy = null);
    }
  }

  String _stampName(String prefix) {
    final t = DateTime.now();
    return '$prefix ${two(t.day)}-${two(t.month)}-${t.year} ${two(t.hour)}.${two(t.minute)}';
  }

  Future<void> _scan() async {
    final images = await ScanService.scanDocuments(context);
    if (images.isEmpty || !mounted) return;
    final filter = ScanEffectChoice.take() ?? ScanFilter.enhance;
    final pdf = await _toPdf(images, _stampName('Scan'), filter);
    if (pdf != null) await _go([pdf]);
  }

  Future<void> _gallery() async {
    final files = await FileService.pickImages();
    if (files.isEmpty || !mounted) return;
    if (spec.multi) return _go(files);
    final pdf = await _toPdf([for (final f in files) f.path], _stampName('Images'), ScanFilter.original);
    if (pdf != null) await _go([pdf]);
  }

  Future<void> _device() async {
    if (spec.multi) {
      final files = await FileService.pickPdfsOrImages();
      return _go(files);
    }
    final f = await FileService.pickPdf();
    if (f != null) await _go([f]);
  }

  Future<void> _fromApp(RecentFile r) async {
    if (spec.multi) {
      setState(() {
        if (!_picked.remove(r.path)) _picked.add(r.path);
      });
      return;
    }
    if (r.isImage) {
      final pdf = await _toPdf([r.path], FileService.withoutExtension(r.name), ScanFilter.original);
      if (pdf != null) await _go([pdf]);
      return;
    }
    await _go([PickedFile(r.path, r.name)]);
  }

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final docs = FolderLock.instance.visible(RecentStore.instance.items);
    Widget source(IconData icon, String label, Color color, VoidCallback onTap) => Material(
          color: s.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: _busy == null ? onTap : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
              child: Row(children: [
                Icon(icon, color: color, size: 26),
                const SizedBox(width: 14),
                Text(label, style: const TextStyle(fontSize: 18)),
              ]),
            ),
          ),
        );
    return Scaffold(
      backgroundColor: s.surfaceContainer,
      body: Stack(children: [
        CustomScrollView(slivers: [
          SliverToBoxAdapter(
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 16, 20),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.of(context).maybePop()),
                  Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 12, top: 8),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Flexible(
                              child: Text(spec.title,
                                  style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w700, height: 1.1)),
                            ),
                            const SizedBox(width: 4),
                            Icon(Icons.auto_awesome, color: s.primary, size: 19),
                          ]),
                          const SizedBox(height: 14),
                          Text(spec.description, style: TextStyle(fontSize: 15.5, color: s.onSurface.withValues(alpha: .85))),
                        ]),
                      ),
                    ),
                    const SizedBox(width: 10),
                    _Preview(icon: spec.icon, title: spec.title),
                  ]),
                ]),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Container(
              decoration: BoxDecoration(
                color: s.surface,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
              ),
              padding: const EdgeInsets.fromLTRB(16, 22, 16, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Create or Import', style: TextStyle(fontSize: 17, color: s.onSurfaceVariant)),
                const SizedBox(height: 12),
                LayoutBuilder(builder: (context, c) {
                  final w = (c.maxWidth - 12) / 2;
                  return Wrap(spacing: 12, runSpacing: 12, children: [
                    SizedBox(width: w, child: source(Icons.photo_camera, 'Scan', s.primary, _scan)),
                    SizedBox(width: w, child: source(Icons.image, 'Gallery', s.tertiary, _gallery)),
                    SizedBox(width: w, child: source(Icons.phone_android, 'Device', s.secondary, _device)),
                  ]);
                }),
                const SizedBox(height: 22),
                Text(spec.multi ? 'Select from This App (tap several)' : 'Select from This App',
                    style: TextStyle(fontSize: 17, color: s.onSurfaceVariant)),
                const SizedBox(height: 6),
              ]),
            ),
          ),
          SliverList.builder(
            itemCount: docs.length,
            itemBuilder: (context, i) {
              final r = docs[i];
              final ok = _usable(r);
              final picked = _picked.contains(r.path);
              return ColoredBox(
                color: picked ? s.primaryContainer.withValues(alpha: .45) : s.surface,
                child: Opacity(
                  opacity: ok ? 1 : .35,
                  child: InkWell(
                    onTap: ok && _busy == null ? () => _fromApp(r) : null,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
                      child: Row(children: [
                        DocThumb(key: ValueKey(r.path), item: r),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(r.name.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), ''),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w500)),
                            const SizedBox(height: 6),
                            Text(stamp(r.openedAt), style: TextStyle(color: s.onSurfaceVariant, fontSize: 13)),
                          ]),
                        ),
                        if (spec.multi && ok)
                          Icon(picked ? Icons.check_circle : Icons.radio_button_unchecked,
                              color: picked ? s.primary : s.outline),
                      ]),
                    ),
                  ),
                ),
              );
            },
          ),
          SliverFillRemaining(hasScrollBody: false, child: Container(color: s.surface, height: 120)),
        ]),
        if (spec.multi && _picked.isNotEmpty)
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: SafeArea(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                onPressed: _busy != null
                    ? null
                    : () {
                        final files = [
                          for (final r in docs)
                            if (_picked.contains(r.path)) PickedFile(r.path, r.name)
                        ];
                        _go(files);
                      },
                icon: Icon(spec.icon),
                label: Text('${spec.title} (${_picked.length})'),
              ),
            ),
          ),
        if (_busy != null)
          Positioned.fill(
            child: ColoredBox(
              color: Colors.black38,
              child: Center(
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.6)),
                      const SizedBox(width: 14),
                      Text(_busy!),
                    ]),
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

/// The little document picture at the top right: a white page with the
/// tool's badge on its corner.
class _Preview extends StatelessWidget {
  const _Preview({required this.icon, required this.title});
  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    Widget line(double w) => Container(
          margin: const EdgeInsets.only(top: 9),
          width: w,
          height: 5,
          decoration: BoxDecoration(color: const Color(0xFFDADADA), borderRadius: BorderRadius.circular(3)),
        );
    return SizedBox(
      width: 128,
      height: 150,
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned(
          left: 14,
          top: 0,
          right: 0,
          bottom: 0,
          child: Transform.rotate(
            angle: -math.pi / 90,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
              decoration: BoxDecoration(
                color: Colors.white,
                boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 10, offset: Offset(0, 4))],
                borderRadius: BorderRadius.circular(4),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xFF333333), fontSize: 11, fontWeight: FontWeight.w600)),
                line(80),
                line(64),
                line(76),
                line(52),
                line(70),
                line(40),
              ]),
            ),
          ),
        ),
        Positioned(
          left: 0,
          top: 28,
          child: Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: s.primary,
              borderRadius: BorderRadius.circular(8),
              boxShadow: [BoxShadow(color: s.primary.withValues(alpha: .4), blurRadius: 8, offset: const Offset(0, 3))],
            ),
            child: Icon(icon, color: s.onPrimary, size: 21),
          ),
        ),
      ]),
    );
  }
}
