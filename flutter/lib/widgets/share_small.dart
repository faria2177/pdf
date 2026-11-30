import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../services/file_service.dart';
import '../services/pdf_open.dart';
import '../services/pdfbox_service.dart';
import 'dialogs.dart';
import 'result_actions.dart';
import 'tool_widgets.dart';

/// "Share small copy": compresses (lighter first) until the PDF fits under
/// the chosen size — for email (often 10–25 MB limits) and upload forms
/// (often 1–2 MB) — then opens the share sheet. The original stays as it is.
Future<void> shareSmallCopy(BuildContext context, String path, String name) async {
  final size = File(path).lengthSync();
  final limit = await showDialog<int>(
    context: context,
    builder: (d) => SimpleDialog(
      title: const Text('Share a smaller copy'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text('Now ${formatBytes(size)}. Pick the largest size allowed:'),
        ),
        for (final (mb, label) in const [
          (1, 'Under 1 MB (upload forms)'),
          (2, 'Under 2 MB'),
          (5, 'Under 5 MB'),
          (10, 'Under 10 MB (email)'),
        ])
          SimpleDialogOption(onPressed: () => Navigator.pop(d, mb * 1024 * 1024), child: Text(label)),
      ],
    ),
  );
  if (limit == null || !context.mounted) return;
  final out = FileService.withoutExtension(name);
  if (size <= limit) {
    await FileService.shareFiles([(path, name)]);
    return;
  }
  final r = await runWithProgress(context, 'Making it smaller', (update) async {
    Uint8List? best;
    for (final level in CompressLevel.values) {
      update('Trying: ${level.label}', null);
      final c = await PdfBoxService.compress(input: path, level: level, password: knownPassword(path));
      if (best == null || c.bytes.length < best.length) best = c.bytes;
      if (c.bytes.length <= limit) break;
    }
    return best!;
  });
  if (r == null || !context.mounted) return;
  if (r.length > limit) {
    final go = await confirm(
      context,
      'The smallest copy is ${formatBytes(r.length)} — still over the limit (mostly text or vector content '
      "can't shrink further). Share it anyway?",
      ok: 'Share',
      title: 'Still too big',
    );
    if (!go) return;
  }
  await FileService.shareBytes([(r, '${out}_small.pdf')], mimeType: 'application/pdf');
}
