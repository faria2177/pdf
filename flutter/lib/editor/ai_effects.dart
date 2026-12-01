import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Full-screen "AI is analyzing" card: dimmed page, a glowing ring that turns
/// around a sparkle, and a soft light rising from the bottom (in app colours).
class AnalyzingOverlay extends StatefulWidget {
  const AnalyzingOverlay({required this.label, super.key});
  final String label;

  @override
  State<AnalyzingOverlay> createState() => _AnalyzingOverlayState();
}

class _AnalyzingOverlayState extends State<AnalyzingOverlay> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final t = _c.value;
        final pulse = .5 + .5 * math.sin(t * math.pi * 2);
        return Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withValues(alpha: .45),
                Colors.black.withValues(alpha: .5),
                Color.lerp(s.primary, s.tertiary, pulse)!.withValues(alpha: .55),
              ],
              stops: const [0, .62, 1],
            ),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 76,
                  height: 76,
                  child: Stack(alignment: Alignment.center, children: [
                    Transform.rotate(
                      angle: t * math.pi * 2,
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: SweepGradient(colors: [s.primary, s.tertiary, s.inversePrimary, s.primary]),
                          boxShadow: [BoxShadow(color: s.primary.withValues(alpha: .5), blurRadius: 18 + 8 * pulse)],
                        ),
                      ),
                    ),
                    Container(
                      width: 62,
                      height: 62,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: s.surface),
                    ),
                    Transform.scale(
                      scale: .9 + .15 * pulse,
                      child: Icon(Icons.auto_awesome, size: 30, color: s.primary),
                    ),
                  ]),
                ),
                const SizedBox(height: 16),
                Text(widget.label, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w500)),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// "AI is processing": the page dims, a light sweeps along [target] (the
/// line being changed) and a small pill with a spinner sits above it.
class ProcessingOverlay extends StatefulWidget {
  const ProcessingOverlay({required this.target, required this.label, super.key});
  final Rect target; // in the overlay's coordinates
  final String label;

  @override
  State<ProcessingOverlay> createState() => _ProcessingOverlayState();
}

class _ProcessingOverlayState extends State<ProcessingOverlay> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final r = widget.target;
    return LayoutBuilder(builder: (context, c) {
      final pillTop = r.top - 34 < 4 ? r.bottom + 6 : r.top - 34;
      return Stack(children: [
        Positioned.fill(child: ColoredBox(color: Colors.black.withValues(alpha: .38))),
        // the line itself stays bright, with a sweeping light over it
        Positioned.fromRect(
          rect: r.inflate(3),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: AnimatedBuilder(
              animation: _c,
              builder: (context, _) => DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: .35),
                  gradient: LinearGradient(
                    begin: Alignment(-1 + 2.6 * _c.value - .8, 0),
                    end: Alignment(-1 + 2.6 * _c.value + .2, 0),
                    colors: [
                      Colors.transparent,
                      s.inversePrimary.withValues(alpha: .75),
                      s.primary.withValues(alpha: .45),
                      Colors.transparent,
                    ],
                    stops: const [0, .45, .7, 1],
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: pillTop,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: s.inverseSurface.withValues(alpha: .92),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: s.inversePrimary),
                ),
                const SizedBox(width: 8),
                Text(widget.label, style: TextStyle(color: s.onInverseSurface, fontSize: 13)),
              ]),
            ),
          ),
        ),
      ]);
    });
  }
}

/// Small toasts drawn inside the editor: "Copied" (centre, with a tick) and
/// "Processing complete" (dark pill). Fade in and out.
class EditorToast extends StatelessWidget {
  const EditorToast({required this.text, this.check = false, super.key});
  final String text;
  final bool check;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 220),
      builder: (context, v, child) => Opacity(opacity: v, child: Transform.scale(scale: .92 + .08 * v, child: child)),
      child: Container(
        padding: check ? const EdgeInsets.fromLTRB(22, 16, 22, 14) : const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        decoration: BoxDecoration(
          color: s.inverseSurface.withValues(alpha: .94),
          borderRadius: BorderRadius.circular(check ? 12 : 8),
        ),
        child: check
            ? Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.check_rounded, color: s.inversePrimary, size: 30),
                const SizedBox(height: 4),
                Text(text, style: TextStyle(color: s.onInverseSurface, fontSize: 13)),
              ])
            : Text(text, style: TextStyle(color: s.onInverseSurface, fontSize: 14)),
      ),
    );
  }
}
