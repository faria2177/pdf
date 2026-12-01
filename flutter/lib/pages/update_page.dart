import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/update_service.dart';
import '../widgets/dialogs.dart';
import '../widgets/result_actions.dart' show formatBytes;

String _date(DateTime? d) {
  if (d == null) return '';
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final l = d.toLocal();
  return '${l.day} ${m[l.month - 1]} ${l.year}';
}

/// Release notes (simple Markdown: headings, bullets, bold) as widgets.
class NotesView extends StatelessWidget {
  const NotesView(this.notes, {super.key});
  final String notes;

  static bool _skip(String l) =>
      l.startsWith('Install the') || l.startsWith('Commit ') || l.trim() == '---';

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final lines = notes.split('\n').map((l) => l.trimRight()).where((l) => l.trim().isNotEmpty && !_skip(l.trim()));
    if (lines.isEmpty) return Text('No notes for this version.', style: t.bodySmall);
    String clean(String s) => s.replaceAll('**', '').replaceAll('`', '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final raw in lines)
          if (raw.trimLeft().startsWith('#'))
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 2),
              child: Text(clean(raw.replaceFirst(RegExp(r'^\s*#+\s*'), '')),
                  style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            )
          else if (RegExp(r'^\s*[-*•]\s+').hasMatch(raw))
            Padding(
              padding: EdgeInsets.only(left: raw.startsWith('  ') ? 16 : 0, bottom: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('•  '),
                  Expanded(child: Text(clean(raw.replaceFirst(RegExp(r'^\s*[-*•]\s+'), '')))),
                ],
              ),
            )
          else
            Padding(padding: const EdgeInsets.only(bottom: 3), child: Text(clean(raw))),
      ],
    );
  }
}

/// "CamStudio 1.16.0 is available" with what's new, Later / Update, and the
/// download progress. Ends in the system installer.
Future<void> showUpdateSheet(BuildContext context, AppRelease r) async {
  await UpdateService.instance.markShown(r);
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _UpdateSheet(release: r),
  );
}

class _UpdateSheet extends StatefulWidget {
  const _UpdateSheet({required this.release});
  final AppRelease release;

  @override
  State<_UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<_UpdateSheet> {
  double? _progress;
  bool _downloading = false;
  int _got = 0, _total = 0;
  String? _error;

  Future<void> _update() async {
    final svc = UpdateService.instance;
    if (!await svc.canInstall()) {
      if (!mounted) return;
      final ok = await confirm(
        context,
        'To install updates, allow CamStudio to "Install unknown apps" on the next screen, then come back and tap Update again.',
        ok: 'Open settings',
        title: 'Permission needed',
      );
      if (ok) await svc.openInstallSettings();
      return;
    }
    setState(() {
      _downloading = true;
      _error = null;
      _progress = null;
    });
    try {
      final f = await svc.download(widget.release, (v, got, total) {
        if (mounted) {
          setState(() {
            _progress = v;
            _got = got;
            _total = total;
          });
        }
      });
      if (!mounted) return;
      setState(() => _downloading = false);
      if (!await svc.install(f) && mounted) {
        setState(() => _error = "Couldn't open the installer.");
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _downloading = false;
          _error = '$e'.replaceFirst('Exception: ', '');
        });
      }
    }
  }

  @override
  void dispose() {
    if (_downloading) UpdateService.instance.cancelDownload();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.release;
    final svc = UpdateService.instance;
    final apk = r.apkFor(svc.abis);
    final newer = svc.newer.isEmpty ? [r] : svc.newer;
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .8),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                CircleAvatar(
                    backgroundColor: scheme.primaryContainer,
                    child: Icon(Icons.system_update, color: scheme.onPrimaryContainer)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('CamStudio ${r.version} is available', style: Theme.of(context).textTheme.titleMedium),
                    Text(
                      'Build ${r.build} · ${_date(r.published)}'
                      '${apk != null && apk.size > 0 ? ' · ${formatBytes(apk.size)}' : ''}\n'
                      'Installed: ${svc.currentVersion} (build ${svc.currentBuild})',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ]),
                ),
              ]),
              const SizedBox(height: 12),
              Text("What's new", style: Theme.of(context).textTheme.titleSmall),
              const Divider(),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final n in newer) ...[
                        if (newer.length > 1)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text('${n.version} (build ${n.build}) · ${_date(n.published)}',
                                style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600)),
                          ),
                        NotesView(n.notes),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (_downloading) ...[
                LinearProgressIndicator(value: _progress),
                const SizedBox(height: 6),
                Text(
                  _total > 0 ? 'Downloading ${formatBytes(_got)} of ${formatBytes(_total)}' : 'Downloading…',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_error!, style: TextStyle(color: scheme.error)),
                ),
              Row(children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      if (_downloading) svc.cancelDownload();
                      Navigator.pop(context);
                    },
                    child: Text(_downloading ? 'Cancel' : 'Later'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _downloading || apk == null ? null : _update,
                    icon: const Icon(Icons.download),
                    label: Text(_error != null ? 'Try again' : 'Update'),
                  ),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}

