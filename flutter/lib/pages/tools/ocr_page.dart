import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../services/file_service.dart';
import '../../services/ocr_service.dart';
import '../../utils/office_writers.dart';
import '../../widgets/dialogs.dart';
import '../../widgets/ocr_language_picker.dart';
import '../../widgets/result_actions.dart';
import '../../widgets/tool_widgets.dart';
import 'pdf_to_word_page.dart' show docxMime;
import 'tool_base.dart';

enum OcrOutput { searchablePdf, text, word }

class OcrPage extends StatefulWidget {
  const OcrPage({required this.path, required this.name, super.key});
  final String path;
  final String name;

  @override
  State<OcrPage> createState() => _OcrPageState();
}

class _OcrPageState extends PdfToolState<OcrPage> {
  @override
  String get path => widget.path;
  @override
  String get name => widget.name;

  List<String> _langs = const ['eng'];
  OcrModel _model = OcrModel.fast;
  OcrOutput _output = OcrOutput.searchablePdf;
  int _dpi = 300;
  PageSelection _pages = const PageSelection.all();
  bool _cancel = false;

  Uint8List? _pdf;
  List<OcrPageText>? _texts;
  Uint8List? _docx;
  List<int> _donePages = const [];

  @override
  void initState() {
    super.initState();
    OcrService.loadPrefs().then((p) {
      if (mounted) {
        setState(() {
          _langs = p.$1;
          _model = p.$2;
        });
      }
    });
  }

  String get _base => FileService.withoutExtension(widget.name);

  Future<void> _run() async {
    final missing = await OcrService.missing(_langs, _model);
    if (!mounted) return;
    if (missing.isNotEmpty) {
      toast(context, 'Download the language data first (tap the language chip).');
      return;
    }
    await OcrService.savePrefs(_langs, _model);
    if (!mounted) return;
    final pages = _pages.resolve(pageCount);
    _cancel = false;
    List<String> images = const [];
    final ok = await runWithProgress<bool>(
      context,
      'Recognizing text',
      (update) async {
        images = await OcrService.renderPages(doc!, pages, dpi: _dpi, onProgress: (d, t) {
          update('Preparing page $d of $t', d / t * 0.25);
        });
        if (_cancel) return false;
        void progress(int d, int t) => update('Reading page $d of $t…', 0.25 + d / t * 0.75);
        if (_output == OcrOutput.searchablePdf) {
          final out = await OcrService.toSearchablePdf(
            images: images,
            languages: _langs,
            model: _model,
            dpi: _dpi,
            title: _base,
            onProgress: progress,
          );
          final f = File(out);
          _pdf = await f.readAsBytes();
          await f.delete();
        } else {
          _texts = await OcrService.toText(images: images, languages: _langs, model: _model, dpi: _dpi, onProgress: progress);
          if (_output == OcrOutput.word) {
            final b = DocxBuilder();
            for (final (i, t) in _texts!.indexed) {
              if (i > 0) b.pageBreak();
              for (final para in t.text.split(RegExp(r'\n\s*\n'))) {
                final clean = para.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim();
                if (clean.isNotEmpty) b.paragraph(clean);
              }
            }
            _docx = b.build(title: _base);
          }
        }
        return true;
      },
      onCancel: () async {
        _cancel = true;
        await OcrService.cancel();
      },
    );
    OcrService.cleanup(images);
    if (ok == true && mounted) setState(() => _donePages = pages);
  }

  void _changed(VoidCallback f) => setState(() {
        f();
        _pdf = null;
        _texts = null;
        _docx = null;
        _donePages = const [];
      });

  // ------------------------------------------------------------------ UI

