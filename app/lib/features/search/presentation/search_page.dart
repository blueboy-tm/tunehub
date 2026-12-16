import 'package:flutter/material.dart';
import 'package:tunehub_app/features/search/presentation/search_home.dart';
import 'search_result_sections.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/domain/catalog_sort.dart';
import 'package:tunehub_app/shared/application/sort_preferences.dart';
import 'package:tunehub_app/shared/widgets/sort_menu.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/features/search/application/search_controller.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';
import 'package:tunehub_app/shared/widgets/catalog_anchor.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key, required this.searchFocus});

  final FocusNode searchFocus;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final _input = TextEditingController();
  FocusNode get _focus => widget.searchFocus;
  MusicKind? _kind;
  ReleaseType? _release;
  final _anchor = CatalogAnchor();
  final _sortProjection = CatalogSortProjection();
  final _scroll = ScrollController();
  String? _lastQuery;
  bool _showSources = false;

  @override
  void initState() {
    super.initState();
    _input.text = ref.read(searchControllerProvider).query;
  }

  void _searchFromHistory(String query) {
    _input.text = query;
    ref.read(searchControllerProvider.notifier).submit(query);
    _focus.unfocus();
  }

  void _activity(bool active) {
    _sortProjection.busy = active;
    if (!active && _sortProjection.pending && mounted) {
      setState(() => _sortProjection.pending = false);
    }
  }

  void _chooseSort(Object scope, MusicSort sort) {
    if (_scroll.positions.length == 1) _scroll.jumpTo(0);
    ref.read(sortPreferencesProvider.notifier).select(scope, sort);
  }

  // A category choice is intentional navigation within the same search.
  // It never submits another query or changes the loaded provider results.
  void _selectKind(MusicKind? kind) {
    if (_kind == kind && _release == null) return;
    _focus.unfocus();
    if (_scroll.positions.length == 1) _scroll.jumpTo(0);
    setState(() {
      _sortProjection.busy = false;
      _kind = kind;
      _release = null;
    });
  }

  @override
  void dispose() {
    _anchor.dispose();
    _scroll.dispose();
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Rebuild and capture the old row geometry on window/viewport changes.
    final viewportSize = MediaQuery.sizeOf(context);
    final view = ref.watch(searchControllerProvider);
    final controller = ref.read(searchControllerProvider.notifier);
    final preferences = ref.watch(sortPreferencesProvider);
    final l = AppLocalizations.of(context)!;
    if (_lastQuery != view.query) {
      _sortProjection.clear();
      _sortProjection.busy = false;
      _lastQuery = view.query;
      _showSources = false;
    }
    final fields = switch (_kind) {
      MusicKind.artist => {SortField.title},
      MusicKind.album => {SortField.title, SortField.artist, SortField.releaseDate},
      MusicKind.track => {SortField.title, SortField.artist, SortField.releaseDate, SortField.duration},
      null => {SortField.title},
    };
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: viewportSize.width.clamp(0.0, 1000.0).toDouble()),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final filtered = view.rows
                      .where((item) => _kind == null || item.kind == _kind)
                      .where(
                        (item) =>
                            _release == null || item.releaseType == _release,
                      )
                      .toList();
                  final sortScope = ('search', _kind, _release);
                  final options = availableMusicSorts(filtered, fields);
                  final requested = preferences[sortScope] ?? MusicSort.original;
                  final selected = options.contains(requested) ? requested : MusicSort.original;
                  final scope = (view.query, _kind, _release);
                  _anchor.capture(scope);
                  final items = _sortProjection.project(scope,
                    catalogSortRows(filtered, (item) =>
                        item.source['presentation_id'] ?? controller.keyFor(item)),
                    selected,
                  );
                  final showPartial = items.isNotEmpty &&
                      (view.error != null || (!view.searching && view.hasProviderFailure));
                  final trackContext = _kind == MusicKind.track ? items.map((row) => row.item).toList(growable: false) : null;
                  final indexes = {
                    for (final (index, row) in items.indexed)
                      ValueKey(row.id): index,
                  };
                  final overview = _kind == null
                      ? groupSearchResults(items)
                      : const <MusicKind, List<CatalogSortRow>>{};
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const Key('search-field'),
                              controller: _input,
                              focusNode: _focus,
                              // Flutter's default outside-tap behavior keeps touch focus.
                              onTapOutside: (_) => _focus.unfocus(),
                              textInputAction: TextInputAction.search,
                              onChanged: controller.submit,
                              onSubmitted: (value) {
                                _focus.unfocus();
                                controller.submit(value);
                              },
                              decoration: InputDecoration(
                                labelText: AppLocalizations.of(context)!.searchMusic,
                                hintText: AppLocalizations.of(context)!.artistAlbumOrTrack,
                                prefixIcon: const Icon(AppIcons.search),
                                suffixIcon: view.query.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: AppLocalizations.of(context)!.clearSearch,
                                        icon: const Icon(AppIcons.x),
                                        onPressed: () {
                                          _input.clear();
                                          controller.submit('');
                                        },
                                      ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filledTonal(
                            tooltip: AppLocalizations.of(context)!.searchHistory,
                            icon: const Icon(AppIcons.history),
                            onPressed: () async {
                              final selected = await showModalBottomSheet<String>(
                                context: context,
                                builder: (context) => Consumer(
                                  builder: (context, ref, _) {
                                    final historySort = ref.watch(sortPreferencesProvider)['search-history'] ?? MusicSort.original;
                                    final history = sortHistoryQueries(view.history, historySort);
                                    return SafeArea(
                                        child: ListView(
                                          shrinkWrap: true,
                                          children: [
                                            if (history.isNotEmpty)
                                              Padding(
                                                padding: const EdgeInsets.symmetric(horizontal: 16),
                                                child: SortMenu(
                                                  options: const [MusicSort.original, MusicSort.titleAsc, MusicSort.titleDesc],
                                                  selected: historySort,
                                                  defaultLabel: AppLocalizations.of(context)!.sortRecent,
                                                  onSelected: (sort) => ref.read(sortPreferencesProvider.notifier).select('search-history', sort),
                                                ),
                                              ),
                                            if (view.history.isEmpty)
                                              ListTile(
                                                title: Text(
                                                  AppLocalizations.of(context)!.noSearchesYet,
                                                ),
                                              ),
                                            for (final query in history)
                                              ListTile(
                                                leading: const Icon(AppIcons.history),
                                                title: Text(query),
                                                onTap: () => Navigator.pop(context, query),
                                              ),
                                          ],
                                        ),
                                      );
                                  },
                                ),
                              );
                              if (selected != null && mounted) {
                                _searchFromHistory(selected);
                              }
                            },
                          ),
                        ],
                      ),
                      Expanded(
                        child: view.query.isEmpty
                            ? SearchHome(
                                history: view.history,
                                onSearch: _searchFromHistory,
                                onFocusSearch: _focus.requestFocus,
                              )
                            : SortInteraction(
                                key: ValueKey(scope),
                                onActivity: _activity,
                                child: NotificationListener<ScrollUpdateNotification>(
                                  onNotification: (notification) {
                                    if (notification.metrics.pixels > 0) {
                                      controller.lockOrder();
                                    }
                                    return false;
                                  },
                                  child: CustomScrollView(
                                    controller: _scroll,
                                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                                    key: PageStorageKey(('search-scroll', view.query, _kind, _release)),
                                    slivers: [
                                      SliverToBoxAdapter(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.stretch,
                                          children: [
                                            const SizedBox(height: 14),
                                            Wrap(
                                              spacing: 8,
                                              runSpacing: 4,
                                              children: [
                                                ChoiceChip(
                                                  label: Text(AppLocalizations.of(context)!.all),
                                                  selected: _kind == null,
                                                  onSelected: (_) => _selectKind(null),
                                                ),
                                                for (final kind in MusicKind.values)
                                                  ChoiceChip(
                                                    label: Text(kindName(context, kind)),
                                                    selected: _kind == kind,
                                                    onSelected: (_) => _selectKind(kind),
                                                  ),
                                              ],
                                            ),
                                            if (_kind == MusicKind.album)
                                              Wrap(
                                                spacing: 8,
                                                children: [
                                                  for (final type in releaseSections)
                                                    ChoiceChip(
                                                      label: Text(releaseName(context, type)),
                                                      selected: _release == type,
                                                      onSelected: (selected) => setState(
                                                        () {
                                                          _sortProjection.busy = false;
                                                          _release = selected ? type : null;
                                                        },
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            if (items.isNotEmpty)
                                              Wrap(
                                                crossAxisAlignment: WrapCrossAlignment.center,
                                                alignment: WrapAlignment.spaceBetween,
                                                children: [
                                                  SortMenu(
                                                    key: const Key('search-sort'),
                                                    options: options,
                                                    selected: selected,
                                                    onSelected: (sort) => _chooseSort(sortScope, sort),
                                                  ),
                                                  if (selected != MusicSort.original)
                                                    Text(AppLocalizations.of(context)!.sortLoadedOnly,
                                                        style: Theme.of(context).textTheme.bodySmall),
                                                ],
                                              ),
                                            const SizedBox(height: BrandSpace.sm),
                                            if (view.enabled.isNotEmpty)
                                              Align(
                                                alignment: AlignmentDirectional.centerStart,
                                                child: TextButton.icon(
                                                  key: const Key('search-source-status'),
                                                  onPressed: () => setState(() => _showSources = !_showSources),
                                                  icon: Icon(_showSources ? AppIcons.info : AppIcons.dotsThree),
                                                  label: Text(
                                                    _showSources ? l.searchSourceStatus :
                                                    view.searching ? l.searchSourceProgress :
                                                    view.hasProviderFailure || view.error != null
                                                        ? l.searchSourceIncomplete
                                                        : l.searchSourceReady,
                                                  ),
                                                ),
                                              ),
                                            if (_showSources)
                                              ProviderStatus(statuses: view.snapshot?.providers ?? {}),
                                            CatalogProgress(active: view.searching),
                                          ],
                                        ),
                                      ),
                                      if (items.isEmpty)
                                        SliverToBoxAdapter(
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(vertical: BrandSpace.md),
                                            child: view.searching
                                                ? const CatalogSkeleton(key: Key('search-skeleton'))
                                                : view.enabled.isEmpty
                                                    ? ContentState(
                                                        kind: ContentStateKind.empty,
                                                        message: l.enableAProviderInSettings,
                                                        action: TextButton(
                                                          onPressed: () => openAppPage(context, AppPage.settings),
                                                          child: Text(l.settings),
                                                        ),
                                                      )
                                                    : view.error != null || view.hasProviderFailure
                                                        ? ContentState(
                                                            kind: ContentStateKind.error,
                                                            message: l.searchFailed,
                                                            action: TextButton(onPressed: controller.retry, child: Text(l.retry)),
                                                          )
                                                        : ContentState(
                                                            kind: ContentStateKind.empty,
                                                            message: l.noMatchingResults,
                                                          ),
                                          ),
                                        )
                                      else if (_kind == null) ...[
                                        for (final kind in searchSectionOrder)
                                          if (overview[kind]!.isNotEmpty)
                                            SearchResultSection(
                                              key: ValueKey(('search-section', kind)),
                                              kind: kind,
                                              rows: overview[kind]!,
                                              width: constraints.maxWidth,
                                              anchor: _anchor,
                                              onViewMore: () => _selectKind(kind),
                                            ),
                                      ] else
                                        SliverList.builder(
                                          itemCount: items.length,
                                          findChildIndexCallback: (key) => indexes[key],
                                          itemBuilder: (context, index) {
                                            final sorted = items[index];
                                            final result = sorted.item;
                                            return CatalogAnchorRow(
                                              key: ValueKey(sorted.id),
                                              anchor: _anchor,
                                              section: ('search', result.kind),
                                              identity: sorted.id,
                                              aliases: result.links.values.toSet(),
                                              child: ItemTile(item: result, compact: true,
                                                playbackContext: trackContext,
                                                playbackIndex: index, playbackLabel: l.search),
                                            );
                                          },
                                        ),
                                      if (showPartial)
                                        SliverToBoxAdapter(
                                          child: ContentState(
                                            key: const Key('search-partial'),
                                            kind: ContentStateKind.error,
                                            message: l.partialResults,
                                            action: TextButton(
                                              onPressed: view.searching ? null : controller.retry,
                                              child: Text(l.retry),
                                            ),
                                          ),
                                        ),
                                      const SliverToBoxAdapter(child: SizedBox(height: BrandSpace.xl)),
                                    ],
                                  ),
                                ),
                              ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
