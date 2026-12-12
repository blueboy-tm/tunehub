import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:url_launcher/url_launcher.dart';

import 'discovery.dart';
import 'dart:convert';
import 'repository.dart';

part 'cache_screens.dart';
part 'artwork_view.dart';

abstract final class Brand {
  static const name = 'TuneHub';
  static const seed = Color(0xffb74431);
  static const paper = Color(0xfffaf7f1);

  static ThemeData theme(Brightness brightness) {
    final colors = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
    );
    return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: brightness == Brightness.light
          ? paper
          : colors.surface,
      useMaterial3: true,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceContainerLow,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(18)),
      ),
    );
  }
}

class MusicApp extends StatefulWidget {
  final Discovery discovery;
  const MusicApp({super.key, required this.discovery});

  @override
  State<MusicApp> createState() => _MusicAppState();
}

class _MusicAppState extends State<MusicApp> {
  late ThemeMode _themeMode;
  late bool _persian;

  @override
  void initState() {
    super.initState();
    _themeMode = widget.discovery.theme;
    _persian = widget.discovery.persian;
    widget.discovery.addListener(_settingsChanged);
  }

  @override
  void didUpdateWidget(MusicApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.discovery == widget.discovery) return;
    oldWidget.discovery.removeListener(_settingsChanged);
    oldWidget.discovery.dispose();
    _themeMode = widget.discovery.theme;
    _persian = widget.discovery.persian;
    widget.discovery.addListener(_settingsChanged);
  }

  void _settingsChanged() {
    final discovery = widget.discovery;
    if (_themeMode == discovery.theme && _persian == discovery.persian) return;
    setState(() {
      _themeMode = discovery.theme;
      _persian = discovery.persian;
    });
  }

  @override
  void dispose() {
    widget.discovery.removeListener(_settingsChanged);
    widget.discovery.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: Brand.name,
    theme: Brand.theme(Brightness.light),
    darkTheme: Brand.theme(Brightness.dark),
    themeMode: _themeMode,
    locale: _persian ? const Locale('fa') : const Locale('en'),
    supportedLocales: const [Locale('en'), Locale('fa')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: HomeScreen(discovery: widget.discovery),
  );
}

String tr(BuildContext context, String english, String persian) =>
    Localizations.localeOf(context).languageCode == 'fa' ? persian : english;

String kindName(BuildContext context, MusicKind kind) => switch (kind) {
  MusicKind.artist => tr(context, 'Artists', 'هنرمندان'),
  MusicKind.album => tr(context, 'Releases', 'آثار منتشرشده'),
  MusicKind.track => tr(context, 'Tracks', 'قطعه‌ها'),
};

const releaseSections = [
  ReleaseType.album,
  ReleaseType.ep,
  ReleaseType.single,
  ReleaseType.compilation,
  ReleaseType.playlist,
  ReleaseType.unknown,
];

String releaseName(BuildContext context, ReleaseType type) => switch (type) {
  ReleaseType.album => tr(context, 'Albums', 'آلبوم‌ها'),
  ReleaseType.ep => tr(context, 'EPs', 'آلبوم‌های کوتاه'),
  ReleaseType.single => tr(context, 'Singles', 'تک‌آهنگ‌ها'),
  ReleaseType.compilation => tr(context, 'Compilations', 'مجموعه‌ها'),
  ReleaseType.playlist => tr(context, 'Playlists', 'فهرست‌ها'),
  ReleaseType.track => kindName(context, MusicKind.track),
  ReleaseType.unknown => tr(
    context,
    'Unclassified releases',
    'آثار دسته‌بندی‌نشده',
  ),
};

IconData kindIcon(MusicKind kind) => switch (kind) {
  MusicKind.artist => Icons.person_outline,
  MusicKind.album => Icons.album_outlined,
  MusicKind.track => Icons.music_note_outlined,
};

void showDetail(BuildContext context, Discovery discovery, MusicItem item) {
  final entry = discovery.open(item);
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => DetailScreen(discovery: discovery, entry: entry),
    ),
  );
}