  /// A rounded section card with an icon and a title.
  Widget _section(IconData icon, String title, Widget child, {String? hint}) {
    final c = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: c.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.outlineVariant.withValues(alpha: .5)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(color: c.primaryContainer, borderRadius: BorderRadius.circular(8)),
            child: Icon(icon, size: 18, color: c.onPrimaryContainer),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(title, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600))),
          if (hint != null) Text(hint, style: TextStyle(fontSize: 12, color: c.onSurfaceVariant)),
        ]),
        const SizedBox(height: 12),
        child,
      ]),
    );
  }

  /// Equal tiles in a row: icon, name, one line under it.
  Widget _tiles<T>(T value, ValueChanged<T> onChanged, List<(T, IconData, String, String)> items) {
    final c = Theme.of(context).colorScheme;
    return Row(children: [
      for (final (i, (v, icon, title, sub)) in items.indexed) ...[
        if (i > 0) const SizedBox(width: 8),
        Expanded(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            decoration: BoxDecoration(
              color: v == value ? c.primaryContainer : c.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: v == value ? c.primary : c.outlineVariant, width: v == value ? 1.6 : 1),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => onChanged(v),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
                child: Column(children: [
                  Icon(icon, color: v == value ? c.primary : c.onSurfaceVariant),
                  const SizedBox(height: 6),
                  Text(title,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: v == value ? FontWeight.w700 : FontWeight.w500, fontSize: 13)),
                  const SizedBox(height: 2),
                  Text(sub,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      style: TextStyle(fontSize: 11, color: c.onSurfaceVariant)),
                ]),
              ),
            ),
          ),
        ),
      ],
    ]);
  }

  Widget _chip(IconData icon, String text, {Color? color}) {
    final c = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: (color ?? c.secondaryContainer).withValues(alpha: .7),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 15),
        const SizedBox(width: 5),
        Text(text, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  Widget _result() {
    final c = Theme.of(context).colorScheme;
    final avg = _texts == null || _texts!.isEmpty
        ? null
        : (_texts!.map((t) => t.confidence).reduce((a, b) => a + b) / _texts!.length).round();
    final text = _texts == null
        ? ''
        : [for (final (i, t) in _texts!.indexed) '--- Page ${_donePages[i]} ---\n${t.text.trim()}'].join('\n\n');
    final words = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty && !w.startsWith('---')).length;
    final confColor = avg == null ? null : (avg >= 85 ? Colors.green : avg >= 65 ? Colors.orange : Colors.red);
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c.primaryContainer, c.surfaceContainerLow],
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.check_circle, color: Colors.green, size: 30),
          const SizedBox(width: 10),
          Expanded(
            child: Text('Text recognized', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: c.onSurface)),
          ),
          TextButton.icon(
            onPressed: () => _changed(() {}),
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Again'),
          ),
        ]),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          _chip(Icons.description_outlined, '${_donePages.length} ${_donePages.length == 1 ? 'page' : 'pages'}'),
          if (_texts != null) _chip(Icons.text_fields, '$words words'),
          if (avg != null) _chip(Icons.verified_outlined, '$avg% sure', color: confColor),
          if (_pdf != null) _chip(Icons.sd_storage_outlined, formatBytes(_pdf!.length)),
        ]),
        const SizedBox(height: 14),
        if (_output == OcrOutput.searchablePdf) ...[
          Text('Looks the same as before — now every word can be searched, selected and copied.',
              style: TextStyle(color: c.onSurfaceVariant)),
          const SizedBox(height: 12),
          ResultActions(bytes: _pdf!, fileName: '${_base}_ocr.pdf'),
        ] else ...[
          Container(
            constraints: const BoxConstraints(maxHeight: 300),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12)),
            child: SingleChildScrollView(child: SelectableText(text.isEmpty ? '(no text recognized)' : text)),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () => copyText(context, text),
            icon: const Icon(Icons.copy),
            label: const Text('Copy all text'),
          ),
          const SizedBox(height: 8),
          if (_output == OcrOutput.word)
            ResultActions(bytes: _docx!, fileName: '${_base}_ocr.docx', allowOpen: false, mimeType: docxMime)
          else
            ResultActions(bytes: utf8.encode(text), fileName: '${_base}_ocr.txt', allowOpen: false, mimeType: 'text/plain'),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final err = doc == null ? null : _pages.error(pageCount);
    final done = _pdf != null || _texts != null;
    final count = doc == null || err != null ? 0 : _pages.resolve(pageCount).length;
    final perPage = switch (_dpi) { 200 => 2, 300 => 4, _ => 7 } * (_model == OcrModel.fast ? 1 : 2);
    return Scaffold(
      appBar: AppBar(title: const Text('OCR PDF')),
      bottomNavigationBar: doc == null || done
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (err == null && _langs.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(
                        '$count ${count == 1 ? 'page' : 'pages'} · about ${_eta(count * perPage)} · on this phone, offline',
                        style: TextStyle(fontSize: 12, color: c.onSurfaceVariant),
                      ),
                    ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(54),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                    onPressed: err == null && _langs.isNotEmpty ? _run : null,
                    icon: const Icon(Icons.document_scanner_outlined),
                    label: Text(err ?? (_langs.isEmpty ? 'Choose a language' : 'Start OCR'),
                        style: const TextStyle(fontSize: 16)),
                  ),
                ]),
              ),
            ),
      body: doc == null
          ? loading()
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                // document card
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: c.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: header(),
                ),
                if (done)
                  _result()
                else ...[
                  _section(
                    Icons.translate,
                    'Language of the document',
                    OcrLanguagePicker(
                      selected: _langs,
                      model: _model,
                      onChanged: (v) => _changed(() => _langs = v),
                      onModelChanged: (m) => _changed(() => _model = m),
                    ),
                    hint: _langs.isEmpty ? null : '${_langs.length} selected',
                  ),
                  _section(
                    Icons.outbox_outlined,
                    'What you get',
                    _tiles<OcrOutput>(_output, (v) => _changed(() => _output = v), const [
                      (OcrOutput.searchablePdf, Icons.picture_as_pdf_outlined, 'Searchable PDF', 'Same look, text selectable'),
                      (OcrOutput.text, Icons.notes, 'Plain text', 'Copy or save .txt'),
                      (OcrOutput.word, Icons.description_outlined, 'Word', 'Editable .docx'),
                    ]),
                  ),
                  _section(
                    Icons.tune,
                    'Accuracy',
                    _tiles<int>(_dpi, (v) => _changed(() => _dpi = v), const [
                      (200, Icons.bolt, 'Fast', 'Clear, large print'),
                      (300, Icons.center_focus_strong_outlined, 'Accurate', 'Best for most pages'),
                      (400, Icons.zoom_in, 'Small text', 'Fine print, receipts'),
                    ]),
                  ),
                  _section(
                    Icons.filter_none,
                    'Pages',
                    PageRangeSelector(pageCount: pageCount, value: _pages, onChanged: (v) => _changed(() => _pages = v)),
                  ),
                ],
              ],
            ),
    );
  }

  String _eta(int seconds) {
    if (seconds < 60) return '${math.max(5, seconds)} s';
    final m = (seconds / 60).round();
    return '$m min';
  }
}
