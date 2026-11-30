import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../services/file_service.dart';
import '../../services/page_decor.dart';
import '../../services/pdf_open.dart';
import '../../services/pdfbox_service.dart';
import '../../widgets/result_actions.dart';
import '../../widgets/tool_widgets.dart';
import 'tool_base.dart';

/// Page numbers and a text watermark on every page. The original page
/// content stays vector; the additions are drawn on top.
class PageNumbersPage extends StatefulWidget {
  const PageNumbersPage({required this.path, required this.name, this.watermarkFirst = false, super.key});
  final String path;
  final String name;

  /// Opened as "Watermark": watermark on, numbers off.
  final bool watermarkFirst;

  @override
  State<PageNumbersPage> createState() => _PageNumbersPageState();
}

class _PageNumbersPageState extends PdfToolState<PageNumbersPage> {
  @override
  String get path => widget.path;
  @override
  String get name => widget.name;

  late PageDecor _d = widget.watermarkFirst ? const PageDecor(numbers: false, watermark: true) : const PageDecor();
  late final _wmText = TextEditingController(text: _d.watermarkText);
  int _preview = 0;
  Uint8List? _result;

  static const _colors = [
    Color(0xFF222222),
    Color(0xFF757575),
    Color(0xFFD32F2F),
    Color(0xFF1565C0),
    Color(0xFF2E7D32),
    Color(0xFF6A1B9A),
  ];

  @override
  void dispose() {
    _wmText.dispose();
    super.dispose();
  }

  void _set(PageDecor d) => setState(() {
        _d = d;
        _result = null;
      });

  Future<void> _apply() async {
    FocusScope.of(context).unfocus();
    final doc = this.doc!;
    if (_d.isEmpty) return;
    final bytes = await runWithProgress(context, 'Adding to pages', (update) async {
      final dir = Directory(p.join((await getTemporaryDirectory()).path, 'decor_${DateTime.now().millisecondsSinceEpoch}'))
        ..createSync(recursive: true);
      try {
        final stamps = <int, String>{};
        final n = doc.pages.length;
        for (var i = 0; i < n; i++) {
          update('Page ${i + 1} of $n', (i + 1) / (n + 1));
          final pg = doc.pages[i];
          if (_d.labelFor(i, n) == null && !_d.watermark) continue;
          final png = await _d.render(pg.width, pg.height, i, n);
          final f = File(p.join(dir.path, '$i.png'));
          await f.writeAsBytes(png);
          stamps[i] = f.path;
        }
        update('Saving…', null);
        return await PdfBoxService.stamp(input: path, stamps: stamps, password: knownPassword(path));
      } finally {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });
    if (bytes != null && mounted) setState(() => _result = bytes);
  }

  Widget _previewBox(PdfDocument doc) {
    final i = _preview.clamp(0, doc.pages.length - 1);
    final pg = doc.pages[i];
    return Column(
      children: [
        SizedBox(
          height: 300,
          child: Center(
            child: AspectRatio(
              aspectRatio: pg.width / pg.height,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                  boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 4)],
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    PdfPageView(key: ValueKey(i), document: doc, pageNumber: i + 1, maximumDpi: 80),
                    CustomPaint(painter: _DecorPainter(_d, i, doc.pages.length)),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (doc.pages.length > 1)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(icon: const Icon(Icons.chevron_left), onPressed: i > 0 ? () => setState(() => _preview = i - 1) : null),
              Text('Preview: page ${i + 1} of ${doc.pages.length}'),
              IconButton(
                  icon: const Icon(Icons.chevron_right),
                  onPressed: i < doc.pages.length - 1 ? () => setState(() => _preview = i + 1) : null),
            ],
          ),
      ],
    );
  }

