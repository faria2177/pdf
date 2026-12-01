import 'package:material_ui/material_ui.dart';

import '../services/app_lock.dart';
import '../services/backup_service.dart';
import '../services/crash_log.dart';
import '../services/file_service.dart';
import '../services/recent_store.dart';
import '../services/text_index.dart';
import '../services/theme_controller.dart';
import '../widgets/dialogs.dart';
import '../widgets/lock_screen.dart';
import '../widgets/tool_widgets.dart';
import 'error_log_page.dart';
import 'reminders_page.dart';
import 'update_page.dart';
import 'wifi_transfer_page.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ValueListenableBuilder<ThemeMode>(
        valueListenable: ThemeController.instance,
        builder: (context, mode, _) => ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            _header(context, 'Appearance'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  for (final (m, icon, label) in const [
                    (ThemeMode.light, Icons.light_mode_outlined, 'Light'),
                    (ThemeMode.dark, Icons.dark_mode_outlined, 'Dark'),
                    (ThemeMode.system, Icons.brightness_auto_outlined, 'System'),
                  ])
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: _ModeCard(
                          icon: icon,
                          label: label,
                          selected: mode == m,
                          preview: m,
                          onTap: () => ThemeController.instance.set(m),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
              child: Text(
                switch (mode) {
                  ThemeMode.light => 'Always light.',
                  ThemeMode.dark => 'Always dark — easier on the eyes at night.',
                  ThemeMode.system => "Follows your phone's dark mode setting.",
                },
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            const SizedBox(height: 8),
            _header(context, 'Scanning'),
            ValueListenableBuilder<bool>(
              valueListenable: TextIndex.instance.autoOcr,
              builder: (context, on, _) => SwitchListTile(
                secondary: const Icon(Icons.manage_search),
                title: const Text('Make scans searchable automatically'),
                subtitle: const Text('Reads the text of every saved scan (OCR) in the background, so you can search it and copy text. '
                    'Uses the languages chosen in OCR PDF; language data is downloaded once.'),
                value: on,
                onChanged: TextIndex.instance.setAutoOcr,
              ),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: TextIndex.instance.autoTitle,
              builder: (context, on, _) => SwitchListTile(
                secondary: const Icon(Icons.title),
                title: const Text('Name scans from their text'),
                subtitle: const Text('After the text is read, "Scan 2026-…" gets the document\'s heading as its name '
                    '(for example "Application Form").'),
                value: on,
                onChanged: TextIndex.instance.setAutoTitle,
              ),
            ),
            _header(context, 'Reminders'),
            ListTile(
              leading: const Icon(Icons.event_outlined),
              title: const Text('Expiry reminders'),
              subtitle: const Text('Passports, licences and other documents: a notification 30 days, 7 days and 1 day before they expire'),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const RemindersPage())),
            ),
            _header(context, 'Security'),
            const _SecuritySection(),
            _header(context, 'Backup'),
            ListTile(
              leading: const Icon(Icons.cloud_upload_outlined),
              title: const Text('Back up documents'),
              subtitle: const Text('All files in Recent with their folders and tags, as one ZIP. '
                  'Choose Google Drive (or any app) to keep it.'),
              onTap: () => _backup(context),
            ),
            ListTile(
              leading: const Icon(Icons.settings_backup_restore),
              title: const Text('Restore from backup'),
              subtitle: const Text('Pick a CamStudio backup ZIP. Documents you already have are skipped.'),
              onTap: () => _restore(context),
            ),
            ListTile(
              leading: const Icon(Icons.wifi_tethering),
              title: const Text('Wi-Fi transfer'),
              subtitle: const Text('Send documents to a computer, or receive files from it, in its web browser'),
              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const WifiTransferPage())),
            ),
            _header(context, 'Storage'),
            ListTile(
              leading: const Icon(Icons.history),
              title: const Text('Clear Recent'),
              subtitle: Text('${RecentStore.instance.items.length} files kept inside the app'),
              onTap: () async {
                if (await confirm(context, 'Delete all files listed in Recent from this app? '
                    'Files you saved to your phone are not affected.', ok: 'Clear')) {
                  await RecentStore.instance.clear();
                  if (context.mounted) toast(context, 'Recent cleared');
                }
              },
            ),
            _header(context, 'Updates'),
            const UpdateSection(),
            ValueListenableBuilder<int>(
              valueListenable: CrashLog.instance.unseen,
              builder: (context, n, _) => ListTile(
                leading: Badge(isLabelVisible: n > 0, label: Text('$n'), child: const Icon(Icons.bug_report_outlined)),
                title: const Text('Error log'),
                subtitle: const Text('Errors and crashes kept on the phone, to share when something goes wrong'),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ErrorLogPage())),
              ),
            ),
            _header(context, 'About'),
            ListTile(
              leading: Icon(Icons.picture_as_pdf, color: scheme.primary),
              title: const Text('CamStudio'),
              subtitle: const Text('Offline PDF tools · scanner by DocScanner (doclens) · rendering by PDFium'),
              onTap: () => showAboutDialog(
                context: context,
                applicationName: 'CamStudio',
                children: const [
                  Text('A private, offline PDF reader, scanner and toolkit. Nothing leaves your phone.'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _backup(BuildContext context) async {
    if (RecentStore.instance.items.isEmpty) {
      toast(context, 'Nothing to back up yet');
      return;
    }
    final path = await runWithProgress(context, 'Creating backup', (update) async {
      return BackupService.createBackup(progress: (d, t) => update('File $d of $t', d / t));
    });
    if (path == null || !context.mounted) return;
    await FileService.shareFiles([(path, path.split('/').last)]);
  }

  Future<void> _restore(BuildContext context) async {
    final bytes = await BackupService.pickBackup();
    if (bytes == null || !context.mounted) return;
    final r = await runWithProgress(context, 'Restoring', (update) async {
      return BackupService.restore(bytes, progress: (d, t) => update('File $d of $t', d / t));
    });
    if (r == null || !context.mounted) return;
    toast(context, '${r.added} document${r.added == 1 ? '' : 's'} restored'
        '${r.skipped > 0 ? ' · ${r.skipped} already here' : ''}');
  }

  Widget _header(BuildContext context, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: Text(
          text.toUpperCase(),
          style: TextStyle(
            color: Theme.of(context).colorScheme.primary,
            fontWeight: FontWeight.w700,
            fontSize: 12,
            letterSpacing: 0.8,
          ),
        ),
      );
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    required this.icon,
    required this.label,
    required this.selected,
    required this.preview,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final ThemeMode preview;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final darkPreview = preview == ThemeMode.dark;
    final bg = darkPreview ? const Color(0xFF1E1E22) : const Color(0xFFF5F5F7);
    final fg = darkPreview ? const Color(0xFF3A3A40) : const Color(0xFFDDDDE2);
    Widget mock(Color b, Color f) => Container(
          decoration: BoxDecoration(color: b, borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.all(6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(height: 6, width: 30, color: scheme.primary),
              const SizedBox(height: 5),
              Container(height: 4, color: f),
              const SizedBox(height: 3),
              Container(height: 4, width: 40, color: f),
              const SizedBox(height: 3),
              Container(height: 4, color: f),
            ],
          ),
        );
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 2.5 : 1),
          color: selected ? scheme.primaryContainer.withValues(alpha: 0.35) : null,
        ),
        child: Column(
          children: [
            SizedBox(
              height: 64,
              child: preview == ThemeMode.system
                  ? Row(children: [
                      Expanded(child: mock(const Color(0xFFF5F5F7), const Color(0xFFDDDDE2))),
                      const SizedBox(width: 3),
                      Expanded(child: mock(const Color(0xFF1E1E22), const Color(0xFF3A3A40))),
                    ])
                  : mock(bg, fg),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 18, color: selected ? scheme.primary : null),
                const SizedBox(width: 4),
                Text(label, style: TextStyle(fontWeight: selected ? FontWeight.bold : null)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SecuritySection extends StatelessWidget {
  const _SecuritySection();

  static const _delays = [(0, 'Immediately'), (30, 'After 30 seconds'), (60, 'After 1 minute'), (300, 'After 5 minutes')];

  @override
  Widget build(BuildContext context) {
    final lock = AppLock.instance;
    return ListenableBuilder(
      listenable: lock,
      builder: (context, _) => Column(
        children: [
          SwitchListTile(
            secondary: const Icon(Icons.lock_outline),
            title: const Text('App lock'),
            subtitle: Text(lock.enabled ? 'PIN needed to open CamStudio' : 'Protect your documents with a PIN'),
            value: lock.enabled,
            onChanged: (on) async {
              if (on) {
                final pin = await askNewPin(context);
                if (pin == null) return;
                await lock.setPin(pin);
                if (lock.biometricAvailable) await lock.setBiometric(true);
                if (context.mounted) toast(context, 'App lock is on');
              } else {
                if (await confirm(context, 'Turn off the app lock?', ok: 'Turn off')) await lock.disable();
              }
            },
          ),
          if (lock.enabled) ...[
            if (lock.biometricAvailable)
              SwitchListTile(
                secondary: const Icon(Icons.fingerprint),
                title: const Text('Unlock with fingerprint / face'),
                value: lock.biometric,
                onChanged: lock.setBiometric,
              ),
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: const Text('Lock again'),
              subtitle: Text(_delays.firstWhere((d) => d.$1 == lock.delay, orElse: () => _delays[1]).$2),
              onTap: () async {
                final v = await showDialog<int>(
                  context: context,
                  builder: (d) => SimpleDialog(
                    title: const Text('Lock again when the app was away'),
                    children: [
                      for (final (s, label) in _delays)
                        SimpleDialogOption(
                          onPressed: () => Navigator.pop(d, s),
                          child: Row(children: [
                            Icon(s == lock.delay ? Icons.radio_button_checked : Icons.radio_button_off, size: 20),
                            const SizedBox(width: 12),
                            Text(label),
                          ]),
                        ),
                    ],
                  ),
                );
                if (v != null) await lock.setDelay(v);
              },
            ),
            ListTile(
              leading: const Icon(Icons.password),
              title: const Text('Change PIN'),
              onTap: () async {
                final pin = await askNewPin(context);
                if (pin == null) return;
                await lock.setPin(pin);
                if (context.mounted) toast(context, 'PIN changed');
              },
            ),
          ],
          SwitchListTile(
            secondary: const Icon(Icons.screenshot_monitor_outlined),
            title: const Text('Hide screen content'),
            subtitle: const Text('Blocks screenshots and shows a blank preview in recent apps'),
            value: lock.secureScreen,
            onChanged: lock.setSecureScreen,
          ),
        ],
      ),
    );
  }
}