/// All versions with their notes ("Release notes" in Settings).
class ReleaseNotesPage extends StatefulWidget {
  const ReleaseNotesPage({super.key});

  @override
  State<ReleaseNotesPage> createState() => _ReleaseNotesPageState();
}

class _ReleaseNotesPageState extends State<ReleaseNotesPage> {
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (UpdateService.instance.releases.isEmpty) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await UpdateService.instance.check();
    } catch (e) {
      _error = '$e'.replaceFirst('Exception: ', '');
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final svc = UpdateService.instance;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Release notes'), actions: [
        IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _loading ? null : _load),
      ]),
      body: _loading && svc.releases.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : svc.releases.isEmpty
              ? Center(child: Text(_error ?? 'No releases found'))
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    for (final r in svc.releases)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Expanded(
                                  child: Text('${r.version}  ·  build ${r.build}',
                                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                                ),
                                if (r.build == svc.currentBuild)
                                  Chip(label: const Text('Installed'), visualDensity: VisualDensity.compact)
                                else if (r.build > svc.currentBuild)
                                  Chip(
                                    label: const Text('New'),
                                    visualDensity: VisualDensity.compact,
                                    backgroundColor: scheme.primaryContainer,
                                  ),
                              ]),
                              Text(_date(r.published), style: Theme.of(context).textTheme.bodySmall),
                              const SizedBox(height: 6),
                              NotesView(r.notes),
                              Row(children: [
                                TextButton(
                                  onPressed: () => launchUrl(Uri.parse(r.url), mode: LaunchMode.externalApplication),
                                  child: const Text('Open on GitHub'),
                                ),
                                const Spacer(),
                                if (r.build > svc.currentBuild && r == svc.releases.first)
                                  FilledButton(onPressed: () => showUpdateSheet(context, r), child: const Text('Update')),
                              ]),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }
}

/// Settings → Updates.
class UpdateSection extends StatefulWidget {
  const UpdateSection({super.key});

  @override
  State<UpdateSection> createState() => _UpdateSectionState();
}

class _UpdateSectionState extends State<UpdateSection> {
  bool _checking = false;

  Future<void> _check() async {
    setState(() => _checking = true);
    try {
      final r = await UpdateService.instance.check();
      if (!mounted) return;
      if (r != null) {
        await showUpdateSheet(context, r);
      } else {
        toast(context, "You're on the latest version");
      }
    } catch (e) {
      if (mounted) toast(context, '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final svc = UpdateService.instance;
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<AppRelease?>(
      valueListenable: svc.available,
      builder: (context, avail, _) => Column(
        children: [
          if (avail != null)
            ListTile(
              leading: Badge(child: Icon(Icons.system_update, color: scheme.primary)),
              title: Text('Update available: ${avail.version}'),
              subtitle: Text('Build ${avail.build} · tap to see what\'s new and update'),
              tileColor: scheme.primaryContainer.withValues(alpha: .35),
              onTap: () => showUpdateSheet(context, avail),
            ),
          ListTile(
            leading: const Icon(Icons.system_update_alt),
            title: const Text('Check for updates'),
            subtitle: Text('Installed: ${svc.currentVersion.isEmpty ? '—' : svc.currentVersion} '
                '(build ${svc.currentBuild})'
                '${svc.lastCheck != null ? ' · last checked ${_ago(svc.lastCheck!)}' : ''}'),
            trailing: _checking ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : null,
            onTap: _checking ? null : _check,
          ),
          ValueListenableBuilder<bool>(
            valueListenable: svc.autoCheck,
            builder: (context, on, _) => SwitchListTile(
              secondary: const Icon(Icons.notifications_active_outlined),
              title: const Text('Notify me about new versions'),
              subtitle: const Text('Checks GitHub about twice a day and when the app opens'),
              value: on,
              onChanged: svc.setAutoCheck,
            ),
          ),
          ListTile(
            leading: const Icon(Icons.new_releases_outlined),
            title: const Text('Release notes'),
            subtitle: const Text('What changed in each version'),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ReleaseNotesPage())),
          ),
        ],
      ),
    );
  }

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }
}
