import 'dart:async';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../features/playback/application/playback_controller.dart';
import '../features/playback/application/playback_discovery.dart';
import '../features/playback/presentation/player_sheets.dart';
import '../features/playback/presentation/playback_controls.dart';
import '../features/playback/application/quality_preferences.dart';
import '../features/settings/data/settings_storage.dart';
import '../features/library/application/library_dependencies.dart';
import '../features/library/domain/library_repository.dart';
import '../features/library/domain/playlist_repository.dart';
import '../features/history/domain/listening_history_repository.dart';
import '../features/history/application/listening_history_controller.dart';
import '../features/library/application/playlists_controller.dart';
import '../features/library/presentation/library_page.dart';
import '../features/library/presentation/playlists_page.dart';
import '../features/playback/application/background_playback.dart';
import 'package:tunehub_app/features/playback/presentation/mini_player.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/localization/app_locale.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/search/presentation/search_page.dart';
import 'package:tunehub_app/features/history/presentation/recently_viewed_page.dart';
import 'package:tunehub_app/features/settings/presentation/settings_page.dart';
import 'package:tunehub_app/shared/navigation/adaptive_shell.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/app/router.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/features/settings/application/preferences_controller.dart';
import 'package:tunehub_app/features/media_extraction/application/engine_update_providers.dart';

import '../features/offline_media/application/offline_media_providers.dart';
import '../features/offline_media/data/offline_media_store.dart';
import '../features/offline_media/domain/offline_media.dart';
import '../features/offline_media/application/network_availability.dart';
import '../features/offline_media/presentation/offline_media_page.dart';

/// Owns one restored discovery session for the application's lifetime.
class MusicApp extends StatefulWidget {
  final Discovery discovery;
  final OfflineMediaStore? offlineMediaStore;
  final Map<String, OfflineCatalog> offlineCatalogs;
  final BackgroundPlayback? backgroundPlayback;
  final LibraryRepository? libraryRepository;
  final PlaylistRepository? playlistRepository;
  final ListeningHistoryRepository? listeningHistoryRepository;
  const MusicApp({
    super.key,
    required this.discovery,
    this.offlineMediaStore,
    this.offlineCatalogs = const {},
    this.backgroundPlayback,
    this.libraryRepository,
    this.playlistRepository,
    this.listeningHistoryRepository,
  });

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
      offlineMediaStoreProvider.overrideWithValue(widget.offlineMediaStore),
      if (widget.offlineCatalogs.isNotEmpty)
        offlineCatalogProvider.overrideWithValue(Map.unmodifiable(widget.offlineCatalogs)),
      if (widget.libraryRepository != null)
        libraryRepositoryProvider.overrideWithValue(widget.libraryRepository!),
      if (widget.playlistRepository != null)
        playlistRepositoryProvider.overrideWithValue(widget.playlistRepository!),
      if (widget.listeningHistoryRepository != null)
        listeningHistoryRepositoryProvider.overrideWithValue(widget.listeningHistoryRepository!),
      playbackQualityStorageProvider.overrideWithValue(SettingsStorage(widget.discovery.repository)),
      playbackDiscoveryEntryProvider.overrideWithValue(widget.discovery.entryFor),
      if (widget.backgroundPlayback != null)
        backgroundPlaybackProvider.overrideWithValue(widget.backgroundPlayback),
      navigationProvider.overrideWithValue(const TuneHubRouter()),
      sourcePickerOpenerProvider.overrideWithValue((context, item) => openSourcePicker(context, item: item)),
    ],
    child: const _AppView(),
  );
}

class _AppView extends ConsumerStatefulWidget {
  const _AppView();

  @override
  ConsumerState<_AppView> createState() => _AppViewState();
}

class _AppViewState extends ConsumerState<_AppView> with WidgetsBindingObserver {
  final _searchFocus = FocusNode(debugLabel: 'Music search');
  bool get _mobile => defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (_mobile && (lifecycle == AppLifecycleState.hidden || lifecycle == AppLifecycleState.paused)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) didChangeAppLifecycleState(WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed);
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_mobile || !mounted) return;
    // Inactive alone includes transient focus changes; do not pause/resume
    // audio or toggle decoding on every interruption.
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused ||
        state == AppLifecycleState.resumed) {
      unawaited(ref.read(playbackControllerProvider.notifier).setVideoForeground(
          state == AppLifecycleState.resumed));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchFocus.dispose();
    super.dispose();
  }
  final _navigator = GlobalKey<NavigatorState>();
  bool _showingNowPlaying = false;

  Future<void> _openNowPlaying() async {
    final context = _navigator.currentContext;
    if (context == null || _showingNowPlaying) return;
    _showingNowPlaying = true;
    try {
      await openAppPage(context, AppPage.nowPlaying);
    } finally {
      _showingNowPlaying = false;
    }
  }

  KeyEventResult _handleShortcut(FocusNode node, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (event is! KeyDownEvent || keyboard.isAltPressed || keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyF &&
        keyboard.isControlPressed != keyboard.isMetaPressed) {
      final search = _searchFocus.context;
      if (!_showingNowPlaying && _searchFocus.canRequestFocus &&
          search != null && ModalRoute.isCurrentOf(search) == true) {
        _searchFocus.requestFocus();
        return KeyEventResult.handled;
      }
    }
    if (event.logicalKey != LogicalKeyboardKey.space ||
        keyboard.isControlPressed || keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus?.findAncestorWidgetOfExactType<EditableText>() != null ||
        !canToggleTransport(ref.read(playbackControllerProvider))) {
      return KeyEventResult.ignored;
    }
    unawaited(ref.read(playbackControllerProvider.notifier).toggle());
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final preferences = ref.watch(preferencesControllerProvider);
    ref.listen(desktopRuntimeWarmupProvider, (_, _) {});
    ref.listen(engineUpdatesProvider, (_, _) {});
    final offline = ref.watch(offlineMediaStoreProvider) != null &&
        ref.watch(offlineNavigationProvider).value == true;
    return MaterialApp(
      navigatorKey: _navigator,
      title: Brand.name,
      scrollBehavior: const BrandScrollBehavior(),
      theme: Brand.theme(Brightness.light),
      darkTheme: Brand.theme(Brightness.dark),
      themeMode: preferences.theme,
      locale: explicitAppLocale(preferences.localeTag),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      localeListResolutionCallback: resolveAppLocale,
      builder: (context, child) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _handleShortcut,
        child: child!,
      ),
      home: IndexedStack(index: offline ? 1 : 0, children: [
        ExcludeFocus(excluding: offline, child: TickerMode(enabled: !offline, child: AdaptiveShell(
        search: (_) => HomeScreen(searchFocus: _searchFocus),
        recent: (_) => const RecentlyViewed(),
        settings: (_) => const SettingsScreen(),
        library: ref.watch(libraryRepositoryProvider) == null
            ? null : (_) => const LibraryPage(),
        playlists: ref.watch(playlistRepositoryProvider) == null
            ? null : (_) => const PlaylistsPage(),
        player: MiniPlayer(onOpen: _openNowPlaying),
      ))),
      if (offline) OfflineMediaPage(player: MiniPlayer(onOpen: _openNowPlaying))
      else const SizedBox.shrink(),
      ]),

    );
  }
}