class HomeScreen extends StatefulWidget {
  final Discovery discovery;
  const HomeScreen({super.key, required this.discovery});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  MusicKind? _kind;
  ReleaseType? _release;

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.discovery;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          Brand.name,
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            tooltip: tr(context, 'Search history', 'تاریخچهٔ جستجو'),
            icon: const Icon(Icons.history),
            onPressed: () async {
              final selected = await showModalBottomSheet<String>(
                context: context,
                builder: (context) => SafeArea(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      if (d.history.isEmpty)
                        ListTile(
                          title: Text(
                            tr(
                              context,
                              'No searches yet',
                              'هنوز جستجویی انجام نشده',
                            ),
                          ),
                        ),
                      for (final query in d.history)
                        ListTile(
                          leading: const Icon(Icons.history),
                          title: Text(query),
                          onTap: () => Navigator.pop(context, query),
                        ),
                    ],
                  ),
                ),
              );
              if (selected != null && mounted) {
                _input.text = selected;
                d.submit(selected);
              }
            },
          ),
          IconButton(
            tooltip: tr(context, 'Settings', 'تنظیمات'),
            icon: const Icon(Icons.tune),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SettingsScreen(discovery: d),
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: ListenableBuilder(
                listenable: d,
                builder: (context, _) {
                  final items = d.searchRows
                      .where((item) => _kind == null || item.kind == _kind)
                      .where(
                        (item) =>
                            _release == null || item.releaseType == _release,
                      )
                      .toList();
                  final indexes = {
                    for (final (index, row) in items.indexed)
                      ValueKey(row.source['presentation_id'] ?? d.keyFor(row)):
                          index,
                  };
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 12),
                      TextField(
                        key: const Key('search-field'),
                        controller: _input,
                        focusNode: _focus,
                        textInputAction: TextInputAction.search,
                        onChanged: d.submit,
                        onSubmitted: (value) {
                          _focus.unfocus();
                          if (!d.searching) d.submit(value);
                        },
                        decoration: InputDecoration(
                          labelText: tr(
                            context,
                            'Search music',
                            'جستجوی موسیقی',
                          ),
                          hintText: tr(
                            context,
                            'Artist, album, or track',
                            'هنرمند، آلبوم یا قطعه',
                          ),
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: d.query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: tr(
                                    context,
                                    'Clear search',
                                    'پاک کردن جستجو',
                                  ),
                                  icon: const Icon(Icons.close),
                                  onPressed: () {
                                    _input.clear();
                                    d.submit('');
                                  },
                                ),
                        ),
                      ),
                      if (d.query.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            ChoiceChip(
                              label: Text(tr(context, 'All', 'همه')),
                              selected: _kind == null,
                              onSelected: (_) => setState(() {
                                _kind = null;
                                _release = null;
                              }),
                            ),
                            for (final kind in MusicKind.values)
                              ChoiceChip(
                                label: Text(kindName(context, kind)),
                                selected: _kind == kind,
                                onSelected: (_) => setState(() {
                                  _kind = kind;
                                  _release = null;
                                }),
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
                                    () => _release = selected ? type : null,
                                  ),
                                ),
                            ],
                          ),
                        const SizedBox(height: 8),
                        ProviderStatus(
                          discovery: d,
                          statuses: d.search?.providers ?? {},
                        ),
                        const SizedBox(height: 8),
                        if (d.searching) const LinearProgressIndicator(),
                        if (d.searchError != null)
                          ListTile(
                            title: Text(d.searchError!),
                            trailing: TextButton(
                              onPressed: () => d.submit(d.query),
                              child: Text(tr(context, 'Retry', 'تلاش دوباره')),
                            ),
                          ),
                        if (!d.searching &&
                            items.isEmpty &&
                            d.searchError == null)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Text(
                              d.enabled.isEmpty
                                  ? tr(
                                      context,
                                      'Enable a provider in Settings.',
                                      'یک سرویس را در تنظیمات فعال کنید.',
                                    )
                                  : tr(
                                      context,
                                      'No matching results.',
                                      'نتیجه‌ای پیدا نشد.',
                                    ),
                            ),
                          ),
                        Expanded(
                          child: NotificationListener<ScrollUpdateNotification>(
                            onNotification: (notification) {
                              if (notification.metrics.pixels > 0) {
                                d.searchOrderLocked = true;
                              }
                              return false;
                            },
                            child: ListView.builder(
                              key: PageStorageKey((
                                'search-scroll',
                                d.query,
                                _kind,
                                _release,
                              )),
                              itemCount: items.length,
                              findChildIndexCallback: (key) => indexes[key],
                              itemBuilder: (context, index) {
                                final result = items[index];
                                return ItemTile(
                                  key: ValueKey(
                                    result.source['presentation_id'] ??
                                        d.keyFor(result),
                                  ),
                                  discovery: d,
                                  item: result,
                                );
                              },
                            ),
                          ),
                        ),
                      ],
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

