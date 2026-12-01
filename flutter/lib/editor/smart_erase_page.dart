import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../services/lama_service.dart';
import '../widgets/dialogs.dart';
import '../widgets/tool_widgets.dart';
import 'page_raster.dart';
import 'raster_edit_base.dart';

enum EraseTool {
  pen('Pen', Icons.edit_outlined),
  rect('Rectangle', Icons.crop_square),
  magic('Magic', Icons.auto_fix_high_outlined),
  handwriting('Handwriting', Icons.gesture),
  text('Erase Text', Icons.text_fields);

  const EraseTool(this.label, this.icon);
  final String label;
  final IconData icon;
}

enum _BoxDrag { none, create, move, resize }

/// "Smart Erase": remove marks from a page and keep the paper's own tone.
/// Pen paints the paper colour, Rectangle / Erase Text remove what is inside a
/// box, Magic removes what you swipe over, Handwriting removes pen ink in one tap.
class SmartErasePage extends StatefulWidget {
  const SmartErasePage({required this.path, required this.name, super.key});
  final String path;
  final String name;

  @override
  State<SmartErasePage> createState() => _SmartErasePageState();
}

class _SmartErasePageState extends RasterEditState<SmartErasePage> {
  @override
  String get path => widget.path;
  @override
  String get name => widget.name;
  @override
  String get saveSuffix => 'erased';

  EraseTool _tool = EraseTool.pen;

  /// AI eraser (LaMa) for Rectangle / Magic / Erase Text: fills from the
  /// surroundings like a photo editor, for pictures, patterns and shading.
  bool _ai = false;
  bool _aiReady = false;

  @override
  void initState() {
    super.initState();
    LamaService.instance.isReady().then((v) {
      if (mounted) setState(() => _aiReady = _ai = v);
    });
  }

  @override
  void dispose() {
    LamaService.instance.release();
    super.dispose();
  }

  Future<void> _toggleAi(bool on) async {
    if (!on) {
      setState(() => _ai = false);
      return;
    }
    if (!_aiReady) {
      final ok = await confirm(
        context,
        'The AI eraser fills erased spots from their surroundings — pictures, patterns, shading and coloured boxes '
        'come out clean. It works on the phone; the AI model (${LamaService.sizeLabel}) is downloaded once.',
        ok: 'Download',
        title: 'AI eraser',
      );
      if (!ok || !mounted) return;
      final done = await runWithProgress(context, 'Downloading AI eraser', (update) async {
        await LamaService.instance.download((f, got, total) {
          update('${(got / 1048576).toStringAsFixed(1)} of ${total > 0 ? (total / 1048576).toStringAsFixed(0) : '?'} MB', f);
        });
        return true;
      });
      if (done != true || !mounted) return;
      _aiReady = await LamaService.instance.isReady();
      if (!_aiReady) return;
    }
    if (mounted) setState(() => _ai = true);
  }
  double _penSize = 20; // 0–65 (screen px)
  double _magicSize = 14; // 0–30
  final List<List<Offset>> _strokes = []; // raster px, pending (magic) or live (pen)
  Rect? _box; // raster px
  _BoxDrag _drag = _BoxDrag.none;
  Offset? _dragStart;
  Rect? _boxStart;
  bool _textBoxMoved = false;
  Rect _fit = Rect.zero;

  double get _k => raster == null || _fit.width == 0 ? 1 : raster!.w / _fit.width;

  Offset _toRaster(Offset screen) => Offset((screen.dx - _fit.left) * _k, (screen.dy - _fit.top) * _k);

  void _pick(EraseTool t) {
    setState(() {
      _tool = t;
      _strokes.clear();
      _box = null;
      _textBoxMoved = false;
    });
    if (t == EraseTool.handwriting) _handwriting();
    if (t == EraseTool.text) _defaultTextBox();
  }

  void _defaultTextBox() {
    final r = raster;
    if (r == null) return;
    setState(() => _box = Rect.fromCenter(center: Offset(r.w / 2, r.h / 2), width: r.w * .6, height: r.h * .08));
  }

