import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../widgets/dialogs.dart';

/// A rubber-stamp look: bold word in a double border, optional date line.
class StampSpec {
  const StampSpec(this.text, this.color, {this.withDate = true});
  final String text;
  final Color color;
  final bool withDate;
}

const stampPresets = [
  StampSpec('APPROVED', Color(0xFF2E7D32)),
  StampSpec('PAID', Color(0xFF2E7D32)),
  StampSpec('RECEIVED', Color(0xFF1565C0)),
  StampSpec('VERIFIED', Color(0xFF1565C0)),
  StampSpec('REJECTED', Color(0xFFC62828)),
  StampSpec('CONFIDENTIAL', Color(0xFFC62828), withDate: false),
  StampSpec('ORIGINAL', Color(0xFF6A1B9A), withDate: false),
  StampSpec('COPY', Color(0xFF6A1B9A), withDate: false),
  StampSpec('DRAFT', Color(0xFF616161), withDate: false),
  StampSpec('URGENT', Color(0xFFE65100), withDate: false),
];

String stampDate(DateTime d) {
  const months = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];
  return '${d.day.toString().padLeft(2, '0')} ${months[d.month - 1]} ${d.year}';
}

/// Paints [s] into [size] (used for previews and the PNG).
void paintStamp(Canvas canvas, Size size, StampSpec s, {DateTime? date}) {
  final h = size.height;
  final outer = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(h * .12)).deflate(h * .04);
  final inner = outer.deflate(h * .07);
  final pen = Paint()
    ..color = s.color
    ..style = PaintingStyle.stroke;
  canvas.drawRRect(outer, pen..strokeWidth = h * .055);
  canvas.drawRRect(inner, pen..strokeWidth = h * .025);
  final dateText = s.withDate ? stampDate(date ?? DateTime.now()) : null;
  final word = TextPainter(
    text: TextSpan(
      text: s.text,
      style: TextStyle(color: s.color, fontWeight: FontWeight.w900, fontSize: h * (dateText == null ? .5 : .4), letterSpacing: h * .03),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  // shrink long words to fit
  final avail = inner.width - h * .2;
  final scale = word.width > avail ? avail / word.width : 1.0;
  final wordH = word.height * scale;
  final dateP = dateText == null
      ? null
      : (TextPainter(
          text: TextSpan(text: dateText, style: TextStyle(color: s.color, fontWeight: FontWeight.w700, fontSize: h * .17)),
          textDirection: TextDirection.ltr,
        )..layout());
  final total = wordH + (dateP == null ? 0 : dateP.height);
  var y = (size.height - total) / 2;
  canvas.save();
  canvas.translate((size.width - word.width * scale) / 2, y);
  canvas.scale(scale);
  word.paint(canvas, Offset.zero);
  canvas.restore();
  y += wordH;
  dateP?.paint(canvas, Offset((size.width - dateP.width) / 2, y));
}

/// Aspect (width / height) a stamp is drawn at.
double stampAspect(StampSpec s) => (s.text.length.clamp(4, 12) * .55 + 1.2) / (s.withDate ? 1.25 : 1);

/// The stamp as a transparent PNG.
Future<Uint8List> renderStamp(StampSpec s) async {
  const h = 240.0;
  final size = Size(h * stampAspect(s), h);
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  // slightly faded ink
  c.saveLayer(Offset.zero & size, Paint()..color = const Color(0xE6000000));
  paintStamp(c, size, s);
  c.restore();
  final img = await rec.endRecording().toImage(size.width.round(), size.height.round());
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return png!.buffer.asUint8List();
}

class _StampPainter extends CustomPainter {
  _StampPainter(this.s);
  final StampSpec s;
  @override
  void paint(Canvas canvas, Size size) => paintStamp(canvas, size, s);
  @override
  bool shouldRepaint(_StampPainter old) => old.s != s;
}

/// Sheet with the preset stamps and "Custom text…". Null when dismissed.
Future<StampSpec?> pickStamp(BuildContext context) {
  return showModalBottomSheet<StampSpec>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Stamps', style: Theme.of(sheet).textTheme.titleMedium),
            const SizedBox(height: 12),
            Flexible(
              child: GridView.count(
                shrinkWrap: true,
                crossAxisCount: 2,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 2.4,
                children: [
                  for (final s in stampPresets)
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => Navigator.pop(sheet, s),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: CustomPaint(painter: _StampPainter(s)),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: const Icon(Icons.edit_outlined),
              label: const Text('Custom text…'),
              onPressed: () async {
                final t = (await askText(sheet, title: 'Stamp text', hint: 'e.g. CHECKED, সত্যায়িত', okLabel: 'Use'))?.trim();
                if (t == null || t.isEmpty || !sheet.mounted) return;
                Navigator.pop(sheet, StampSpec(t.toUpperCase(), const Color(0xFF1565C0)));
              },
            ),
          ],
        ),
      ),
    ),
  );
}
