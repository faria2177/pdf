import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/crash_log.dart';
import '../services/file_service.dart';
import '../widgets/dialogs.dart';

/// Settings → Error log: what went wrong recently, to share when reporting a problem.
class ErrorLogPage extends StatefulWidget {
  const ErrorLogPage({super.key});

  @override
  State<ErrorLogPage> createState() => _ErrorLogPageState();
}

class _ErrorLogPageState extends State<ErrorLogPage> {
  String? _text;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final t = await CrashLog.instance.read();
    await CrashLog.instance.markSeen();
    if (mounted) setState(() => _text = t.trim());
  }

  Future<void> _share() async {
    final t = _text ?? '';
    if (t.isEmpty) return;
    final dir = await getTemporaryDirectory();
    final f = File(p.join(dir.path, 'CamStudio-error-log.txt'));
    await f.writeAsString(t);
    await FileService.shareFiles([(f.path, 'CamStudio-error-log.txt')]);
  }

  @override
  Widget build(BuildContext context) {
    final t = _text;
    final empty = t != null && t.isEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Error log'),
        actions: [
          IconButton(
            tooltip: 'Copy',
            icon: const Icon(Icons.copy),
            onPressed: empty || t == null
                ? null
                : () {
                    Clipboard.setData(ClipboardData(text: t));
                    toast(context, 'Copied');
                  },
          ),
          IconButton(tooltip: 'Share', icon: const Icon(Icons.share), onPressed: empty || t == null ? null : _share),
          IconButton(
            tooltip: 'Clear',
            icon: const Icon(Icons.delete_outline),
            onPressed: empty || t == null
                ? null
                : () async {
                    if (!await confirm(context, 'Clear the error log?', ok: 'Clear')) return;
                    await CrashLog.instance.clear();
                    if (mounted) setState(() => _text = '');
                  },
          ),
        ],
      ),
      body: t == null
          ? const Center(child: CircularProgressIndicator())
          : empty
              ? const Center(child: Text('No errors recorded. 🎉'))
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    Text(
                      'If something went wrong, tap Share and send this log with a short note of what you were doing. '
                      'It contains no documents, only error messages.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    SelectableText(t, style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5)),
                  ],
                ),
    );
  }
}
