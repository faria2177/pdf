import 'package:material_ui/material_ui.dart';

import '../services/expiry_service.dart';
import '../services/text_index.dart';
import '../widgets/dialogs.dart';
import 'document_page.dart';

String _fmt(DateTime d) {
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${m[d.month - 1]} ${d.year}';
}

String _left(int days) => days < 0
    ? 'Expired ${-days} day${days == -1 ? '' : 's'} ago'
    : days == 0
        ? 'Expires today'
        : days == 1
            ? 'Expires tomorrow'
            : '$days days left';

/// "Expiry reminder" for one document: date picker, prefilled with the date
/// found in its text. Returns true when something changed.
Future<bool> editExpiryReminder(BuildContext context, String path, String name) async {
  final svc = ExpiryService.instance;
  final existing = svc.forPath(path);
  var initial = existing?.date;
  if (initial == null) {
    final pages = await TextIndex.instance.cached(path);
    initial = pages == null ? null : findExpiry(pages.take(3).join('\n'));
  }
  if (!context.mounted) return false;
  final now = DateTime.now();
  final picked = await showDatePicker(
    context: context,
    initialDate: initial ?? DateTime(now.year + 1, now.month, now.day),
    firstDate: DateTime(now.year - 1),
    lastDate: DateTime(now.year + 30),
    helpText: 'Expiry date of $name',
  );
  if (picked == null) {
    if (existing != null && context.mounted &&
        await confirm(context, 'Remove the expiry reminder for $name?', ok: 'Remove', title: 'Reminder')) {
      await svc.remove(path);
      return true;
    }
    return false;
  }
  await svc.set(path, name, picked);
  if (context.mounted) toast(context, 'You\'ll be reminded 30 days, 7 days and 1 day before ${_fmt(picked)}');
  return true;
}

/// Settings → Document reminders: everything that expires (passports, licences…).
class RemindersPage extends StatelessWidget {
  const RemindersPage({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Expiry reminders')),
      body: ListenableBuilder(
        listenable: ExpiryService.instance,
        builder: (context, _) {
          final items = ExpiryService.instance.items;
          if (items.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'No reminders yet.\n\nScan a passport or licence: when its text is read, the expiry date is found '
                  'and a reminder is added. You can also add one from a document\'s More menu → Expiry reminder.',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }
          return ListView.separated(
            itemCount: items.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final r = items[i];
              final d = r.daysLeft();
              final color = d < 0
                  ? scheme.error
                  : d <= 30
                      ? Colors.orange.shade800
                      : scheme.primary;
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: color.withValues(alpha: .15),
                  child: Icon(d < 0 ? Icons.event_busy : Icons.event_available, color: color),
                ),
                title: Text(r.name.replaceAll(RegExp(r'\.pdf$'), ''), maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('${_fmt(r.date)} · ${_left(d)}${r.auto ? ' · found in the document' : ''}',
                    style: TextStyle(color: d <= 30 ? color : null)),
                onTap: () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => DocumentPage(path: r.path, name: r.name))),
                trailing: PopupMenuButton<String>(
                  onSelected: (v) async {
                    if (v == 'edit') await editExpiryReminder(context, r.path, r.name);
                    if (v == 'delete') await ExpiryService.instance.remove(r.path);
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('Change date')),
                    PopupMenuItem(value: 'delete', child: Text('Remove reminder')),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}
