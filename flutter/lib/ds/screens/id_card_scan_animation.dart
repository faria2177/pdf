import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// ID card Front + Back scan-এর পর processing চলার সময় দেখানো animation.
///
/// দুটো কার্ড (Front ও Back) একে অপরের চারপাশে অর্ধবৃত্তে ঘুরে জায়গা বদলায়,
/// পেছনে teal রঙের ring ঘুরতে থাকে এবং ripple ছড়িয়ে পড়ে।
/// শুধুই visual; crop/enhance-এর কোনো logic বদলায় না।
class IdCardScanAnimation extends StatefulWidget {
  const IdCardScanAnimation({super.key});

  @override
  State<IdCardScanAnimation> createState() => _IdCardScanAnimationState();
}

class _IdCardScanAnimationState extends State<IdCardScanAnimation>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 3600))
    ..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  static double _seg(double t, double a, double b) =>
      Curves.easeInOutCubic.transform(((t - a) / (b - a)).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xCC000000),
      child: LayoutBuilder(builder: (context, c) {
        var cw = c.maxWidth * .56;
        var ch = cw / 1.586;
        if (ch > c.maxHeight * .22) {
          ch = c.maxHeight * .22;
          cw = ch * 1.586;
        }
        final ring = cw * 1.7;
        return Center(
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              final t = _c.value;
              // 0 -> 2 : দুইবার অর্ধবৃত্ত ঘোরা, শেষে আবার শুরুর জায়গায়
              final swap = _seg(t, 0, .4) + _seg(t, .5, .9);
              final base = math.pi / 2 + math.pi * swap;

              final cards = <(double, Widget)>[];
              for (var i = 0; i < 2; i++) {
                final a = base + math.pi * i;
                final depth = math.sin(a); // 1 = সামনে, -1 = পেছনে
                final k = (depth + 1) / 2;
                cards.add((
                  depth,
                  Transform.translate(
                    offset: Offset(math.cos(a) * cw * .42, -depth * ch * .26),
                    child: Transform.scale(
                      scale: .88 + .14 * k,
                      child: Opacity(
                        opacity: .5 + .5 * k,
                        child: SizedBox(
                          width: cw,
                          height: ch,
                          child: CustomPaint(
                              painter: _CardPainter(back: i == 1, glow: k)),
                        ),
                      ),
                    ),
                  ),
                ));
              }
              cards.sort((a, b) => a.$1.compareTo(b.$1));

              return SizedBox(
                width: ring,
                height: ring,
                child: Stack(alignment: Alignment.center, children: [
                  CustomPaint(
                      size: Size(ring, ring), painter: _RingPainter(t)),
                  for (final card in cards) card.$2,
                ]),
              );
            },
          ),
        );
      }),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final r = size.width / 2 - 6;

    // ripple: ভেতর থেকে বাইরে ছড়িয়ে মিলিয়ে যায় (দুইবার প্রতি loop-এ)
    for (var i = 0; i < 2; i++) {
      final p = (t * 2 + i * .5) % 1.0;
      canvas.drawCircle(
        center,
        r * (.55 + .45 * p),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = dsTeal.withValues(alpha: .35 * (1 - p)),
      );
    }

    // হালকা ring
    canvas.drawCircle(
      center,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = dsTeal.withValues(alpha: .16),
    );

    // ঘুরন্ত arc (comet-এর মতো লেজ)
    final rect = Rect.fromCircle(center: center, radius: r);
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(t * 2 * math.pi * 2);
    canvas.translate(-center.dx, -center.dy);
    canvas.drawArc(
      rect,
      0,
      math.pi * 1.1,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          startAngle: 0,
          endAngle: math.pi * 1.1,
          colors: [dsTeal.withValues(alpha: 0), dsTeal, Colors.white],
          stops: const [0, .8, 1],
        ).createShader(rect),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.t != t;
}

class _CardPainter extends CustomPainter {
  _CardPainter({required this.back, required this.glow});
  final bool back;
  final double glow; // 0..1, সামনের কার্ডে বেশি

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final r =
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12));

    // glow (সামনের কার্ডে বেশি)
    canvas.drawRRect(
      r,
      Paint()
        ..color = dsTeal.withValues(alpha: .45 * glow)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 14),
    );
    canvas.drawRRect(
      r,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF244850), Color(0xFF12262B)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawRRect(
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = dsTeal.withValues(alpha: .5 + .4 * glow),
    );

    final hint = Paint()..color = Colors.white.withValues(alpha: .18);
    RRect box(double x, double y, double bw, double bh, [double rad = 3]) =>
        RRect.fromRectAndRadius(
            Rect.fromLTWH(w * x, h * y, w * bw, h * bh), Radius.circular(rad));

    if (!back) {
      canvas.drawRRect(box(.07, .24, .24, .56, 4), hint);
      for (var i = 0; i < 4; i++) {
        canvas.drawRRect(box(.38, .26 + i * .14, i.isEven ? .5 : .38, .06), hint);
      }
    } else {
      canvas.drawRRect(box(0, .1, 1, .16, 0), hint);
      for (var i = 0; i < 3; i++) {
        canvas.drawRRect(box(.07, .36 + i * .12, i == 2 ? .4 : .7, .05), hint);
      }
      final bar = Paint()..color = Colors.white.withValues(alpha: .3);
      for (var i = 0; i < 26; i++) {
        canvas.drawRect(
            Rect.fromLTWH(w * .07 + i * w * .034, h * .74,
                (i % 3 + 1) * w * .005, h * .16),
            bar);
      }
    }
  }

  @override
  bool shouldRepaint(_CardPainter old) =>
      old.back != back || old.glow != glow;
}
