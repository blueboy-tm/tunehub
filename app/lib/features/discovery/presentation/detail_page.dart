import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';

class DetailScreen extends StatefulWidget {
  final Discovery discovery;
  final DetailEntry entry;
  const DetailScreen({super.key, required this.discovery, required this.entry});

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  ReleaseType _catalogType = ReleaseType.track;
  Discovery get discovery => widget.discovery;
  DetailEntry get entry => widget.entry;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([entry, discovery]),
    builder: (context, _) {
      final item =
          entry.visibleItem ??
          MusicItem(kind: entry.seed.kind, name: entry.seed.name);
      final isArtist = item.kind == MusicKind.artist;
      final sections = isArtist
          ? const <MusicKind, List<MusicItem>>{}
          : {for (final kind in MusicKind.values) kind: entry.rows(kind)};
      final artistKind = _catalogType == ReleaseType.track
          ? MusicKind.track
          : MusicKind.album;
      final artistRows = isArtist
          ? entry
                .rows(artistKind)
                .where((row) => row.releaseType == _catalogType)
                .toList()
          : const <MusicItem>[];
      final statuses = {
        for (final e in (entry.snapshot?['providers'] as Map? ?? {}).entries)
          if (discovery.enabled.contains(e.key)) e.key: e.value,
      };
      return Scaffold(
        appBar: AppBar(
          title: Text(item.name),
          actions: [
            IconButton(
              onPressed: entry.loading
                  ? null
                  : () => entry.load(mode: IdentityResolutionMode.knownOnly),
              icon: const Icon(Icons.refresh),
              tooltip: tr(context, 'Refresh details', 'به‌روزرسانی جزئیات'),
            ),
            ItemActions(discovery: discovery, item: item, entry: entry),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1000),
              child: CustomScrollView(
                key: PageStorageKey((
                  'detail-scroll',
                  entry.key,
                  isArtist ? _catalogType : null,
                )),
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      20,
                      12,
                      20,
                      0,
                    ),
                    sliver: SliverList.list(
                      children: [
                        SizedBox(
                          height: 4,
                          child: entry.loading
                              ? const LinearProgressIndicator()
                              : null,
                        ),
                        if (entry.cached)
                          ListTile(
                            leading: const Icon(Icons.offline_pin_outlined),
                            title: Text(
                              entry.isStale
                                  ? tr(
                                      context,
                                      'Saved details · needs refresh',
                                      'جزئیات ذخیره‌شده · نیاز به به‌روزرسانی',
                                    )
                                  : tr(
                                      context,
                                      'Saved details',
                                      'جزئیات ذخیره‌شده',
                                    ),
                            ),
                          ),
                        if (entry.error != null)
                          ListTile(
                            leading: const Icon(Icons.info_outline),
                            title: Text(entry.error!),
                            trailing: TextButton(
                              onPressed: () => entry.load(force: true),
                              child: Text(tr(context, 'Retry', 'تلاش دوباره')),
                            ),
                          ),
                        for (final provider in entry.retryableProviders)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              icon: const Icon(Icons.refresh),
                              onPressed: entry.loading
                                  ? null
                                  : () => entry.load(
                                      force: true,
                                      target: provider,
                                    ),
                              label: Text(
                                '${tr(context, 'Retry', 'تلاش دوباره')} · ${providerNames[provider]}',
                              ),
                            ),
                          ),
                        const SizedBox(height: 16),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Artwork(
                              discovery: discovery,
                              item: item,
                              size: 86,
                              presentation: ArtworkContext.detail,
                              gallery: isArtist,
                              entry:entry,
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.name,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.headlineMedium,
                                  ),
                                  if (item.artists.isNotEmpty)
                                    Text(item.artists.join(', ')),
                                  if (_metadataLine()
                                      case final String metadata)
                                    Text(metadata),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        ProviderStatus(
                          discovery: discovery,
                          statuses: statuses,
                        ),
                        const SizedBox(height: 12),
                        _links(context, item.links),
                        if (item.kind == MusicKind.album &&
                            sections[MusicKind.track]!.length <
                                (entry.snapshot?['tracks'] as List? ?? [])
                                    .length)
                          Text(
                            tr(
                              context,
                              'Tracklist partially available on enabled providers',
                              'فهرست قطعه‌ها در سرویس‌های فعال ناقص است',
                            ),
                          ),
                        if (item.source['alternatives']
                            case final Map alternatives)
                          ExpansionTile(
                            key: PageStorageKey(('detail-versions', entry.key)),
                            title: Text(
                              tr(
                                context,
                                'Alternate versions',
                                'نسخه‌های دیگر',
                              ),
                            ),
                            children: [
                              for (final provider in discovery.priority)
                                for (final url
                                    in (alternatives[provider] as List? ?? [])
                                        .whereType<String>())
                                  ListTile(
                                    title: Text(providerNames[provider]!),
                                    subtitle: Text(
                                      url,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    enabled: discovery.enabled.contains(
                                      provider,
                                    ),
                                    onTap: discovery.enabled.contains(provider)
                                        ? () => _open(context, url)
                                        : null,
                                  ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  if (isArtist)
                    SliverPadding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        20,
                        16,
                        20,
                        4,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Wrap(
                          spacing: 8,
                          children: [
                            for (final type in [
                              ReleaseType.track,
                              ...releaseSections,
                            ])
                              ChoiceChip(
                                label: Text(releaseName(context, type)),
                                selected: type == _catalogType,
                                onSelected: (_) =>
                                    setState(() => _catalogType = type),
                              ),
                          ],
                        ),
                      ),
                    ),
                  if (artistRows.isNotEmpty)
                    SliverPadding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        20,
                        4,
                        20,
                        0,
                      ),
                      sliver: _section(
                        context,
                        artistKind,
                        artistRows,
                        title: releaseName(context, _catalogType),
                        showHeading: false,
                      ),
                    ),
                  for (final section in sections.entries)
                    if (section.value.isNotEmpty)
                      SliverPadding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          20,
                          20,
                          20,
                          0,
                        ),
                        sliver: _section(context, section.key, section.value),
                      ),
                  if (entry.alternateTracks.isNotEmpty)
                    SliverPadding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        20,
                        20,
                        20,
                        0,
                      ),
                      sliver: _section(
                        context,
                        MusicKind.track,
                        entry.alternateTracks,
                        title: tr(
                          context,
                          'Other edition tracks',
                          'قطعه‌های نسخه‌های دیگر',
                        ),
                      ),
                    ),
                  SliverPadding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      20,
                      4,
                      20,
                      32,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: entry.canExpand
                          ? Align(
                              child: FilledButton.tonal(
                                onPressed: entry.loading
                                    ? null
                                    : () => entry.load(more: true),
                                child: Text(
                                  tr(context, 'Load more', 'نمایش بیشتر'),
                                ),
                              ),
                            )
                          : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Widget _section(
    BuildContext context,
    MusicKind kind,
    List<MusicItem> rows, {
    String? title,
    bool showHeading = true,
  }) {
    final orderedTracks =
        title == null &&
        entry.item.kind == MusicKind.album &&
        kind == MusicKind.track;
    final heading = showHeading ? 1 : 0;
    final indexes = <Key, int>{};
    final keys = [
      for (final (index, row) in rows.indexed)
        ValueKey((
          row.source['presentation_id'] ?? discovery.keyFor(row),
          orderedTracks ? index : null,
        )),
    ];
    for (final (index, key) in keys.indexed) {
      indexes[key] = index + heading;
    }
    return SliverMainAxisGroup(
      key: ValueKey((kind, title)),
      slivers: [
        SliverList.builder(
          itemCount: rows.length + heading,
          findChildIndexCallback: (key) => indexes[key],
          itemBuilder: (context, index) => showHeading && index == 0
              ? Text(
                  title ?? kindName(context, kind),
                  style: Theme.of(context).textTheme.titleLarge,
                )
              : ItemTile(
                  key: keys[index - heading],
                  discovery: discovery,
                  item: rows[index - heading],
                  position: orderedTracks ? index : null,
                ),
        ),
      ],
    );
  }

  String? _metadataLine() {
    final sources = entry.snapshot?['sources'];
    if (sources is! Map) return null;
    for (final provider in discovery.priority.where(
      discovery.enabled.contains,
    )) {
      for (final source in sources.entries) {
        if (!source.key.toString().startsWith('$provider:') ||
            source.value is! Map) {
          continue;
        }
        final row = source.value as Map;
        final duration = row['duration_ms'];
        final year = row['year'];
        if (duration is int) {
          final time = Duration(milliseconds: duration);
          return '${time.inMinutes}:${(time.inSeconds % 60).toString().padLeft(2, '0')}';
        }
        if (year is String && year.isNotEmpty) return year;
      }
    }
    return null;
  }

  Widget _links(BuildContext context, Map<String, String> links) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final provider in discovery.priority.where(links.containsKey))
        OutlinedButton.icon(
          onPressed: discovery.enabled.contains(provider)
              ? () => _open(context, links[provider]!)
              : null,
          icon: const Icon(Icons.open_in_new, size: 16),
          label: Text(providerNames[provider]!),
        ),
    ],
  );

  Future<void> _open(BuildContext context, String link) async {
    final uri = Uri.tryParse(link);
    if (uri != null && uri.scheme == 'https' && uri.userInfo.isEmpty) {
      try {
        final launched = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
        discovery.record('browser_launch', {
          'host': uri.host,
          'accepted': launched,
        });
        if (launched) return;
      } catch (error) {
        discovery.record('browser_launch', {
          'host': uri.host,
          'accepted': false,
          'error_type': error.runtimeType.toString(),
        });
      }
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            tr(
              context,
              'Could not open this link.',
              'باز کردن پیوند ممکن نبود.',
            ),
          ),
        ),
      );
    }
  }
}