  @override
  Future<void> showPage(int index) async {
    _strokes.clear();
    _box = null;
    await super.showPage(index);
    if (_tool == EraseTool.text) _defaultTextBox();
  }

  // ------------------------------------------------------------ actions

  Future<void> _handwriting() async {
    final n = await runEdit('Removing handwriting', (r) async => r.removeHandwriting());
    if (!mounted) return;
    editorToast((n ?? 0) > 0 ? 'Handwriting erased' : 'No handwriting found on this page');
    setState(() => _tool = EraseTool.pen);
  }

  Future<void> _penStroke(List<Offset> pts) async {
    final radius = math.max(1.0, _penSize / 2 * _k);
    await runEdit('Erasing', quiet: true, (r) async {
      final (rect, mask) = PageRaster.brushMask(pts, radius);
      r.fillPaper(rect, mask: mask);
      return 1;
    });
  }

  Future<void> _remove() async {
    switch (_tool) {
      case EraseTool.magic:
        if (_strokes.isEmpty) return;
        final radius = math.max(1.0, _magicSize / 2 * _k);
        final strokes = [..._strokes];
        setState(_strokes.clear);
        Rect? area;
        for (final st in strokes) {
          for (final q in st) {
            final d = Rect.fromCircle(center: q, radius: radius);
            area = area == null ? d : area.expandToInclude(d);
          }
        }
        final ai = _ai && _aiReady;
        await runEdit('AI is removing content', target: area, (r) async {
          for (final s in strokes) {
            final (rect, mask) = PageRaster.brushMask(s, radius);
            if (ai) {
              await r.eraseAi(rect, LamaService.instance.run, mask: mask, threshold: 16);
            } else {
              r.eraseInk(rect, mask: mask, threshold: 16);
            }
          }
          return strokes.length;
        });
        if (mounted) editorToast('Processing complete');
      case EraseTool.rect:
      case EraseTool.text:
        final b = _box;
        if (b == null) return;
        setState(() => _box = null);
        final text = _tool == EraseTool.text;
        final ai = _ai && _aiReady;
        await runEdit(text ? 'Removing text' : 'Removing content', target: b, (r) async {
          if (ai) {
            // text: only the letters are repainted; rectangle: everything in the box
            await r.eraseAi(b, LamaService.instance.run, threshold: text ? 26 : 14, whole: !text);
          } else if (text) {
            r.eraseInk(b, threshold: 26);
          } else {
            // remove everything inside, keep the paper's tone
            r.eraseInk(b, threshold: 14);
          }
          return 1;
        });
        if (mounted) editorToast('Processing complete');
        if (text) {
          _textBoxMoved = false;
          _defaultTextBox();
        }
      default:
    }
  }

  void _cancel() => setState(() {
        _strokes.clear();
        _box = null;
        _textBoxMoved = false;
        if (_tool == EraseTool.text) _defaultTextBox();
      });

  // ------------------------------------------------------------ gestures

  Rect _screenBox(Rect b) =>
      Rect.fromLTRB(_fit.left + b.left / _k, _fit.top + b.top / _k, _fit.left + b.right / _k, _fit.top + b.bottom / _k);

  // one finger: the tool; two fingers: zoom and move the page
  bool _zooming = false;
  bool _drawing = false;

  void _scaleStart(ScaleStartDetails d) {
    zoomStart(d.localFocalPoint);
    if (d.pointerCount >= 2) {
      _zooming = true;
      return;
    }
    _zooming = false;
    _drawing = true;
    _panStart(d.localFocalPoint);
  }

