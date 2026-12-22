import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/domain/catalog_sort.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:tunehub_app/shared/widgets/catalog_anchor.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';
import 'package:tunehub_app/shared/widgets/context_actions.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';

const searchSectionOrder = [MusicKind.artist, MusicKind.album, MusicKind.track];

/// Local projection of the existing reconciled and sorted rows. Preserve
/// identity, occurrence keys and the relative order inside each category.
Map<MusicKind, List<CatalogSortRow>> groupSearchResults(
  List<CatalogSortRow> rows,
) {
  final groups = {
    for (final kind in searchSectionOrder) kind: <CatalogSortRow>[],
  };
  for (final row in rows) {
    groups[row.item.kind]!.add(row);
  }
  return groups;
}

/// A lazy section of the vertical search viewport, with independent artwork
/// rails. The full category
/// remains available through the existing filter; no new provider work.
class SearchResultSection extends StatelessWidget {
  const SearchResultSection({
    super.key,
    required this.kind,
    required this.rows,
    required this.width,
    required this.anchor,
    required this.onViewMore,
  });

  final MusicKind kind;
  final List<CatalogSortRow> rows;
  final double width;
  final CatalogAnchor anchor;
  final VoidCallback onViewMore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final title = kindName(context, kind);
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final rail = kind != MusicKind.track && width >= 280 && textScale <= 1.4;
    // Preserve equal card heights while reserving room for the scaled labels.
    final labelGrowth = (textScale - 1).clamp(0.0, 1.0) * 64;
    // A partial next card hints at swiping on phones. Do not squeeze the
    // artwork to a fixed number of columns on wide or narrow screens.
    final tileWidth = width >= 850 ? 176.0 : width >= 640 ? 160.0 : 144.0;
    final limit = kind == MusicKind.track ? 4 : rail ? 12 : 3;
    final preview = rows.take(limit).toList(growable: false);
    final indexes = {
      for (final (index, row) in preview.indexed) ValueKey(row.id): index,
    };
    final showMore = rows.length > limit ||
        (rail && rows.length * (tileWidth + BrandSpace.md) - BrandSpace.md > width);

    final tracks = kind == MusicKind.track ? rows.map((row) => row.item).toList(growable: false) : null;
    Widget rowAt(int index) {
      final row = preview[index];
      return CatalogAnchorRow(
        key: ValueKey(row.id),
        anchor: anchor,
        section: ('search', kind),
        identity: row.id,
        aliases: row.item.links.values.toSet(),
        child: ItemTile(item: row.item, compact: true,
          playbackContext: tracks,
          playbackIndex: kind == MusicKind.track ? index : null, playbackLabel: title),
      );
    }

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: BrandSpace.lg, bottom: BrandSpace.sm),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: BrandSpace.sm,
              runSpacing: BrandSpace.xs,
              children: [
                Semantics(
                  header: true,
                  child: Text(title, style: theme.textTheme.titleLarge),
                ),
                if (showMore)
                  TextButton.icon(
                    key: ValueKey(('search-view-more', kind)),
                    onPressed: onViewMore,
                    iconAlignment: IconAlignment.end,
                    icon: Icon(AppIcons.forward(context), size: 16),
                    label: Text(l.searchViewMore),
                  ),
              ],
            ),
          ),
        ),
        if (rail)
          SliverToBoxAdapter(
            // Anchor the rail as one vertical row. Its children belong to a
            // different (horizontal) scroll position and must not participate
            // in the vertical CatalogAnchor geometry.
            child: CatalogAnchorRow(
              anchor: anchor,
              section: ('search', kind),
              identity: ('search-rail', kind),
              aliases: const <String>{},
              child: SizedBox(
                height: tileWidth + (kind == MusicKind.artist ? 110 : 132) + labelGrowth,
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(
                    dragDevices: {
                      ...ScrollConfiguration.of(context).dragDevices,
                      PointerDeviceKind.mouse,
                    },
                  ),
                  child: ListView.builder(
                    key: PageStorageKey(('search-rail', kind)),
                    primary: false,
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.zero,
                    itemExtent: tileWidth + BrandSpace.md,
                    itemCount: preview.length,
                    findChildIndexCallback: (key) => indexes[key],
                    itemBuilder: (_, index) {
                      final row = preview[index];
                      return Padding(
                        key: ValueKey(row.id),
                        padding: const EdgeInsetsDirectional.only(end: BrandSpace.md),
                        child: _SearchArtworkCard(item: row.item),
                      );
                    },
                  ),
                ),
              ),
            ),
          )
        else
          SliverList.builder(
            itemCount: preview.length,
            findChildIndexCallback: (key) => indexes[key],
            itemBuilder: (_, index) => rowAt(index),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: BrandSpace.sm)),
      ],
    );
  }
}

class _SearchArtworkCard extends ConsumerStatefulWidget {
  const _SearchArtworkCard({required this.item});
  final MusicItem item;

  @override
  ConsumerState<_SearchArtworkCard> createState() => _SearchArtworkCardState();
}

class _SearchArtworkCardState extends ConsumerState<_SearchArtworkCard> {
  final _menu = GlobalKey<ContextActionsButtonState>();

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final access = ref.watch(artworkAccessProvider);
    final selection = ref.watch(providerPolicyControllerProvider);
    final artist = item.kind == MusicKind.artist;
    final providers = selection.priority.where(item.links.containsKey);
    final credits = item.artists.join(', ');

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showDetail(context, item),
        onLongPress: () => _menu.currentState?.open(),
        onSecondaryTap: () => _menu.currentState?.open(),
        child: Padding(
          padding: const EdgeInsets.all(BrandSpace.sm),
          child: LayoutBuilder(builder: (context, constraints) {
            final size = constraints.maxWidth;
            final art = Artwork(access: access, item: item, size: size);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: artist ? ClipOval(child: art) : ClipRRect(
                    borderRadius: BorderRadius.circular(BrandRadius.control),
                    child: art,
                  ),
                ),
                const SizedBox(height: BrandSpace.sm),
                Text(
                  item.name,
                  style: theme.textTheme.titleSmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (!artist)
                  Text(
                    credits.isNotEmpty ? credits : releaseName(context, item.releaseType),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                  ),
                const Spacer(),
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: BrandSpace.xs,
                        runSpacing: BrandSpace.xs,
                        children: [
                          for (final provider in providers)
                            Tooltip(
                              message: providerNames[provider] ?? provider,
                              excludeFromSemantics: true,
                              child: ProviderMark(
                                provider: provider,
                                size: 14,
                                muted: !selection.enabled.contains(provider),
                              ),
                            ),
                        ],
                      ),
                    ),
                    ItemActions(item: item, menuKey: _menu),
                  ],
                ),
              ],
            );
          }),
        ),
      ),
    );
  }
}
