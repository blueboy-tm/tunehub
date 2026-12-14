import 'package:flutter/material.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_selection.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/discovery/application/detail_controller.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:tunehub_app/features/discovery/application/detail_entry.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/discovery/application/item_actions_controller.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';

class DetailScreen extends ConsumerStatefulWidget {
  final DetailEntry entry;
  const DetailScreen({super.key, required this.entry});

  @override
  ConsumerState<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends ConsumerState<DetailScreen> {
  ReleaseType _catalogType = ReleaseType.track;
  DetailEntry get entry => widget.entry;

  @override
  Widget build(BuildContext context) {
      final view = ref.watch(detailControllerProvider(entry));
      final controller = ref.read(detailControllerProvider(entry).notifier);
      final item = view.item;
      final policy = ref.watch(providerPolicyControllerProvider);
      final playable = selectPlaybackSource(item, policy) != null;
      final isArtist = item.kind == MusicKind.artist;
      final sections = isArtist
          ? const <MusicKind, List<MusicItem>>{}
          : {for (final kind in MusicKind.values) kind: view.rows(kind)};
      final artistKind = _catalogType == ReleaseType.track
          ? MusicKind.track
          : MusicKind.album;
      final artistRows = isArtist
          ? view
                .rows(artistKind)
                .where((row) => row.releaseType == _catalogType)
                .toList()
          : const <MusicItem>[];
      final statuses = {
        for (final e in (view.snapshot?['providers'] as Map? ?? {}).entries)
          if (view.enabled.contains(e.key)) e.key: e.value,
      };
      return Scaffold(
        appBar: AppBar(
          title: Text(item.name),
          actions: [
            IconButton(
              onPressed: view.loading
                  ? null
                  : controller.refresh,
              icon: const Icon(Icons.refresh),
              tooltip: tr(context, 'Refresh details', 'به‌روزرسانی جزئیات'),
            ),
            ItemActions(item: item, entry: entry),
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
                          child: view.loading
                              ? const LinearProgressIndicator()
                              : null,
                        ),
                        if (view.cached)
                          ListTile(
                            leading: const Icon(Icons.offline_pin_outlined),
                            title: Text(
                              view.isStale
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
                        if (view.error != null)
                          ListTile(
                            leading: const Icon(Icons.info_outline),
                            title: Text(view.error!),
                            trailing: TextButton(
                              onPressed: controller.retry,
                              child: Text(tr(context, 'Retry', 'تلاش دوباره')),
                            ),
                          ),
                        for (final provider in view.retryableProviders)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              icon: const Icon(Icons.refresh),
                              onPressed: view.loading
                                  ? null
                                  : () => controller.retry(provider: provider),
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
                              access: ref.watch(artworkAccessProvider),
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
                                  if (_metadataLine(view)
                                      case final String metadata)
                                    Text(metadata),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        ProviderStatus(
                          statuses: statuses,
                        ),
                        const SizedBox(height: 12),
                        if (item.kind == MusicKind.track)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: FilledButton.icon(
                              onPressed: playable ? () => ref.read(playbackControllerProvider.notifier).playTrack(item) : null,
                              icon: const Icon(Icons.play_arrow),
                              label: Text(playable
                                  ? tr(context, 'Play', 'پخش')
                                  : tr(context, 'No playable source', 'منبع قابل پخش موجود نیست')),
                            ),
                          ),
                        _links(context, item.links, view),
                        if (view.kind == MusicKind.track &&
                            view.possibleSources.isNotEmpty)
                          _possibleSources(context, view),
                        if (item.kind == MusicKind.album &&
                            sections[MusicKind.track]!.length <
                                (view.snapshot?['tracks'] as List? ?? [])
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
                              for (final provider in view.priority)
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
                                    enabled: view.enabled.contains(
                                      provider,
                                    ),
                                    onTap: view.enabled.contains(provider)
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
                  if (view.alternateTracks.isNotEmpty)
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
                        view.alternateTracks,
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
                      child: view.canExpand
                          ? Align(
                              child: FilledButton.tonal(
                                onPressed: view.loading
                                    ? null
                                    : controller.loadMore,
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
  }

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
          row.source['presentation_id'] ?? ref.read(itemActionsControllerProvider).keyFor(row),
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
                  item: rows[index - heading],
                  position: orderedTracks ? index : null,
                ),
        ),
      ],
    );
  }

  String? _metadataLine(DetailViewState view) {
    final sources = view.snapshot?['sources'];
    if (sources is! Map) return null;
    for (final provider in view.priority.where(
      view.enabled.contains,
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
          return _durationLabel(duration);
        }
        if (year is String && year.isNotEmpty) return year;
      }
    }
    return null;
  }

  String _durationLabel(int milliseconds) {
    final time = Duration(milliseconds: milliseconds);
    return '${time.inMinutes}:${(time.inSeconds % 60).toString().padLeft(2, '0')}';
  }

  Widget _possibleSources(BuildContext context, DetailViewState view) {
    String? classification(String? videoType) => switch (videoType) {
      'MUSIC_VIDEO_TYPE_ATV' => tr(context, 'Audio', 'صوتی'),
      'MUSIC_VIDEO_TYPE_OMV' || 'MUSIC_VIDEO_TYPE_UGC' =>
        tr(context, 'Video', 'ویدیو'),
      _ => null,
    };
    String reasonLabel(String reason) => switch (reason) {
      'multiple_proven_candidates' => tr(
        context, 'Multiple compatible editions.', 'چند نسخهٔ سازگار پیدا شد.',
      ),
      'incomplete_candidate_verification' => tr(
        context,
        'Another eligible source could not be checked.',
        'بررسی یک منبع احتمالی دیگر ممکن نبود.',
      ),
      _ => tr(context, 'Recording identity is unconfirmed.', 'هویت این ضبط تأیید نشده است.'),
    };

    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr(context, 'Possible Sources', 'منابع احتمالی'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          for (final source in view.possibleSources)
            ListTile(
              key: ValueKey(('possible-source', source.provider, source.id)),
              contentPadding: EdgeInsets.zero,
              title: Text(source.title),
              subtitle: Text([
                [
                  providerNames[source.provider] ?? source.provider,
                  if (source.artists.isNotEmpty) source.artists.join(', '),
                  if (source.durationMs case final int ms when ms > 0)
                    _durationLabel(ms),
                  if (classification(source.videoType.isEmpty
                      ? source.searchVideoType : source.videoType)
                      case final String label)
                    label,
                ].join(' · '),
                reasonLabel(source.reason),
              ].join('\n')),
              onTap: canPlaySource(source.provider, source.url, view.enabled)
                  ? () => ref
                      .read(playbackControllerProvider.notifier)
                      .playPossible(
                        provider: source.provider,
                        id: source.id,
                        url: source.url,
                        title: source.title,
                        artists: source.artists,
                        artwork: source.artwork,
                      )
                  : null,
              trailing: IconButton(
                tooltip: tr(context, 'Open in browser', 'باز کردن در مرورگر'),
                onPressed: () {
                  if (entry.discovery.enabled.contains(source.provider)) {
                    _open(context, source.url);
                  }
                },
                icon: const Icon(Icons.open_in_new, size: 16),
              ),
            ),
        ],
      ),
    );
  }

  Widget _links(BuildContext context, Map<String, String> links, DetailViewState view) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final provider in view.priority.where(links.containsKey))
        OutlinedButton.icon(
          onPressed: view.enabled.contains(provider)
              ? () => _open(context, links[provider]!)
              : null,
          icon: const Icon(Icons.open_in_new, size: 16),
          label: Text(providerNames[provider]!),
        ),
    ],
  );

  Future<void> _open(BuildContext context, String link) async {
    final uri = Uri.tryParse(link);
    if (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty &&
        uri.userInfo.isEmpty) {
      try {
        final launched = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
        entry.discovery.record('browser_launch', {
          'host': uri.host,
          'accepted': launched,
        });
        if (launched) return;
      } catch (error) {
        entry.discovery.record('browser_launch', {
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
