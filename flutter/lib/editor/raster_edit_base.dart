import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../pages/tools/tool_base.dart';
import '../services/file_service.dart';
import '../services/pdf_open.dart';
import '../services/pdfbox_service.dart';
import '../widgets/dialogs.dart';
import '../widgets/result_actions.dart';
import '../widgets/tool_widgets.dart';
import 'ai_effects.dart';
import 'page_raster.dart';

/// One step on the shared undo stack: [steps] raster edits on [page], plus any
/// extra state the screen keeps (text lines for Edit Text).
class RasterAction {
  RasterAction(this.page, this.steps, {this.undo, this.redo});
  final int page;
  final int steps;
  final VoidCallback? undo, redo;
}

/// Shared plumbing for Edit Text and Smart Erase: page pictures, the page
/// pager, undo/redo across pages, a busy card ("AI is analyzing…"), the
/// hold-to-compare view and saving the changed pixels onto the PDF.
abstract class RasterEditState<T extends StatefulWidget> extends PdfToolState<T> {
  final Map<int, PageRaster> rasters = {};
  int page = 0;
  ui.Image? image;
  bool comparing = false;
  String? busy;

  /// Line/area being changed (page pixels): the processing light sweeps over it.
  Rect? busyTarget;

  String? _toast;
  bool _toastCheck = false;
  Timer? _toastTimer;

  /// "Copied" (centre, with a tick) or "Processing complete" (lower).
  void editorToast(String text, {bool check = false}) {
    _toastTimer?.cancel();
    setState(() {
      _toast = text;
      _toastCheck = check;
    });
    _toastTimer = Timer(Duration(milliseconds: check ? 1100 : 1600), () {
      if (mounted) setState(() => _toast = null);
    });
  }
  final List<RasterAction> undoStack = [];
  final List<RasterAction> redoStack = [];
  bool saved = true;

  String get saveSuffix;

  PageRaster? get raster => rasters[page];

  @override
  void dispose() {
    _toastTimer?.cancel();
    image?.dispose();
    super.dispose();
  }

  @override
  void onOpened(PdfDocument doc) => showPage(0);

  /// Called after a page picture is ready (first time only).
  Future<void> onPageReady(int index, PageRaster r) async {}

  Future<void> showPage(int index) async {
    setState(() {
      page = index;
      busy ??= 'AI is analyzing';
    });
    try {
      var r = rasters[index];
      if (r == null) {
        r = await PageRaster.render(doc!.pages[index]);
        rasters[index] = r;
        await onPageReady(index, r);
      }
      if (!mounted || page != index) return;
      await refresh();
    } catch (e) {
      if (mounted) toast(context, '$e');
    } finally {
      if (mounted) setState(() => busy = null);
    }
  }

  Future<void> refresh() async {
    final r = raster;
    if (r == null) return;
    final img = await r.toImage(showOriginal: comparing);
    if (!mounted) {
      img.dispose();
      return;
    }
    setState(() {
      image?.dispose();
      image = img;
    });
  }

  /// Runs [work] with a busy card, then records it as one undo step.
  Future<T2?> runEdit<T2>(String message, Future<T2> Function(PageRaster r) work,
      {VoidCallback? undo, VoidCallback? redo, Rect? target, bool quiet = false}) async {
    final r = raster;
    if (r == null) return null;
    if (!quiet) {
      setState(() {
        busy = message;
        busyTarget = target;
      });
    }
    final started = DateTime.now();
    await Future<void>.delayed(const Duration(milliseconds: 30)); // let the card paint
    try {
      final before = _depth(r);
      final res = await work(r);
      final n = _depth(r) - before;
      if (n > 0 || undo != null) {
        undoStack.add(RasterAction(page, n, undo: undo, redo: redo));
        redoStack.clear();
        saved = false;
      }
      // let the processing light run at least one full sweep
      final left = const Duration(milliseconds: 1150) - DateTime.now().difference(started);
      if (target != null && left > Duration.zero) await Future<void>.delayed(left);
      await refresh();
      return res;
    } catch (e) {
      if (mounted) toast(context, '$e');
      return null;
    } finally {
      if (mounted) {
        setState(() {
          busy = null;
          busyTarget = null;
        });
      }
    }
  }

  int _depth(PageRaster r) => r.edits;

  Future<void> undoAction() async {
    if (undoStack.isEmpty) return;
    final a = undoStack.removeLast();
    final r = rasters[a.page]!;
    for (var i = 0; i < a.steps; i++) {
      r.undo();
    }
    a.undo?.call();
    redoStack.add(a);
    saved = false;
    if (a.page != page) {
      await showPage(a.page);
    } else {
      await refresh();
    }
  }

