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
        iconTheme: const IconThemeData(size: _iconSize),
        iconButtonTheme: _iconButtons,
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark),
        iconTheme: const IconThemeData(size: _iconSize),
        iconButtonTheme: _iconButtons,
      ),
      // Android 15+ draws apps edge-to-edge. Keep every screen, bottom sheet and dialog
      // above the system navigation bar (and clear of side cut-outs in landscape).
      // A little smaller text everywhere (on top of the phone's own font size).
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: _Smaller(MediaQuery.textScalerOf(context)),
        ),
        child: ColoredBox(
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
      ),
      home: const HomePage(),
    ),
    );
  }
}

/// Default icon size of the app (Flutter's is 24).
const double _iconSize = 21;

final _iconButtons = IconButtonThemeData(style: IconButton.styleFrom(iconSize: _iconSize));

/// The phone's text scaling, then 90 % of that.
class _Smaller extends TextScaler {
  const _Smaller(this.base);
  final TextScaler base;
  static const factor = 0.9;

  @override
  double scale(double fontSize) => base.scale(fontSize) * factor;

  @override
  // ignore: deprecated_member_use
  double get textScaleFactor => base.textScaleFactor * factor;

  @override
  bool operator ==(Object other) => other is _Smaller && other.base == base;

  @override
  int get hashCode => base.hashCode;
}
