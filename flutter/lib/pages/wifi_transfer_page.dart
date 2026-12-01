import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:material_ui/material_ui.dart';

import '../services/file_service.dart';
import '../services/folder_lock.dart';
import '../services/recent_store.dart';
import '../widgets/dialogs.dart';

/// Wi-Fi transfer: a small web page served from the phone. On a computer in
/// the same Wi-Fi, open the address in a browser to download documents or to
/// send PDFs and pictures to the phone. A secret code in the address keeps
/// other people on the network out; the server stops when this screen closes.
class WifiTransferPage extends StatefulWidget {
  const WifiTransferPage({super.key});

  @override
  State<WifiTransferPage> createState() => _WifiTransferPageState();
}

class _WifiTransferPageState extends State<WifiTransferPage> {
  HttpServer? _server;
  String? _url;
  String? _error;
  final _log = <String>[];
  late final String _token = List.generate(6, (_) => 'abcdefghjkmnpqrstuvwxyz23456789'[Random.secure().nextInt(31)]).join();

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _server?.close(force: true);
    super.dispose();
  }

  Future<String?> _wifiIp() async {
    final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
    String? any;
    for (final n in list) {
      for (final a in n.addresses) {
        if (a.isLoopback) continue;
        final name = n.name.toLowerCase();
        if (name.startsWith('wlan') || name.startsWith('ap') || name.startsWith('swlan')) return a.address;
        any ??= a.address;
      }
    }
    return any;
  }

  Future<void> _start() async {
    try {
      final ip = await _wifiIp();
      if (!mounted) return;
      if (ip == null) {
        setState(() => _error = 'Connect the phone to Wi-Fi (or turn on its hotspot) and try again.');
        return;
      }
      HttpServer? s;
      for (final port in [8080, 8090, 8181, 0]) {
        try {
          s = await HttpServer.bind(InternetAddress.anyIPv4, port);
          break;
        } catch (_) {}
      }
      if (s == null) throw Exception('Could not start the transfer server');
      if (!mounted) {
        await s.close(force: true);
        return;
      }
      _server = s;
      s.listen(_handle, onError: (_) {});
      setState(() {
        _url = 'http://$ip:${s!.port}/$_token/';
        _error = null;
      });
    } catch (e) {
      setState(() => _error = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  void _note(String s) {
    if (!mounted) return;
    setState(() {
      _log.insert(0, s);
      if (_log.length > 30) _log.removeLast();
    });
  }

  List<RecentFile> get _files => FolderLock.instance.visible(RecentStore.instance.items);

  /// Download links point at ids handed out when the page was built, so a list
  /// that changed in between (a file added or opened) never serves the wrong file.
  final Map<String, String> _ids = {};
  String _idFor(String path) => _ids.putIfAbsent(path, () => '${_ids.length + 1}');

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final seg = req.uri.pathSegments;
      if (seg.isEmpty || seg.first != _token) {
        res.statusCode = HttpStatus.forbidden;
        res.write('Open the full address shown in the CamStudio app.');
        return;
      }
      final rest = seg.skip(1).toList();
      if (rest.isEmpty || rest.first.isEmpty) {
        res.headers.contentType = ContentType.html;
        res.write(_page());
        return;
      }
      if (rest.first == 'file' && rest.length > 1) {
        RecentFile? f;
        for (final e in _files) {
          if (_ids[e.path] == rest[1]) f = e;
        }
        if (f == null || !File(f.path).existsSync()) {
          res.statusCode = HttpStatus.notFound;
          return;
        }
        final file = File(f.path);
        res.headers
          ..set('Content-Type', f.isPdf ? 'application/pdf' : 'application/octet-stream')
          ..set('Content-Length', '${await file.length()}')
          ..set('Content-Disposition', "attachment; filename*=UTF-8''${Uri.encodeComponent(f.name)}");
        await res.addStream(file.openRead());
        _note('Sent ${f.name}');
        return;
      }
      if (rest.first == 'upload' && req.method == 'POST') {
        var name = req.uri.queryParameters['name'] ?? 'file.pdf';
        name = name.split(RegExp(r'[/\\]')).last;
        final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
        const ok = {'pdf', 'jpg', 'jpeg', 'png', 'webp', 'docx', 'xlsx', 'pptx', 'txt'};
        if (!ok.contains(ext)) {
          res.statusCode = HttpStatus.unsupportedMediaType;
          res.write('Only PDF, pictures and Office files');
          return;
        }
        // written to a temporary file as it arrives (big files never sit in memory)
        final tmp = File('${(await getTemporaryDirectory()).path}/wifi_${DateTime.now().microsecondsSinceEpoch}.$ext');
        final sink = tmp.openWrite();
        var size = 0;
        try {
          await for (final chunk in req) {
            size += chunk.length;
            if (size > 1024 * 1024 * 1024) throw Exception('File too large');
            sink.add(chunk);
          }
        } finally {
          await sink.close();
        }
        final String path;
        try {
          path = await FileService.importPath(tmp.path, name);
        } finally {
          if (tmp.existsSync()) tmp.deleteSync();
        }
        await RecentStore.instance.add(path, name);
        _note('Received $name');
        res.write('ok');
        return;
      }
      res.statusCode = HttpStatus.notFound;
    } catch (e) {
      res.statusCode = HttpStatus.internalServerError;
      res.write('$e');
    } finally {
      await res.close();
    }
  }

  String _page() {
    const esc = HtmlEscape();
    String size(String path) {
      try {
        final b = File(path).lengthSync();
        return b > 1 << 20 ? '${(b / (1 << 20)).toStringAsFixed(1)} MB' : '${(b / 1024).ceil()} KB';
      } catch (_) {
        return '';
      }
    }

    final rows = StringBuffer();
    final files = _files;
    for (var i = 0; i < files.length; i++) {
      final f = files[i];
      rows.write('<tr><td><a href="file/${_idFor(f.path)}">${esc.convert(f.name)}</a></td>'
          '<td>${esc.convert(f.folder ?? '')}</td><td class="r">${size(f.path)}</td></tr>');
    }
    return '''<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>CamStudio Wi-Fi transfer</title><style>
body{font-family:system-ui,sans-serif;max-width:860px;margin:24px auto;padding:0 16px;color:#222}
h1{font-size:22px;color:#b70228}table{width:100%;border-collapse:collapse}td{padding:8px;border-bottom:1px solid #eee}
.r{text-align:right;color:#777;white-space:nowrap}a{color:#b70228;text-decoration:none}a:hover{text-decoration:underline}
#drop{border:2px dashed #b70228;border-radius:12px;padding:28px;text-align:center;margin:16px 0;color:#555}
#drop.on{background:#fff0f2}#msg{margin-top:8px;color:#2e7d32}
</style></head><body><h1>CamStudio — Wi-Fi transfer</h1>
<div id="drop">Drop PDFs or pictures here to send them to the phone, or <input type="file" id="pick" multiple accept=".pdf,image/*,.docx,.xlsx,.pptx,.txt"><div id="msg"></div></div>
<p>${files.length} document${files.length == 1 ? '' : 's'} on the phone — click to download:</p>
<table>$rows</table>
<script>
const drop=document.getElementById('drop'),msg=document.getElementById('msg');
async function send(list){for(const f of list){msg.textContent='Sending '+f.name+'…';
const r=await fetch('upload?name='+encodeURIComponent(f.name),{method:'POST',body:f});
msg.textContent=r.ok?('Sent '+f.name):('Failed: '+f.name);}setTimeout(()=>location.reload(),800);}
document.getElementById('pick').onchange=e=>send(e.target.files);
drop.ondragover=e=>{e.preventDefault();drop.classList.add('on')};drop.ondragleave=()=>drop.classList.remove('on');
drop.ondrop=e=>{e.preventDefault();drop.classList.remove('on');send(e.dataTransfer.files)};
</script></body></html>''';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Wi-Fi transfer')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Icon(Icons.wifi_tethering, size: 64, color: scheme.primary),
          const SizedBox(height: 12),
          if (_error != null) ...[
            Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: scheme.error)),
            const SizedBox(height: 12),
            Center(child: FilledButton(onPressed: _start, child: const Text('Try again'))),
          ] else if (_url == null)
            const Center(child: CircularProgressIndicator())
          else ...[
            const Text('On your computer (same Wi-Fi), open this address in a browser:', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            Card(
              color: scheme.primaryContainer,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: _url!));
                  toast(context, 'Address copied');
                },
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: SelectableText(
                    _url!,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: scheme.onPrimaryContainer),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Download your documents, or drag PDFs and pictures onto the page to send them to the phone. '
              'Keep this screen open while you transfer; leaving it stops the transfer. '
              'Documents in locked folders are not shown.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 16),
            if (_log.isNotEmpty) ...[
              Text('Activity', style: Theme.of(context).textTheme.titleSmall),
              for (final l in _log)
                ListTile(
                  dense: true,
                  leading: Icon(l.startsWith('Received') ? Icons.download_done : Icons.upload_file, size: 20),
                  title: Text(l),
                ),
            ],
          ],
        ],
      ),
    );
  }
}