  void _scaleUpdate(ScaleUpdateDetails d) {
    if (d.pointerCount >= 2 || _zooming) {
      if (_drawing) {
        // a second finger came down: this was a zoom, not a stroke
        _drawing = false;
        setState(() {
          if ((_tool == EraseTool.pen || _tool == EraseTool.magic) && _strokes.isNotEmpty) _strokes.removeLast();
          if (_tool == EraseTool.rect || _tool == EraseTool.text) _box = _boxStart;
        });
        _drag = _BoxDrag.none;
        zoomStart(d.localFocalPoint);
      }
      _zooming = true;
      zoomUpdate(d.scale, d.localFocalPoint);
      return;
    }
    if (_drawing) _panUpdate(d.localFocalPoint);
  }

  void _scaleEnd(ScaleEndDetails d) {
    if (_drawing) _panEnd();
    _drawing = false;
    if (d.pointerCount == 0) _zooming = false;
  }

  void _panStart(Offset local) {
    if (busy != null || raster == null) return;
    final pt = _toRaster(local);
    switch (_tool) {
      case EraseTool.pen:
      case EraseTool.magic:
        setState(() => _strokes.add([pt]));
      case EraseTool.rect:
      case EraseTool.text:
        final b = _box;
        if (b != null) {
          final sb = _screenBox(b);
          if ((local - sb.bottomRight).distance < 28) {
            _drag = _BoxDrag.resize;
          } else if (sb.inflate(8).contains(local)) {
            _drag = _BoxDrag.move;
          } else {
            _drag = _BoxDrag.create;
          }
        } else {
          _drag = _BoxDrag.create;
        }
        _dragStart = pt;
        _boxStart = b;
        if (_drag == _BoxDrag.create) setState(() => _box = Rect.fromPoints(pt, pt));
      default:
    }
  }

  void _panUpdate(Offset local) {
    if (busy != null || raster == null) return;
    final r = raster!;
    final pt = _toRaster(local);
    final bounds = Rect.fromLTWH(0, 0, r.w.toDouble(), r.h.toDouble());
    switch (_tool) {
      case EraseTool.pen:
      case EraseTool.magic:
        if (_strokes.isNotEmpty) setState(() => _strokes.last.add(pt));
      case EraseTool.rect:
      case EraseTool.text:
        final s = _dragStart;
        if (s == null) return;
        setState(() {
          _textBoxMoved = true;
          switch (_drag) {
            case _BoxDrag.create:
              _box = Rect.fromPoints(s, pt).intersect(bounds);
            case _BoxDrag.move:
              var nb = _boxStart!.shift(pt - s);
              nb = nb.shift(Offset(
                math.max(0, -nb.left) - math.max(0, nb.right - r.w),
                math.max(0, -nb.top) - math.max(0, nb.bottom - r.h),
              ));
              _box = nb;
            case _BoxDrag.resize:
              final b0 = _boxStart!;
              _box = Rect.fromLTRB(b0.left, b0.top, math.max(b0.left + 12 * _k, b0.right + pt.dx - s.dx),
                      math.max(b0.top + 12 * _k, b0.bottom + pt.dy - s.dy))
                  .intersect(bounds);
            case _BoxDrag.none:
          }
        });
      default:
    }
  }

  void _panEnd() {
    if (_tool == EraseTool.pen && _strokes.isNotEmpty) {
      final s = _strokes.removeLast();
      _penStroke(s);
    }
    if ((_tool == EraseTool.rect || _tool == EraseTool.text) && _box != null) {
      final b = _box!;
      if (b.width < 6 * _k || b.height < 6 * _k) setState(() => _box = _boxStart);
    }
    _drag = _BoxDrag.none;
    _dragStart = null;
  }

  // ------------------------------------------------------------ UI

