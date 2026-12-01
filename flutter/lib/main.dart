import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'pages/home_page.dart';
import 'widgets/lock_screen.dart';
import 'services/app_lock.dart';
import 'services/intent_service.dart';
import 'services/recent_store.dart';
import 'services/text_index.dart';
import 'services/theme_controller.dart';
import 'services/crash_log.dart';
import 'services/expiry_service.dart';
import 'services/folder_lock.dart';
import 'services/update_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await pdfrxFlutterInitialize();
  await RecentStore.instance.load();
  await ThemeController.instance.load();
  await TextIndex.instance.load();
  await AppLock.instance.load();
  await UpdateService.instance.load();
  await CrashLog.instance.init('${UpdateService.instance.currentVersion} (build ${UpdateService.instance.currentBuild})');
  await ExpiryService.instance.load();
  await FolderLock.instance.load();
  runApp(const PdfStudioApp());
}

final navigatorKey = GlobalKey<NavigatorState>();

class PdfStudioApp extends StatefulWidget {
  const PdfStudioApp({super.key});

  @override
  State<PdfStudioApp> createState() => _PdfStudioAppState();
}

class _PdfStudioAppState extends State<PdfStudioApp> {
  @override
  void initState() {
    super.initState();
    // PDFs handed over by other apps ("Open with" / "Share").
    IntentService.instance.start((path) {
      final nav = navigatorKey.currentState;
      if (nav != null) openPdfInViewer(nav.context, path);
    });
  }

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFFB70228);
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeController.instance,
      builder: (context, mode, _) => MaterialApp(
      title: 'CamStudio',
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      themeMode: mode,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark),
      ),
      // Android 15+ draws apps edge-to-edge. Keep every screen, bottom sheet and dialog
      // above the system navigation bar (and clear of side cut-outs in landscape).
      builder: (context, child) => ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: SafeArea(
          top: false,
          // The DocScanner camera (doclens) still uses package:flutter/material;
          // the bridge gives it this app's theme and localizations.
          // ignore: deprecated_member_use
          child: MaterialUiCompatibilityBridge(
            child: ListenableBuilder(
              listenable: AppLock.instance,
              builder: (context, _) => Stack(
                fit: StackFit.expand,
                children: [
                  // hidden (not just covered) while locked, so nothing shows through
                  Offstage(offstage: AppLock.instance.locked, child: child ?? const SizedBox.shrink()),
                  if (AppLock.instance.locked) const Positioned.fill(child: LockScreen()),
                ],
              ),
            ),
          ),
        ),
      ),
      home: const HomePage(),
    ),
    );
  }
}
