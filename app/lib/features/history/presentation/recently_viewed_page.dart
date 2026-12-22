import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/domain/catalog_sort.dart';
import 'package:tunehub_app/shared/application/sort_preferences.dart';
import 'package:tunehub_app/shared/widgets/sort_menu.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/history/application/recently_viewed_controller.dart';
import 'package:tunehub_app/features/history/application/listening_history_controller.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';
import 'package:tunehub_app/shared/widgets/catalog_anchor.dart';

class RecentlyViewed extends ConsumerStatefulWidget {
  const RecentlyViewed({super.key});

  @override
  ConsumerState<RecentlyViewed> createState() => _RecentlyViewedState();
}

class _RecentlyViewedState extends ConsumerState<RecentlyViewed> {
  final _anchor = CatalogAnchor();
  final _projection = CatalogSortProjection();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _anchor.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Read size so the anchor can capture changes before resize layout.
    final size = MediaQuery.sizeOf(context);
    final result = ref.watch(recentlyViewedProvider);
    final selected = ref.watch(sortPreferencesProvider)['recent'] ?? MusicSort.original;
    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.recentlyViewed),
        actions: [
          if (ref.watch(listeningHistoryRepositoryProvider) != null)
            TextButton(
              onPressed: () => openAppPage(context, AppPage.listeningHistory),
              child: Text(AppLocalizations.of(context)!.listeningHistory),
            ),
        ],
      ),
      body: result.when(
        loading: () => Center(child: ContentState.loading(context)),
        error: (error, _) => Center(child: ContentState(
          kind: ContentStateKind.error,
          message: AppLocalizations.of(context)!.couldNotReadHistory,
          action: TextButton(
            onPressed: () => ref.invalidate(recentlyViewedRecordsProvider),
            child: Text(AppLocalizations.of(context)!.retry),
          ),
        )),
        data: (rows) => rows.isEmpty
            ? Center(child: ContentState(
                kind: ContentStateKind.empty,
                message: AppLocalizations.of(context)!.noRecentlyViewedItems,
              ))
            : Align(alignment: Alignment.topCenter,
                child: SizedBox(width: size.width, child: _list(context, rows, selected))),
      ),
    );
  }

  Widget _list(BuildContext context, List<MusicItem> rows, MusicSort selected) {
    _anchor.capture('recent');
    final sorted = _projection.project('recent', catalogSortRows(rows, (item) =>
        item.source['key'] ?? item.source['presentation_id'] ??
        item.source['canonical_id'] ?? item.links.values.firstOrNull ?? item.name), selected);
    final indexes = {for (final (i, row) in sorted.indexed) ValueKey(row.id): i};
    return Column(children: [
      Align(
        alignment: AlignmentDirectional.centerEnd,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SortMenu(
            options: const [MusicSort.original, MusicSort.titleAsc, MusicSort.titleDesc],
            selected: selected,
            defaultLabel: AppLocalizations.of(context)!.sortRecent,
            onSelected: (sort) {
              if (_scroll.positions.length == 1) _scroll.jumpTo(0);
              ref.read(sortPreferencesProvider.notifier).select('recent', sort);
            },
          ),
        ),
      ),
      Expanded(child: SortInteraction(
        onActivity: (active) {
          _projection.busy = active;
          if (!active && _projection.pending && mounted) {
            setState(() => _projection.pending = false);
          }
        },
        child: ListView.builder(
          controller: _scroll,
          itemCount: sorted.length,
          findChildIndexCallback: (key) => indexes[key],
          itemBuilder: (context, i) {
            final row = sorted[i];
            return CatalogAnchorRow(
              key: ValueKey(row.id),
              anchor: _anchor,
              section: ('recent', row.item.kind),
              identity: row.id,
              aliases: row.item.links.values.toSet(),
              child: ItemTile(item: row.item),
            );
          },
        ),
      )),
    ]);
  }
}
