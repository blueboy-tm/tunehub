import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/search/presentation/search_page.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/app/router.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/features/settings/application/preferences_controller.dart';
import 'package:tunehub_app/features/media_extraction/application/engine_update_providers.dart';

/// Owns one restored discovery session for the application's lifetime.
class MusicApp extends StatefulWidget {
  final Discovery discovery;
  const MusicApp({super.key, required this.discovery});

  @override
  State<MusicApp> createState() => _MusicAppState();
}

class _MusicAppState extends State<MusicApp> {
  @override
  void didUpdateWidget(MusicApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.discovery != widget.discovery) {
      oldWidget.discovery.dispose();
    }
  }

  @override
  void dispose() {
    widget.discovery.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ProviderScope(
    key: ObjectKey(widget.discovery),
    overrides: [
      discoveryProvider.overrideWithValue(widget.discovery),
      navigationProvider.overrideWithValue(const TuneHubRouter()),
    ],
    child: const _AppView(),
  );
}

class _AppView extends ConsumerWidget {
  const _AppView();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preferences = ref.watch(preferencesControllerProvider);
    ref.listen(engineUpdatesProvider, (_, _) {});
    return MaterialApp(
      title: Brand.name,
      theme: Brand.theme(Brightness.light),
      darkTheme: Brand.theme(Brightness.dark),
      themeMode: preferences.theme,
      locale: preferences.persian ? const Locale('fa') : const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('fa')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const HomeScreen(),
    );
  }
}
