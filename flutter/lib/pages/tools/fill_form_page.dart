import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../services/file_service.dart';
import '../../services/pdf_open.dart';
import '../../services/pdfbox_service.dart';
import '../../widgets/dialogs.dart';
import '../../widgets/result_actions.dart';
import 'tool_base.dart';

/// Fill a fillable PDF form: every field as a normal input, grouped by page.
/// Forms without fields can still be filled with Edit PDF (text tool).
class FillFormPage extends StatefulWidget {
  const FillFormPage({required this.path, required this.name, super.key});
  final String path;
  final String name;

  @override
  State<FillFormPage> createState() => _FillFormPageState();
}

class _FillFormPageState extends PdfToolState<FillFormPage> {
  @override
  String get path => widget.path;
  @override
  String get name => widget.name;

  List<FormFieldInfo>? _fields;
  Object? _error;
  final _values = <String, String>{};
  final _controllers = <String, TextEditingController>{};
  bool _flatten = false;
  Uint8List? _result;
  List<String> _failed = const [];

  @override
  void onOpened(PdfDocument doc) => _load();

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final f = await PdfBoxService.formFields(input: path, password: knownPassword(path));
      if (!mounted) return;
      setState(() {
        _fields = f;
        for (final x in f) {
          _values[x.name] = x.value;
          if (x.type == FormFieldType.text) _controllers[x.name] = TextEditingController(text: x.value);
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Map<String, String> get _changed {
    final out = <String, String>{};
    for (final f in _fields ?? const <FormFieldInfo>[]) {
      if (f.readOnly) continue;
      final v = f.type == FormFieldType.text ? _controllers[f.name]!.text : (_values[f.name] ?? '');
      if (v != f.value) out[f.name] = v;
    }
    return out;
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    final values = _changed;
    if (values.isEmpty && !_flatten) {
      toast(context, 'Nothing changed yet');
      return;
    }
    final r = await withProgress(context, 'Filling form…',
        () => PdfBoxService.fillForm(input: path, values: values, flatten: _flatten, password: knownPassword(path)));
    if (r == null || !mounted) return;
    setState(() {
      _result = r.bytes;
      _failed = r.failed;
    });
  }

  Widget _field(FormFieldInfo f) {
    final label = f.label.replaceAll(RegExp(r'[_.]+'), ' ').trim();
    switch (f.type) {
      case FormFieldType.text:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: TextField(
            controller: _controllers[f.name],
            enabled: !f.readOnly,
            maxLines: f.multiline ? 4 : 1,
            minLines: 1,
            maxLength: f.maxLen > 0 ? f.maxLen : null,
            decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
            onChanged: (_) => setState(() => _result = null),
          ),
        );
      case FormFieldType.check:
        return CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          value: _values[f.name] == 'true',
          onChanged: f.readOnly ? null : (v) => setState(() {
                _values[f.name] = '${v == true}';
                _result = null;
              }),
        );
      case FormFieldType.radio:
      case FormFieldType.choice:
        final opts = f.options;
        final current = _values[f.name] ?? '';
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: DropdownButtonFormField<String>(
            initialValue: opts.contains(current) ? current : null,
            isExpanded: true,
            decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
            items: [for (final o in opts) DropdownMenuItem(value: o, child: Text(o, overflow: TextOverflow.ellipsis))],
            onChanged: f.readOnly ? null : (v) => setState(() {
                  _values[f.name] = v ?? '';
                  _result = null;
                }),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final fields = _fields;
    final outName = '${FileService.withoutExtension(widget.name)}_filled.pdf';
    return Scaffold(
      appBar: AppBar(title: const Text('Fill form')),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text("Couldn't read the form: $_error")))
          : fields == null
              ? loading()
              : fields.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        header(),
                        const SizedBox(height: 24),
                        const Icon(Icons.edit_note, size: 48),
                        const SizedBox(height: 8),
                        const Text('This PDF has no fillable fields.',
                            textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 6),
                        const Text('Use Edit PDF → Text to type on the page, or Sign PDF for signatures.',
                            textAlign: TextAlign.center),
                      ],
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 120),
                      children: [
                        header(),
                        const SizedBox(height: 8),
                        Text('${fields.length} field${fields.length == 1 ? '' : 's'}',
                            style: Theme.of(context).textTheme.bodySmall),
                        for (var pg = 0; pg <= fields.map((f) => f.page).fold(0, (a, b) => a > b ? a : b); pg++)
                          if (fields.any((f) => f.page == pg)) ...[
                            if (pageCount > 1)
                              Padding(
                                padding: const EdgeInsets.only(top: 16, bottom: 4),
                                child: Text('PAGE ${pg + 1}',
                                    style: TextStyle(
                                        color: Theme.of(context).colorScheme.primary,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 12,
                                        letterSpacing: .8)),
                              ),
                            for (final f in fields.where((f) => f.page == pg)) _field(f),
                          ],
                        const SizedBox(height: 8),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Flatten (lock the answers)'),
                          subtitle: const Text('Fields become normal page content and can no longer be edited.'),
                          value: _flatten,
                          onChanged: (v) => setState(() {
                            _flatten = v;
                            _result = null;
                          }),
                        ),
                        if (_result != null) ...[
                          if (_failed.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text("Couldn't fill: ${_failed.join(', ')}",
                                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
                            ),
                          ResultActions(bytes: _result!, fileName: outName),
                        ],
                      ],
                    ),
      bottomNavigationBar: fields == null || fields.isEmpty || _result != null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton.icon(
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('Save filled PDF'),
                  onPressed: _save,
                ),
              ),
            ),
    );
  }
}
