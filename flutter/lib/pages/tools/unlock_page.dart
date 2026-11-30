import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../services/file_service.dart';
import '../../services/pdf_open.dart';
import '../../services/pdfbox_service.dart';
import '../../widgets/dialogs.dart';
import '../../widgets/result_actions.dart';
import 'tool_base.dart';

/// Saves a copy of a protected PDF without its password and restrictions
/// (you need to know the password).
class UnlockPage extends StatefulWidget {
  const UnlockPage({required this.path, required this.name, super.key});
  final String path;
  final String name;

  @override
  State<UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends PdfToolState<UnlockPage> {
  @override
  String get path => widget.path;
  @override
  String get name => widget.name;

  Uint8List? _result;

  Future<void> _run() async {
    final r = await withProgress(
        context, 'Removing password…', () => PdfBoxService.stamp(input: path, stamps: const {}, password: knownPassword(path)));
    if (r != null && mounted) setState(() => _result = r);
  }

  @override
  Widget build(BuildContext context) {
    final hadPassword = knownPassword(path) != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Remove password')),
      body: doc == null
          ? loading()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                header(),
                const SizedBox(height: 16),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(hadPassword ? Icons.lock_open : Icons.info_outline),
                  title: Text(hadPassword ? 'Password accepted' : 'This PDF opens without a password'),
                  subtitle: Text(hadPassword
                      ? 'The copy opens without asking for it, and printing/copying limits are removed.'
                      : 'Any printing, copying or editing limits set by the author are removed in the copy.'),
                ),
                const SizedBox(height: 12),
                if (_result == null)
                  FilledButton.icon(
                    icon: const Icon(Icons.lock_open),
                    label: const Text('Save unlocked copy'),
                    onPressed: _run,
                  )
                else
                  ResultActions(bytes: _result!, fileName: '${FileService.withoutExtension(widget.name)}_unlocked.pdf'),
              ],
            ),
    );
  }
}
