import 'package:material_ui/material_ui.dart';

/// Share sheet for a whole document, laid out like the reference video:
/// a row of share targets, then a "More Sharing Options" list where the
/// PDF, Word, Images and Long Image rows carry a Compress button.
///
/// Returns the chosen id (see [DocumentPage._share]), or null when dismissed.
Future<String?> showDocumentShareSheet(BuildContext context, String name) {
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _DocShareView(name: name),
  );
}

class _DocShareView extends StatelessWidget {
  const _DocShareView({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Share', style: theme.textTheme.titleLarge),
            const SizedBox(height: 2),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                _target(context, Icons.apps, 'Apps', 'apps'),
                _target(context, Icons.ios_share, 'More', 'more'),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              'More Sharing Options',
              style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
            ),
            _option(context, Icons.picture_as_pdf_outlined, 'Share as PDF', 'pdf', compressId: 'compress'),
            _option(context, Icons.description_outlined, 'Share as Word', 'word'),
            _option(context, Icons.photo_library_outlined, 'Share as Images', 'images', compressId: 'compress'),
            _option(context, Icons.view_day_outlined, 'Share as Long Image', 'long'),
          ],
        ),
      ),
    );
  }

  Widget _target(BuildContext context, IconData icon, String label, String id) {
    final scheme = Theme.of(context).colorScheme;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => Navigator.pop(context, id),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(icon, color: scheme.onPrimaryContainer),
              ),
              const SizedBox(height: 6),
              Text(label, style: const TextStyle(fontSize: 12.5)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _option(
    BuildContext context,
    IconData icon,
    String label,
    String id, {
    String? compressId,
  }) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: Icon(icon, color: Theme.of(context).colorScheme.primary),
      title: Text(label),
      trailing: compressId == null
          ? null
          : TextButton(
              onPressed: () => Navigator.pop(context, compressId),
              child: const Text('Compress'),
            ),
      onTap: () => Navigator.pop(context, id),
    );
  }
}