class ProviderStatus extends StatelessWidget {
  final Discovery discovery;
  final Map statuses;
  const ProviderStatus({
    super.key,
    required this.discovery,
    required this.statuses,
  });

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 10,
    runSpacing: 5,
    children: [
      for (final provider in discovery.priority)
        Builder(
          builder: (context) {
            final status = !discovery.enabled.contains(provider)
                ? 'disabled'
                : (statuses[provider] as Map?)?['status'] as String? ??
                      'pending';
            final icon = switch (status) {
              'ok' || 'resolved' => Icons.check_circle_outline,
              'pending' => Icons.more_horiz,
              'disabled' => Icons.remove_circle_outline,
              _ => Icons.info_outline,
            };
            return Tooltip(
              message:
                  '${providerNames[provider]} · ${status.replaceAll('_', ' ')}',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: 15,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    provider == 'YM' ? 'YT Music' : providerNames[provider]!,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
              ),
            );
          },
        ),
    ],
  );
}

class ItemTile extends StatelessWidget {
  final Discovery discovery;
  final MusicItem item;
  final int? position;
  const ItemTile({
    super.key,
    required this.discovery,
    required this.item,
    this.position,
  });

  @override
  Widget build(BuildContext context) {
    final image = selectArtwork(
      item,
      discovery.priority,
      discovery.enabled,
      artworkSourceTarget(44, MediaQuery.devicePixelRatioOf(context),
          ArtworkContext.thumbnail),
      ArtworkContext.thumbnail,
    ).firstOrNull;
    return ListTile(
      leading: position == null || image != null
          ? Artwork(discovery: discovery, item: item, size: 44)
          : SizedBox(
              width: 32,
              child: Text('$position', textAlign: TextAlign.center),
            ),
      title: Text(
        position != null && image != null
            ? '$position. ${item.name}'
            : item.name,
      ),
      subtitle: Text(
        [
          if (item.source['candidate'] == true)
            tr(context, 'Unverified candidate', 'نتیجهٔ تأییدنشده'),
          if (item.source['credit_role'] == 'featured')
            tr(context, 'Featured artist', 'هنرمند مهمان'),
          if (item.artists.isNotEmpty) item.artists.join(', '),
          discovery.priority
              .where(item.links.containsKey)
              .map((key) => providerNames[key])
              .join(' · '),
        ].where((value) => value.isNotEmpty).join('\n'),
      ),
      trailing: ItemActions(discovery: discovery, item: item),
      onTap: () => showDetail(context, discovery, item),
    );
  }
}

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