  Widget _colorRow(Color current, ValueChanged<Color> onPick) => Wrap(
        spacing: 8,
        children: [
          for (final c in _colors)
            GestureDetector(
              onTap: () => onPick(c),
              child: CircleAvatar(
                radius: 15,
                backgroundColor: c == current ? Theme.of(context).colorScheme.primary : Colors.transparent,
                child: CircleAvatar(radius: 12, backgroundColor: c),
              ),
            ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final doc = this.doc;
    final scheme = Theme.of(context).colorScheme;
    final outName = '${FileService.withoutExtension(widget.name)}_${_d.watermark && !_d.numbers ? 'watermark' : 'numbered'}.pdf';
    return Scaffold(
      appBar: AppBar(title: const Text('Page numbers & watermark')),
      body: doc == null
          ? loading()
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
              children: [
                _previewBox(doc),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.format_list_numbered),
                  title: const Text('Page numbers', style: TextStyle(fontWeight: FontWeight.w600)),
                  value: _d.numbers,
                  onChanged: (v) => _set(_d.copyWith(numbers: v)),
                ),
                if (_d.numbers) ...[
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final f in NumberFormatStyle.values)
                        ChoiceChip(label: Text(f.example), selected: _d.format == f, onSelected: (_) => _set(_d.copyWith(format: f))),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text('Position'),
                  const SizedBox(height: 6),
                  _PositionPicker(value: _d.position, onChanged: (v) => _set(_d.copyWith(position: v))),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Text('Size'),
                      const SizedBox(width: 12),
                      SegmentedButton<double>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(value: .75, label: Text('S')),
                          ButtonSegment(value: 1, label: Text('M')),
                          ButtonSegment(value: 1.35, label: Text('L')),
                        ],
                        selected: {_d.numberSize},
                        onSelectionChanged: (s) => _set(_d.copyWith(numberSize: s.first)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _colorRow(_d.numberColor, (c) => _set(_d.copyWith(numberColor: c))),
                  Row(
                    children: [
                      const Text('Start at'),
                      IconButton(
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: _d.start > 1 ? () => _set(_d.copyWith(start: _d.start - 1)) : null),
                      Text('${_d.start}', style: const TextStyle(fontWeight: FontWeight.w600)),
                      IconButton(icon: const Icon(Icons.add_circle_outline), onPressed: () => _set(_d.copyWith(start: _d.start + 1))),
                    ],
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('No number on the first page (cover)'),
                    value: _d.skipFirst,
                    onChanged: (v) => _set(_d.copyWith(skipFirst: v == true)),
                  ),
                ],
                const Divider(height: 24),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.branding_watermark_outlined),
                  title: const Text('Watermark', style: TextStyle(fontWeight: FontWeight.w600)),
                  value: _d.watermark,
                  onChanged: (v) => _set(_d.copyWith(watermark: v)),
                ),
                if (_d.watermark) ...[
                  TextField(
                    controller: _wmText,
                    decoration: const InputDecoration(labelText: 'Watermark text', border: OutlineInputBorder()),
                    onChanged: (v) => _set(_d.copyWith(watermarkText: v)),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final t in const ['CONFIDENTIAL', 'COPY', 'DRAFT', 'SAMPLE', 'ORIGINAL'])
                        ActionChip(label: Text(t), onPressed: () {
                          _wmText.text = t;
                          _set(_d.copyWith(watermarkText: t));
                        }),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _colorRow(_d.watermarkColor, (c) => _set(_d.copyWith(watermarkColor: c))),
                  Row(children: [
                    const SizedBox(width: 80, child: Text('Opacity')),
                    Expanded(
                      child: Slider(
                        value: _d.watermarkOpacity,
                        min: .06,
                        max: .6,
                        onChanged: (v) => _set(_d.copyWith(watermarkOpacity: v)),
                      ),
                    ),
                  ]),
                  Row(children: [
                    const SizedBox(width: 80, child: Text('Size')),
                    Expanded(
                      child: Slider(
                        value: _d.watermarkSize,
                        min: .4,
                        max: 1.8,
                        onChanged: (v) => _set(_d.copyWith(watermarkSize: v)),
                      ),
                    ),
                  ]),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Diagonal'),
                    value: _d.diagonal,
                    onChanged: (v) => _set(_d.copyWith(diagonal: v)),
                  ),
                ],
                if (_result != null) ...[
                  const SizedBox(height: 12),
                  ResultActions(bytes: _result!, fileName: outName),
                ],
              ],
            ),
      bottomNavigationBar: doc == null || _result != null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: scheme.primary),
                  icon: const Icon(Icons.check),
                  label: Text('Apply to ${doc.pages.length} page${doc.pages.length == 1 ? '' : 's'}'),
                  onPressed: _d.isEmpty ? null : _apply,
                ),
              ),
            ),
    );
  }
}

class _DecorPainter extends CustomPainter {
  _DecorPainter(this.d, this.index, this.count);
  final PageDecor d;
  final int index, count;
  @override
  void paint(Canvas canvas, Size size) => d.paint(canvas, size, index, count);
  @override
  bool shouldRepaint(_DecorPainter o) => o.d != d || o.index != index || o.count != count;
}

/// Six spots on a little page: top/bottom × left/center/right.
class _PositionPicker extends StatelessWidget {
  const _PositionPicker({required this.value, required this.onChanged});
  final DecorPosition value;
  final ValueChanged<DecorPosition> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget spot(DecorPosition pos) => Expanded(
          child: InkWell(
            onTap: () => onChanged(pos),
            child: Container(
              height: 30,
              alignment: switch (pos) {
                DecorPosition.topLeft || DecorPosition.bottomLeft => Alignment.centerLeft,
                DecorPosition.topCenter || DecorPosition.bottomCenter => Alignment.center,
                _ => Alignment.centerRight,
              },
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Container(
                width: 22,
                height: 10,
                decoration: BoxDecoration(
                  color: pos == value ? scheme.primary : scheme.outlineVariant,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ),
        );
    return Center(
      child: Container(
        width: 170,
        decoration: BoxDecoration(border: Border.all(color: scheme.outline), borderRadius: BorderRadius.circular(6)),
        child: Column(
          children: [
            Row(children: [spot(DecorPosition.topLeft), spot(DecorPosition.topCenter), spot(DecorPosition.topRight)]),
            const SizedBox(height: 70),
            Row(children: [spot(DecorPosition.bottomLeft), spot(DecorPosition.bottomCenter), spot(DecorPosition.bottomRight)]),
          ],
        ),
      ),
    );
  }
}
