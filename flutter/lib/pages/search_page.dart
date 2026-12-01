import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/folder_lock.dart';
import '../services/recent_store.dart';
import '../services/text_index.dart';
import 'document_page.dart';
import 'viewer_page.dart';

/// Search names and the text inside every document in Recent.
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _q = TextEditingController();
  Timer? _debounce;
  List<SearchHit> _hits = const [];
  bool _searching = false;
  int _indexed = 0, _total = 0;
  final List<RecentFile> _scans = []; // PDFs without text yet

  List<RecentFile> get _files => FolderLock.instance.visible(RecentStore.instance.items);

  @override
  void initState() {
    super.initState();
    _index();
    TextIndex.instance.addListener(_rerun);
  }

  @override
  void dispose() {
    TextIndex.instance.removeListener(_rerun);
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  void _rerun() => _search(_q.text);

  /// Reads the text layer of every PDF once (cached per file version).
  Future<void> _index() async {
    final pdfs = _files.where((f) => f.isPdf).toList();
    setState(() {
      _total = pdfs.length;
      _indexed = 0;
      _scans.clear();
    });
    for (final f in pdfs) {
      final text = await TextIndex.instance.ensureText(f.path);
      if (!mounted) return;
      setState(() {
        _indexed++;
        if (text == null) _scans.add(f);
      });
    }
    _search(_q.text);
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _search(v));
  }

  Future<void> _search(String v) async {
    setState(() => _searching = true);
    final hits = await searchDocuments(v, _files);
    if (!mounted || v != _q.text) return;
    setState(() {
      _hits = hits;
      _searching = false;
    });
  }

  Future<void> _ocrScans() async {
    final list = [..._scans];
    for (final f in list) {
      TextIndex.instance.makeSearchable(f.path).then((ok) {
        if (ok && mounted) setState(() => _scans.remove(f));
      });
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final q = _q.text.trim();
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: TextField(
          controller: _q,
          autofocus: true,
          textInputAction: TextInputAction.search,
          onChanged: _onChanged,
          onSubmitted: _search,
          decoration: InputDecoration(
            hintText: 'Search names and text in documents',
            border: InputBorder.none,
            suffixIcon: q.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      _q.clear();
                      _search('');
                    },
                  ),
          ),
        ),
      ),
      body: Column(
        children: [
          if (_indexed < _total) LinearProgressIndicator(value: _total == 0 ? null : _indexed / _total),
          ValueListenableBuilder<Set<String>>(
            valueListenable: TextIndex.instance.busy,
            builder: (context, busy, _) {
              if (busy.isNotEmpty) {
                return ListTile(
                  dense: true,
                  leading: const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                  title: Text('Reading text in ${busy.length} scan${busy.length == 1 ? '' : 's'} (OCR)…'),
                );
              }
              if (_scans.isEmpty || _indexed < _total) return const SizedBox.shrink();
              return ListTile(
                dense: true,
                leading: Icon(Icons.document_scanner_outlined, color: scheme.primary),
                title: Text('${_scans.length} scanned PDF${_scans.length == 1 ? ' has' : 's have'} no text yet'),
                subtitle: const Text('Read them with OCR so their text can be searched'),
                trailing: FilledButton.tonal(onPressed: _ocrScans, child: const Text('OCR')),
              );
            },
          ),
          Expanded(
            child: q.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        'Type a name, a number or any word written in your documents.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  )
                : _hits.isEmpty
                    ? Center(child: Text(_searching ? 'Searching…' : 'Nothing found for "$q"'))
                    : ListView.separated(
                        itemCount: _hits.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, i) => _tile(_hits[i], q, scheme),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _tile(SearchHit h, String q, ColorScheme scheme) {
    return ListTile(
      leading: Icon(h.inName ? Icons.picture_as_pdf_outlined : Icons.text_snippet_outlined),
      title: Text(h.file.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: h.inName ? const Text('Name matches') : _highlight('Page ${h.page}: ${h.snippet}', q, scheme),
      onTap: () {
        final f = h.file;
        Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => h.inName || !f.isPdf
              ? DocumentPage(path: f.path, name: f.name)
              : ViewerPage(path: f.path, name: f.name, initialPage: h.page, initialQuery: q),
        ));
      },
    );
  }

  Widget _highlight(String text, String q, ColorScheme scheme) {
    final lower = text.toLowerCase();
    final ql = q.toLowerCase();
    final spans = <TextSpan>[];
    var pos = 0;
    while (true) {
      final at = lower.indexOf(ql, pos);
      if (at < 0) break;
      if (at > pos) spans.add(TextSpan(text: text.substring(pos, at)));
      spans.add(TextSpan(
        text: text.substring(at, at + q.length),
        style: TextStyle(fontWeight: FontWeight.w700, backgroundColor: scheme.primaryContainer),
      ));
      pos = at + q.length;
    }
    if (pos < text.length) spans.add(TextSpan(text: text.substring(pos)));
    return Text.rich(TextSpan(children: spans), maxLines: 3, overflow: TextOverflow.ellipsis);
  }
}