  String get _hint => switch (_tool) {
        EraseTool.pen => 'Paint over what you want to erase',
        EraseTool.rect => 'Drag to draw a box around the content to erase',
        EraseTool.magic => 'Swipe to erase with your finger',
        EraseTool.handwriting => 'Removes handwriting in one tap',
        EraseTool.text =>
          _textBoxMoved ? 'Drag to remove text and preserve the background' : 'Drag the box to select the text to erase',
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final pending = (_tool == EraseTool.magic && _strokes.isNotEmpty) ||
        ((_tool == EraseTool.rect || _tool == EraseTool.text) && _box != null);
    return guard(Scaffold(
      backgroundColor: scheme.surfaceContainerLow,
      body: doc == null
          ? loading()
          : SafeArea(
              child: Column(
                children: [
                  Row(
                    children: [
                      pager(),
                      const Spacer(),
                      IconButton(
                          tooltip: 'Undo',
                          icon: const Icon(Icons.undo),
                          onPressed: undoStack.isEmpty || busy != null ? null : undoAction),
                      IconButton(
                          tooltip: 'Redo',
                          icon: const Icon(Icons.redo),
                          onPressed: redoStack.isEmpty || busy != null ? null : redoAction),
                      Listener(
                        onPointerDown: (_) => setComparing(true),
                        onPointerUp: (_) => setComparing(false),
                        onPointerCancel: (_) => setComparing(false),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Icon(Icons.compare, color: comparing ? scheme.primary : null),
                        ),
                      ),
                    ],
                  ),
                  Expanded(
                    child: LayoutBuilder(builder: (context, c) {
                      final area = Size(c.maxWidth - 24, c.maxHeight - 8);
                      _fit = zoomed(fitRect(area).shift(const Offset(12, 4)), c.biggest);
                      return Stack(
                        fit: StackFit.expand,
                        clipBehavior: Clip.hardEdge,
                        children: [
                          if (image != null)
                            pagePicture(_fit,
                                overlay: _EraseOverlay(
                                  strokes: _strokes,
                                  radius: (_tool == EraseTool.pen ? _penSize : _magicSize) / 2,
                                  k: 1 / _k,
                                  magic: _tool == EraseTool.magic,
                                  accent: scheme.primary,
                                  box: _box,
                                )),
                          Positioned.fill(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onScaleStart: _scaleStart,
                              onScaleUpdate: _scaleUpdate,
                              onScaleEnd: _scaleEnd,
                            ),
                          ),
                          if (_box != null && busy == null) ..._boxButtons(_screenBox(_box!), scheme),
                          if (comparing)
                            Positioned(
                              top: 8,
                              left: 0,
                              right: 0,
                              child: Center(
                                child: Chip(label: const Text('Original'), backgroundColor: scheme.inverseSurface,
                                    labelStyle: TextStyle(color: scheme.onInverseSurface)),
                              ),
                            ),
                          zoomBadge(),
                          ...busyLayers(_fit),
                        ],
                      );
                    }),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 2),
                    child: Text(_hint, style: Theme.of(context).textTheme.bodySmall),
                  ),
                  _options(scheme, pending),
                  _toolRow(scheme),
                  const Divider(height: 1),
                  Row(
                    children: [
                      IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.of(context).maybePop()),
                      const Expanded(
                        child: Text('Smart Erase', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w600)),
                      ),
                      IconButton(
                        icon: Icon(Icons.check, color: scheme.primary),
                        onPressed: busy == null ? save : null,
                      ),
                    ],
                  ),
                ],
              ),
            ),
    ));
  }

  List<Widget> _boxButtons(Rect sb, ColorScheme scheme) => [
        Positioned(
          left: sb.right - 12,
          top: sb.top - 12,
          child: GestureDetector(
            onTap: _cancel,
            child: const CircleAvatar(radius: 12, backgroundColor: Color(0xFFE53935), child: Icon(Icons.close, size: 14, color: Colors.white)),
          ),
        ),
        Positioned(
          left: sb.right - 11,
          top: sb.bottom - 11,
          child: IgnorePointer(
            child: CircleAvatar(
                radius: 11,
                backgroundColor: scheme.primary,
                child: const Icon(Icons.open_in_full, size: 12, color: Colors.white)),
          ),
        ),
      ];

  Widget _options(ColorScheme scheme, bool pending) {
    final actions = Row(children: [
      FilterChip(
        avatar: Icon(Icons.auto_awesome, size: 16, color: _ai ? scheme.onPrimary : scheme.primary),
        label: const Text('AI'),
        selected: _ai,
        showCheckmark: false,
        selectedColor: scheme.primary,
        labelStyle: TextStyle(color: _ai ? scheme.onPrimary : null),
        tooltip: 'AI eraser: fills from the surroundings',
        onSelected: busy == null ? _toggleAi : null,
      ),
      const SizedBox(width: 10),
      Expanded(child: OutlinedButton(onPressed: pending ? _cancel : null, child: const Text('Cancel'))),
      const SizedBox(width: 12),
      Expanded(child: FilledButton(onPressed: pending && busy == null ? _remove : null, child: const Text('Remove'))),
    ]);
    Widget slider(double v, double max, ValueChanged<double> on) => Row(children: [
          const Text('Size', style: TextStyle(fontSize: 12)),
          Expanded(child: Slider(value: v, min: 0, max: max, onChanged: (x) => setState(() => on(x)))),
          SizedBox(width: 28, child: Text('${v.round()}', style: const TextStyle(fontSize: 12))),
        ]);
    final child = switch (_tool) {
      EraseTool.pen => Row(children: [
          for (final s in const [8.0, 20.0, 40.0])
            GestureDetector(
              onTap: () => setState(() => _penSize = s),
              child: Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: (_penSize - s).abs() < .5 ? scheme.primary : Colors.transparent, width: 2),
                ),
                child: Container(
                    width: 6 + s / 3, height: 6 + s / 3, decoration: BoxDecoration(color: scheme.onSurface, shape: BoxShape.circle)),
              ),
            ),
          Expanded(child: slider(_penSize, 65, (x) => _penSize = x)),
        ]),
      EraseTool.magic => Column(mainAxisSize: MainAxisSize.min, children: [slider(_magicSize, 30, (x) => _magicSize = x), actions]),
      EraseTool.rect || EraseTool.text => actions,
      EraseTool.handwriting => OutlinedButton.icon(
          onPressed: busy == null ? _handwriting : null, icon: const Icon(Icons.refresh), label: const Text('Run again')),
    };
    return Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: child);
  }

  Widget _toolRow(ColorScheme scheme) => SizedBox(
        height: 62,
        child: Row(
          children: [
            for (final t in EraseTool.values)
              Expanded(
                child: InkWell(
                  onTap: busy == null ? () => _pick(t) : null,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(t.icon, color: t == _tool ? scheme.primary : null),
                      const SizedBox(height: 3),
                      Text(t.label,
                          maxLines: 1,
                          style: TextStyle(fontSize: 11, color: t == _tool ? scheme.primary : null)),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
}

class _EraseOverlay extends CustomPainter {
  _EraseOverlay(
      {required this.strokes, required this.radius, required this.k, required this.magic, required this.accent, this.box});
  final Color accent;
  final List<List<Offset>> strokes;
  final double radius; // screen px
  final double k; // raster px -> screen px
  final bool magic;
  final Rect? box;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = magic ? accent.withValues(alpha: .5) : const Color(0xCCFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = math.max(1, radius * 2);
    for (final s in strokes) {
      if (s.isEmpty) continue;
      final path = Path()..moveTo(s.first.dx * k, s.first.dy * k);
      for (final q in s.skip(1)) {
        path.lineTo(q.dx * k, q.dy * k);
      }
      if (s.length == 1) path.lineTo(s.first.dx * k + .1, s.first.dy * k);
      canvas.drawPath(path, paint);
    }
    final b = box;
    if (b != null) {
      final r = Rect.fromLTRB(b.left * k, b.top * k, b.right * k, b.bottom * k);
      canvas.drawRect(r, Paint()..color = accent.withValues(alpha: .13));
      canvas.drawRect(
          r,
          Paint()
            ..color = accent
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6);
    }
  }

  @override
  bool shouldRepaint(_EraseOverlay old) => true;
}
