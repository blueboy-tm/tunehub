import 'package:flutter/material.dart';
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
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  MusicKind? _kind;
  ReleaseType? _release;
  final _anchor = CatalogAnchor();

  @override
  void dispose() {
    _anchor.dispose();
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Rebuild and capture the old row geometry on window/viewport changes.
    final viewportSize = MediaQuery.sizeOf(context);
    final view = ref.watch(searchControllerProvider);
    final controller = ref.read(searchControllerProvider.notifier);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: viewportSize.width.clamp(0.0, 1000.0).toDouble()),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Builder(
                builder: (context) {
                  final items = view.rows
                      .where((item) => _kind == null || item.kind == _kind)
                      .where(
                        (item) =>
                            _release == null || item.releaseType == _release,
                      )
                      .toList();
                  final scope = (view.query, _kind, _release);
                  _anchor.capture(scope);
                  final showPartial = items.isNotEmpty &&
                      (view.error != null || (!view.searching && view.hasProviderFailure));
                  final indexes = {
                    for (final (index, row) in items.indexed)
                      ValueKey(row.source['presentation_id'] ?? controller.keyFor(row)):
                          index,
                  };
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
                              textInputAction: TextInputAction.search,
                              onChanged: controller.submit,
                              onSubmitted: (value) {
                                _focus.unfocus();
                                if (!view.searching) controller.submit(value);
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
                                builder: (context) => SafeArea(
                                  child: ListView(
                                    shrinkWrap: true,
                                    children: [
                                      if (view.history.isEmpty)
                                        ListTile(
                                          title: Text(
                                            AppLocalizations.of(context)!.noSearchesYet,
                                          ),
                                        ),
                                      for (final query in view.history)
                                        ListTile(
                                          leading: const Icon(AppIcons.history),
                                          title: Text(query),
                                          onTap: () => Navigator.pop(context, query),
                                        ),
                                    ],
                                  ),
                                ),
                              );
                              if (selected != null && mounted) {
                                _input.text = selected;
                                controller.submit(selected);
                              }
                            },
                          ),
                        ],
                      ),
                      if (view.query.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            ChoiceChip(
                              label: Text(AppLocalizations.of(context)!.all),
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
                          statuses: view.snapshot?.providers ?? {},
                        ),
                        const SizedBox(height: 8),
                        CatalogProgress(active: view.searching),
                        Expanded(
                          child: items.isEmpty
                              ? ListView(
                                  key: ValueKey(('search-state', scope)),
                                  children: [
                                    if (view.searching)
                                      const CatalogSkeleton(key: Key('search-skeleton'))
                                    else if (view.error != null || view.hasProviderFailure)
                                      ContentState(
                                        kind: ContentStateKind.error,
                                        message: AppLocalizations.of(context)!.searchFailed,
                                        action: TextButton(
                                          onPressed: controller.retry,
                                          child: Text(AppLocalizations.of(context)!.retry),
                                        ),
                                      )
                                    else
                                      ContentState(
                                        kind: ContentStateKind.empty,
                                        message: view.enabled.isEmpty
                                            ? AppLocalizations.of(context)!.enableAProviderInSettings
                                            : AppLocalizations.of(context)!.noMatchingResults,
                                      ),
                                  ],
                                )
                              : NotificationListener<ScrollUpdateNotification>(
                                onNotification: (notification) {
                                  if (notification.metrics.pixels > 0) {
                                    controller.lockOrder();
                                  }
                                  return false;
                                },
                                child: ListView.builder(
                                  key: PageStorageKey((
                                    'search-scroll',
                                    view.query,
                                    _kind,
                                    _release,
                                  )),
                                  itemCount: items.length + (showPartial ? 1 : 0),
                                  findChildIndexCallback: (key) => indexes[key],
                                  itemBuilder: (context, index) {
                                    if (index == items.length) {
                                      return ContentState(
                                        key: const Key('search-partial'),
                                        kind: ContentStateKind.error,
                                        message: AppLocalizations.of(context)!.partialResults,
                                        action: TextButton(
                                          onPressed: view.searching ? null : controller.retry,
                                          child: Text(AppLocalizations.of(context)!.retry),
                                        ),
                                      );
                                    }
                                    final result = items[index];
                                    final id = result.source['presentation_id'] ??
                                        controller.keyFor(result);
                                    return CatalogAnchorRow(
                                      key: ValueKey(id),
                                      anchor: _anchor,
                                      section: ('search', result.kind),
                                      identity: id,
                                      aliases: result.links.values.toSet(),
                                      child: ItemTile(item: result),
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
