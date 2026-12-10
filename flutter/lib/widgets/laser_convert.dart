import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../services/pdf_open.dart';
import 'dialogs.dart';
import 'tool_widgets.dart';

/// Colour of the scanning laser.
const _laser = Color(0xFF2FD8B4);

/// How the conversion screen looks under the page.
enum LaserStyle {
  /// "Converting, please wait…" with Notify Me When Ready / Cancel.
  wait,

  /// A spinning AI ring over the page: "Converting with AI".
  ai,
}

/// Runs [task] behind a full-screen "scan" of the document: the page is
/// dimmed and a glowing laser sweeps down over it again and again, lighting
/// the text up as it passes. The task itself (and what is done with its
/// result) is exactly what it was with [runWithProgress].
///
/// Notify Me When Ready closes the screen and lets the task finish behind;
/// a message says when it is done. Cancel (or Back) drops the result.
Future<T?> runWithLaser<T>(
  BuildContext context,
  String title,
  Future<T> Function(ProgressUpdate update) task, {
  PdfDocument? doc,
  int pageNumber = 1,
  String? name,
  LaserStyle style = LaserStyle.wait,
}) async {
  final label = ValueNotifier<String>('Starting…');
  final value = ValueNotifier<double?>(null);
  final nav = Navigator.of(context, rootNavigator: true);
  var shown = true;
  var cancelled = false;
  var background = false;
  late final PageRouteBuilder<void> route;
  void close() {
    if (shown && route.isActive) nav.removeRoute(route);
    shown = false;
  }

  route = PageRouteBuilder<void>(
    opaque: true,
    transitionDuration: const Duration(milliseconds: 220),
    reverseTransitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (_, a, _) => FadeTransition(
      opacity: a,
      child: _LaserScreen(
        title: name ?? title,
        doc: doc,
        pageNumber: pageNumber,
        style: style,
        label: label,
        value: value,
        onNotify: () {
          background = true;
          close();
          if (context.mounted) toast(context, 'Working on it — we will tell you when it is ready');
        },
        onCancel: () {
          cancelled = true;
          close();
        },
      ),
    ),
  );
  nav.push(route).whenComplete(() => shown = false);
  try {
    final r = await task(ProgressUpdate(label, value));
    if (cancelled) return null;
    if (background && context.mounted) toast(context, '$title — ready');
    return r;
  } catch (e) {
    if (!cancelled && context.mounted) toast(context, '$e'.replaceFirst('Exception: ', ''));
    return null;
  } finally {
    close();
    // Let the closing fade use the notifiers before they go.
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      label.dispose();
      value.dispose();
    });
  }
}

class _LaserScreen extends StatefulWidget {
  const _LaserScreen({
    required this.title,
    required this.doc,
    required this.pageNumber,
    required this.style,
    required this.label,
    required this.value,
    required this.onNotify,
    required this.onCancel,
  });
  final String title;
  final PdfDocument? doc;
  final int pageNumber;
  final LaserStyle style;
  final ValueNotifier<String> label;
  final ValueNotifier<double?> value;
  final VoidCallback onNotify, onCancel;

  @override
  State<_LaserScreen> createState() => _LaserScreenState();
}