class SettingsScreen extends StatelessWidget {
  final Discovery discovery;
  const SettingsScreen({super.key, required this.discovery});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: discovery,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: Text(tr(context, 'Settings', 'تنظیمات'))),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  tr(context, 'Providers', 'سرویس‌ها'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                ReorderableListView(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  onReorderItem: (old, next) {
                    final order = discovery.priority.toList();
                    order.insert(next, order.removeAt(old));
                    discovery.updateSettings(order: order);
                  },
                  children: [
                    for (final provider in discovery.priority)
                      SwitchListTile(
                        key: ValueKey(provider),
                        contentPadding: const EdgeInsetsDirectional.only(
                          start: 12,
                          end: 44,
                        ),
                        title: Text(providerNames[provider]!),
                        value: discovery.enabled.contains(provider),
                        onChanged: (value) {
                          final next = {...discovery.enabled};
                          if (value) {
                            next.add(provider);
                          } else {
                            next.remove(provider);
                          }
                          discovery.updateSettings(active: next);
                        },
                      ),
                  ],
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.storage),
                  title: Text(
                    tr(context, 'Storage & Cache', 'فضای ذخیره‌سازی و حافظه'),
                  ),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => StorageScreen(discovery: discovery),
                    ),
                  ),
                ),
                ListTile(
                  title: Text(tr(context, 'Theme', 'پوسته')),
                  trailing: DropdownButton<ThemeMode>(
                    value: discovery.theme,
                    items: [
                      DropdownMenuItem(
                        value: ThemeMode.system,
                        child: Text(tr(context, 'System', 'سیستم')),
                      ),
                      DropdownMenuItem(
                        value: ThemeMode.light,
                        child: Text(tr(context, 'Light', 'روشن')),
                      ),
                      DropdownMenuItem(
                        value: ThemeMode.dark,
                        child: Text(tr(context, 'Dark', 'تیره')),
                      ),
                    ],
                    onChanged: (mode) => discovery.updateSettings(mode: mode),
                  ),
                ),
                SwitchListTile(
                  title: const Text('فارسی'),
                  value: discovery.persian,
                  onChanged: (value) =>
                      discovery.updateSettings(usePersian: value),
                ),
                ListTile(
                  leading: const Icon(Icons.bookmark_outline),
                  title: Text(tr(context, 'Recently viewed', 'بازدیدهای اخیر')),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => RecentlyViewed(discovery: discovery),
                    ),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.monitor_heart_outlined),
                  title: Text(
                    tr(
                      context,
                      'Developer diagnostics',
                      'عیب‌یابی توسعه‌دهنده',
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DiagnosticsScreen(discovery: discovery),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class DiagnosticsScreen extends StatelessWidget {
  final Discovery discovery;
  const DiagnosticsScreen({super.key, required this.discovery});

  @override
  Widget build(BuildContext context) {
    final report = discovery.exportDiagnostics();
    return Scaffold(
      appBar: AppBar(
        title: Text(
          tr(context, 'Developer diagnostics', 'عیب‌یابی توسعه‌دهنده'),
        ),
        actions: [
          if (discovery.saveReport case final save?)
            IconButton(
              tooltip: tr(context, 'Save JSON report', 'ذخیرهٔ گزارش JSON'),
              icon: const Icon(Icons.save_alt),
              onPressed: () async {
                try {
                  final path = await save(report);
                  if (context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text(path)));
                  }
                } on Exception {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          tr(
                            context,
                            'Could not save the report.',
                            'ذخیرهٔ گزارش ممکن نبود.',
                          ),
                        ),
                      ),
                    );
                  }
                }
              },
            ),

          IconButton(
            tooltip: tr(context, 'Copy JSON report', 'کپی گزارش JSON'),
            icon: const Icon(Icons.copy),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: report));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(tr(context, 'Report copied', 'گزارش کپی شد')),
                  ),
                );
              }
            },
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: SelectableText(report, textDirection: TextDirection.ltr),
        ),
      ),
    );
  }
}

class RecentlyViewed extends StatelessWidget {
  final Discovery discovery;
  const RecentlyViewed({super.key, required this.discovery});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(tr(context, 'Recently viewed', 'بازدیدهای اخیر')),
    ),
    body: FutureBuilder<List<Json>>(
      future: discovery.repository.list(Collection.recent),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        return ListenableBuilder(
          listenable: discovery,
          builder: (context, _) {
            final rows = [
              for (final row in snapshot.data ?? const <Json>[])
                ?discovery.projectItem(
                  MusicItem.fromRow(
                    MusicKind.values.byName(row['kind'] as String),
                    row,
                  ),
                ),
            ];
            if (rows.isEmpty) {
              return Center(
                child: Text(
                  tr(context, 'No recently viewed items', 'هنوز موردی بازدید نشده'),
                ),
              );
            }
            return ListView(
              children: [
                for (final row in rows) ItemTile(discovery: discovery, item: row),
              ],
            );
          },
        );
      },
    ),
  );
}
