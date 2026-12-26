import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'l10n/app_localizations.dart';
import 'state/app_state.dart';
import 'theme.dart';
import 'ui/home_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ShuttleApp());
}

class ShuttleApp extends StatelessWidget {
  const ShuttleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => AppState()..boot(),
      child: const _ShuttleMaterialApp(),
    );
  }
}

class _ShuttleMaterialApp extends StatelessWidget {
  const _ShuttleMaterialApp();

  @override
  Widget build(BuildContext context) {
    // Only rebuild the app shell when the language changes, not on every
    // peer/transfer update.
    final localeCode = context.select<AppState, String>((s) => s.localeCode);
    final locale = switch (localeCode) {
      'zh' => const Locale('zh'),
      'en' => const Locale('en'),
      _ => null,
    };
    return MaterialApp(
      onGenerateTitle: (context) => AppLocalizations.of(context).appName,
      debugShowCheckedModeBanner: false,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: buildShuttleTheme(Brightness.light),
      darkTheme: buildShuttleTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      home: const HomePage(),
    );
  }
}