class _LaserScreenState extends State<_LaserScreen> with TickerProviderStateMixin {
  late final AnimationController _sweep =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 3000))..repeat();
  late final AnimationController _spin =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();
  ui.Image? _page;
  double _aspect = 842 / 595;
  final _sparks = _Spark.many(46);

  @override
  void initState() {
    super.initState();
    _render();
  }

  Future<void> _render() async {
    final d = widget.doc;
    if (d == null || d.pages.isEmpty) return;
    final p = d.pages[(widget.pageNumber - 1).clamp(0, d.pages.length - 1)];
    _aspect = p.height / p.width;
    const w = 900;
    final h = (w * _aspect).round();
    try {
      final r = await p.render(
          width: w, height: h, fullWidth: w.toDouble(), fullHeight: h.toDouble(), backgroundColor: 0xFFFFFFFF);
      if (r == null) return;
      final img = await r.createImage();
      r.dispose();
      if (!mounted) {
        img.dispose();
        return;
      }
      setState(() => _page = img);
    } catch (_) {
      // a plain white page then
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    _spin.dispose();
    _page?.dispose();
    super.dispose();
  }

  /// Laser front, as a share of the body height (null while resting).
  double? _front(double t) {
    const run = 0.6;
    if (t > run) return null;
    final u = Curves.easeInOutSine.transform(t / run);
    return -0.04 + u * 1.12;
  }

  Widget _pageImage(Rect r, {required bool lit}) {
    final img = _page;
    final child = img == null
        ? const ColoredBox(color: Colors.white)
        : RawImage(image: img, width: r.width, height: r.height, fit: BoxFit.fill, filterQuality: FilterQuality.medium);
    return ColorFiltered(colorFilter: lit ? _litText : _dimPage, child: child);
  }

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFF161718);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) widget.onCancel();
      },
      child: Scaffold(
        backgroundColor: bg,
        appBar: AppBar(
          backgroundColor: bg,
          foregroundColor: Colors.white,
          leading: IconButton(icon: const Icon(Icons.arrow_back), onPressed: widget.onCancel),
          titleSpacing: 0,
          title: Text(widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 17)),
        ),
        body: LayoutBuilder(builder: (context, c) {
          final cw = c.maxWidth, ch = c.maxHeight;
          final bottomRoom = widget.style == LaserStyle.wait ? 230.0 : 110.0;
          var pw = cw - 12;
          var ph = pw * _aspect;
          final maxH = ch - bottomRoom - 12;
          if (ph > maxH) {
            ph = maxH;
            pw = ph / _aspect;
          }
          final page = Rect.fromLTWH((cw - pw) / 2, 6, pw, ph);
          return AnimatedBuilder(
            animation: _sweep,
            builder: (context, _) {
              final f = _front(_sweep.value);
              final trail = ch * 0.2;
              final y = f == null ? null : f * ch;
              return Stack(children: [
                Positioned.fromRect(
                  rect: page,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      boxShadow: [BoxShadow(color: Color(0x66000000), blurRadius: 10)],
                    ),
                    child: _pageImage(page, lit: false),
                  ),
                ),
                // The text the laser has just passed glows in its colour.
                if (y != null)
                  Positioned.fromRect(
                    rect: page,
                    child: ClipRect(
                      clipper: _Band(y - page.top - trail, y - page.top),
                      child: ShaderMask(
                        blendMode: BlendMode.dstIn,
                        shaderCallback: (b) => ui.Gradient.linear(
                          Offset(0, y - page.top - trail),
                          Offset(0, y - page.top),
                          const [Color(0x00FFFFFF), Color(0xFFFFFFFF)],
                        ),
                        child: _pageImage(page, lit: true),
                      ),
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: page.bottom + 26,
                  child: _bottom(),
                ),
                if (widget.style == LaserStyle.ai)
                  Positioned(
                    left: page.left,
                    width: page.width,
                    top: page.center.dy - 60,
                    child: _AiBadge(spin: _spin),
                  ),
                if (y != null)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _LaserPainter(front: y, trail: trail, sparks: _sparks, tick: _sweep.value),
                      ),
                    ),
                  ),
              ]);
            },
          );
        }),
      ),
    );
  }

  Widget _bottom() {
    final progress = ValueListenableBuilder<String>(
      valueListenable: widget.label,
      builder: (_, v, _) => Text(v,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Color(0x99FFFFFF), fontSize: 12.5)),
    );
    if (widget.style == LaserStyle.ai) {
      return Column(children: [
        progress,
        const SizedBox(height: 10),
        TextButton(
          onPressed: widget.onCancel,
          style: TextButton.styleFrom(foregroundColor: Colors.white70),
          child: const Text('Cancel'),
        ),
      ]);
    }
    return Column(children: [
      const Text('Converting, please wait...', style: TextStyle(color: Colors.white, fontSize: 18)),
      const SizedBox(height: 4),
      progress,
      const SizedBox(height: 16),
      OutlinedButton(
        onPressed: widget.onNotify,
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white,
          side: const BorderSide(color: Colors.white70),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        ),
        child: const Text('Notify Me When Ready', style: TextStyle(fontSize: 16)),
      ),
      const SizedBox(height: 6),
      TextButton(
        onPressed: widget.onCancel,
        style: TextButton.styleFrom(foregroundColor: Colors.white),
        child: const Text('Cancel', style: TextStyle(fontSize: 16)),
      ),
    ]);
  }
}

/// Page shown grey and a little dark, like it is waiting under the scanner.
const _dimPage = ColorFilter.matrix(<double>[
  0.17, 0.33, 0.06, 0, 22, //
  0.17, 0.33, 0.06, 0, 22, //
  0.17, 0.34, 0.06, 0, 24, //
  0, 0, 0, 1, 0,
]);

/// Ink becomes laser-coloured, paper becomes see-through.
final _litText = ColorFilter.matrix(<double>[
  0, 0, 0, 0, (_laser.r * 255), //
  0, 0, 0, 0, (_laser.g * 255), //
  0, 0, 0, 0, (_laser.b * 255), //
  -0.3, -0.59, -0.11, 0, 255,
]);

class _Band extends CustomClipper<Rect> {
  _Band(this.top, this.bottom);
  final double top, bottom;
  @override
  Rect getClip(Size size) => Rect.fromLTRB(0, top, size.width, bottom);
  @override
  bool shouldReclip(_Band old) => old.top != top || old.bottom != bottom;
}

