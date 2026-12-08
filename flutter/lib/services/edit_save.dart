import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../pages/document_page.dart';
import 'file_service.dart';
import 'pdf_open.dart';
import 'recent_store.dart';

/// Save from an editor (Edit PDF, Sign, Stamp, Crop, Edit Text, Smart Erase),
/// CamScanner style: no "Share / Open / Save" sheet. The changes go straight
/// into the document, the editor closes, the document page shows and a
/// "Changes saved" bar offers Share.
///
/// [source] is the document the editor was opened on. When it is one of the
/// app's documents it is updated in place; otherwise (a file picked from the
/// phone, a password-protected PDF whose lock must not be lost) the result is
/// added as a new document named [newName].
Future<void> saveEditedPdf(
  BuildContext context, {
  required String source,
  required Uint8List bytes,
  required String newName,
}) async {
  final nav = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final existing = RecentStore.instance.byPath(source);
  final String path;
  final String name;
  if (existing != null && knownPassword(source) == null && File(source).existsSync()) {
    // written next to it, then renamed over it: a page still showing the old
    // file keeps reading the old copy until it reopens
    final tmp = File('$source.saving');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(source);
    await RecentStore.instance.add(source, existing.name);
    path = source;
    name = existing.name;
  } else {
    final r = await RecentStore.instance.addBytes(bytes, FileService.safeName(newName));
    path = r.path;
    name = r.name;
  }

  final docRoute = DocumentPage.routeShowing(path);
  if (docRoute != null && docRoute.isActive) {
    // the document page reopens the file when the editor closes
    nav.popUntil((r) => r == docRoute);
  } else {
    nav.pushReplacement(MaterialPageRoute<void>(builder: (_) => DocumentPage(path: path, name: name)));
  }

  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 5),
      content: const Row(children: [
        Icon(Icons.check, color: Colors.lightGreenAccent, size: 20),
        SizedBox(width: 10),
        Text('Changes saved.'),
      ]),
      action: SnackBarAction(
        label: 'Share',
        onPressed: () => FileService.shareFiles([(path, name)]),
      ),
    ));
}
