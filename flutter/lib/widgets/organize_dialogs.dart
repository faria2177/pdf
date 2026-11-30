import 'package:material_ui/material_ui.dart';

import '../services/recent_store.dart';
import 'dialogs.dart';

/// Result of [pickFolder]: the chosen folder (null = no folder).
class FolderChoice {
  const FolderChoice(this.folder);
  final String? folder;
}

/// Bottom sheet to choose a folder (or create one). Null when dismissed.
Future<FolderChoice?> pickFolder(BuildContext context, {String? current, String title = 'Move to folder'}) {
  return showModalBottomSheet<FolderChoice>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      final folders = RecentStore.instance.folders;
      final scheme = Theme.of(sheet).colorScheme;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(sheet).size.height * .7),
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(title, style: Theme.of(sheet).textTheme.titleMedium),
              ),
              ListTile(
                leading: Icon(Icons.create_new_folder_outlined, color: scheme.primary),
                title: Text('New folder…', style: TextStyle(color: scheme.primary)),
                onTap: () async {
                  final name = (await askText(sheet, title: 'New folder', hint: 'Folder name', okLabel: 'Create'))?.trim();
                  if (name == null || name.isEmpty || !sheet.mounted) return;
                  await RecentStore.instance.createFolder(name);
                  if (sheet.mounted) Navigator.pop(sheet, FolderChoice(name));
                },
              ),
              for (final f in folders)
                ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(f),
                  trailing: f == current ? Icon(Icons.check, color: scheme.primary) : null,
                  onTap: () => Navigator.pop(sheet, FolderChoice(f)),
                ),
              if (current != null)
                ListTile(
                  leading: const Icon(Icons.folder_off_outlined),
                  title: const Text('Remove from folder'),
                  onTap: () => Navigator.pop(sheet, const FolderChoice(null)),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
    },
  );
}

/// Dialog to pick tags (existing ones as chips, new ones typed). Null when cancelled.
Future<List<String>?> editTags(BuildContext context, List<String> current) {
  final chosen = {...current};
  final all = {...RecentStore.instance.tags, ...current}.toList()..sort();
  final input = TextEditingController();
  return showDialog<List<String>>(
    context: context,
    builder: (d) => StatefulBuilder(
      builder: (d, setState) {
        void addTyped() {
          for (final t in input.text.split(',')) {
            final v = t.trim();
            if (v.isEmpty) continue;
            if (!all.contains(v)) all.add(v);
            chosen.add(v);
          }
          input.clear();
          setState(() {});
        }

        return AlertDialog(
          title: const Text('Tags'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: input,
                  autofocus: all.isEmpty,
                  decoration: InputDecoration(
                    hintText: 'Add a tag (e.g. bill, office)',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(icon: const Icon(Icons.add), onPressed: addTyped),
                  ),
                  onSubmitted: (_) => addTyped(),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final t in all)
                      FilterChip(
                        label: Text(t),
                        selected: chosen.contains(t),
                        onSelected: (on) => setState(() => on ? chosen.add(t) : chosen.remove(t)),
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (input.text.trim().isNotEmpty) addTyped();
                Navigator.pop(d, [for (final t in all) if (chosen.contains(t)) t]);
              },
              child: const Text('Save'),
            ),
          ],
        );
      },
    ),
  );
}