  Future<void> redoAction() async {
    if (redoStack.isEmpty) return;
    final a = redoStack.removeLast();
    final r = rasters[a.page]!;
    for (var i = 0; i < a.steps; i++) {
      r.redo();
    }
    a.redo?.call();
    undoStack.add(a);
    saved = false;
    if (a.page != page) {
      await showPage(a.page);
    } else {
      await refresh();
    }
  }

  Future<void> setComparing(bool on) async {
    if (comparing == on) return;
    comparing = on;
    await refresh();
  }

  /// Where the page picture sits inside [area] (fit, centred).
  Rect fitRect(Size area) {
    final img = image;
    if (img == null) return Rect.zero;
    final s = math.max(0.0, math.min(area.width / img.width, area.height / img.height));
    final w = img.width * s, h = img.height * s;
    return Rect.fromLTWH((area.width - w) / 2, (area.height - h) / 2, w, h);
  }

  Future<void> save() async {
    final changed = rasters.entries.where((e) => e.value.changed).toList();
    if (changed.isEmpty) {
      toast(context, 'Nothing to save yet');
      return;
    }
    final bytes = await runWithProgress(context, 'Saving PDF', (update) async {
      final tmp = await getTemporaryDirectory();
      final stamps = <int, String>{};
      try {
        for (var i = 0; i < changed.length; i++) {
          update('Page ${changed[i].key + 1}', (i + 1) / changed.length * .7);
          final png = await changed[i].value.overlayPng();
          final f = File(p.join(tmp.path, 'erase_${DateTime.now().microsecondsSinceEpoch}_${changed[i].key}.png'));
          await f.writeAsBytes(png, flush: true);
          stamps[changed[i].key] = f.path;
        }
        update('Writing PDF…', null);
        return await PdfBoxService.stamp(input: path, stamps: stamps, password: knownPassword(path));
      } finally {
        for (final s in stamps.values) {
          try {
            File(s).deleteSync();
          } catch (_) {}
        }
      }
    });
    if (bytes == null || !mounted) return;
    setState(() => saved = true);
    final outName = '${FileService.withoutExtension(name)}_$saveSuffix.pdf';
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.check_circle, color: Colors.green),
                title: Text(outName),
                subtitle: Text('${changed.length} page(s) changed · ${formatBytes(bytes.length)}'),
              ),
              ResultActions(bytes: bytes, fileName: outName),
            ],
          ),
        ),
      ),
    );
  }

  /// Asks before leaving with unsaved edits.
  Widget guard(Widget child) => PopScope(
        canPop: saved || undoStack.isEmpty,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          if (await confirm(context, 'Your changes have not been saved.', ok: 'Discard', title: 'Leave?') &&
              mounted) {
            setState(() => saved = true);
            if (mounted) Navigator.of(context).pop();
          }
        },
        child: child,
      );

  /// Busy and toast layers over the page; [fit] is where the page is drawn.
  List<Widget> busyLayers(Rect fit) {
    final out = <Widget>[];
    final b = busy;
    final r = raster;
    if (b != null) {
      final t = busyTarget;
      if (t != null && r != null && fit.width > 0) {
        final k = fit.width / r.w;
        final screen = Rect.fromLTRB(fit.left + t.left * k, fit.top + t.top * k, fit.left + t.right * k, fit.top + t.bottom * k);
        out.add(Positioned.fill(child: ProcessingOverlay(target: screen, label: b)));
      } else {
        out.add(Positioned.fill(child: AnalyzingOverlay(label: b)));
      }
    }
    final msg = _toast;
    if (msg != null) {
      out.add(Positioned.fill(
        child: IgnorePointer(
          child: Align(
            alignment: _toastCheck ? Alignment.center : const Alignment(0, .45),
            child: EditorToast(text: msg, check: _toastCheck),
          ),
        ),
      ));
    }
    return out;
  }

  /// "‹  2/5  ›" page switcher.
  Widget pager() => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.chevron_left),
              onPressed: page > 0 && busy == null ? () => showPage(page - 1) : null),
          Text('${page + 1}/$pageCount'),
          IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.chevron_right),
              onPressed: page < pageCount - 1 && busy == null ? () => showPage(page + 1) : null),
        ],
      );

  /// The page picture, painted at [r] with optional [overlay] on top.
  Widget pagePicture(Rect r, {CustomPainter? overlay}) => Positioned.fromRect(
        rect: r,
        child: CustomPaint(
          painter: _ImagePainter(image),
          foregroundPainter: overlay,
        ),
      );
}

class _ImagePainter extends CustomPainter {
  _ImagePainter(this.image);
  final ui.Image? image;

  @override
  void paint(Canvas canvas, Size size) {
    final img = image;
    if (img == null) return;
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0x33000000)..maskFilter = const MaskFilter.blur(BlurStyle.outer, 4));
    paintImage(canvas: canvas, rect: Offset.zero & size, image: img, filterQuality: FilterQuality.medium);
  }

  @override
  bool shouldRepaint(_ImagePainter old) => old.image != image;
}