class _Spark {
  _Spark(this.x, this.depth, this.size, this.phase);
  final double x, depth, size, phase;
  static List<_Spark> many(int n) {
    final r = math.Random(7);
    return [
      for (var i = 0; i < n; i++) _Spark(r.nextDouble(), r.nextDouble(), 0.8 + r.nextDouble() * 1.6, r.nextDouble()),
    ];
  }
}

class _LaserPainter extends CustomPainter {
  _LaserPainter({required this.front, required this.trail, required this.sparks, required this.tick});
  final double front, trail, tick;
  final List<_Spark> sparks;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    // The glowing curtain behind the beam.
    final band = Rect.fromLTRB(0, front - trail, w, front);
    canvas.drawRect(
      band,
      Paint()
        ..shader = ui.Gradient.linear(band.topCenter, band.bottomCenter, [
          _laser.withValues(alpha: 0),
          _laser.withValues(alpha: .18),
          _laser.withValues(alpha: .62),
        ], const [0, .55, 1]),
    );
    // A soft spill just below the beam.
    final spill = Rect.fromLTRB(0, front, w, front + 10);
    canvas.drawRect(
      spill,
      Paint()
        ..shader = ui.Gradient.linear(spill.topCenter, spill.bottomCenter,
            [_laser.withValues(alpha: .45), _laser.withValues(alpha: 0)]),
    );
    // Sparkles drifting in the curtain.
    final dot = Paint();
    for (final s in sparks) {
      final y = front - trail * (0.05 + 0.9 * s.depth);
      final tw = 0.5 + 0.5 * math.sin((tick * 9 + s.phase) * math.pi * 2);
      dot.color = Colors.white.withValues(alpha: (0.25 + 0.6 * tw) * (1 - s.depth * .7));
      canvas.drawCircle(Offset(s.x * w, y), s.size * .6, dot);
    }
    // The beam: white hot in the middle, laser-coloured to the sides.
    final beam = Rect.fromLTRB(0, front - 1.5, w, front + 1.5);
    canvas.drawRect(
      beam.inflate(4),
      Paint()
        ..color = _laser.withValues(alpha: .55)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    canvas.drawRect(
      beam,
      Paint()
        ..shader = ui.Gradient.linear(beam.centerLeft, beam.centerRight, [
          _laser,
          Colors.white,
          Colors.white,
          _laser,
        ], const [0, .3, .7, 1]),
    );
  }

  @override
  bool shouldRepaint(_LaserPainter old) => old.front != front || old.tick != tick;
}

/// Spinning ring with a sparkle — "Converting with AI".
class _AiBadge extends StatelessWidget {
  const _AiBadge({required this.spin});
  final Animation<double> spin;

  @override
  Widget build(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        width: 74,
        height: 74,
        child: Stack(alignment: Alignment.center, children: [
          RotationTransition(
            turns: spin,
            child: CustomPaint(size: const Size(74, 74), painter: _RingPainter()),
          ),
          const Icon(Icons.auto_awesome, color: _laser, size: 30),
        ]),
      ),
      const SizedBox(height: 10),
      const Text('Converting with AI',
          style: TextStyle(
            color: Colors.white,
            fontSize: 17,
            shadows: [Shadow(color: Colors.black54, blurRadius: 6)],
          )),
    ]);
  }
}

class _RingPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    final c = r.center;
    canvas.drawCircle(c, size.width / 2 - 4, Paint()..color = const Color(0x55FFFFFF));
    canvas.drawCircle(
      c,
      size.width / 2 - 4,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round
        ..shader = ui.Gradient.sweep(c, const [
          Color(0x002FD8B4),
          Color(0xFF2FD8B4),
          Color(0xFF3D7BFF),
          Color(0xFFFFFFFF),
          Color(0x002FD8B4),
        ], const [0, .35, .65, .9, 1]),
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) => false;
}

/// The scanning look before a converter opens: the chosen document is shown
/// under the laser for a few seconds ("Converting with AI") while it is
/// opened and its text read, then the converter's own page follows.
/// False when the person backed out.
Future<bool> playLaserIntro(BuildContext context, {required String path, required String name}) async {
  PdfDocument? doc;
  try {
    doc = await openPdfDocument(context, path);
  } catch (_) {
    return true; // can't show the page: go straight on
  }
  if (!context.mounted) {
    await doc.dispose();
    return false;
  }
  final d = doc;
  final ok = await runWithLaser<bool>(context, name, (update) async {
    update('Reading the document…');
    final watch = Stopwatch()..start();
    // warm up what the converter will need anyway
    for (var i = 0; i < d.pages.length && i < 3; i++) {
      try {
        await d.pages[i].loadText();
      } catch (_) {}
    }
    update('Finding tables and text…');
    final left = const Duration(milliseconds: 3600) - watch.elapsed;
    if (left > Duration.zero) await Future<void>.delayed(left);
    return true;
  }, doc: d, name: name, style: LaserStyle.ai);
  await d.dispose();
  return ok == true;
}
