import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/features/search/application/search_controller.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';

class HomeScreen extends ConsumerStatefulWidget {
  final Discovery discovery;
  const HomeScreen({super.key, required this.discovery});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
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
    final view = ref.watch(searchControllerProvider);
    final controller = ref.read(searchControllerProvider.notifier);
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
                      if (view.history.isEmpty)
                        ListTile(
                          title: Text(
                            tr(
                              context,
                              'No searches yet',
                              'هنوز جستجویی انجام نشده',
                            ),
                          ),
                        ),
                      for (final query in view.history)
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
                controller.submit(selected);
              }
            },
          ),
          IconButton(
            tooltip: tr(context, 'Settings', 'تنظیمات'),
            icon: const Icon(Icons.tune),
            onPressed: () => openAppPage(context, AppPage.settings),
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
              child: Builder(
                builder: (context) {
                  final items = view.rows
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
                        onChanged: controller.submit,
                        onSubmitted: (value) {
                          _focus.unfocus();
                          if (!view.searching) controller.submit(value);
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
                          suffixIcon: view.query.isEmpty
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
                                    controller.submit('');
                                  },
                                ),
                        ),
                      ),
                      if (view.query.isNotEmpty) ...[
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
                          statuses: view.snapshot?.providers ?? {},
                        ),
                        const SizedBox(height: 8),
                        if (view.searching) const LinearProgressIndicator(),
                        if (view.error != null)
                          ListTile(
                            title: Text(view.error!),
                            trailing: TextButton(
                              onPressed: () => controller.submit(view.query),
                              child: Text(tr(context, 'Retry', 'تلاش دوباره')),
                            ),
                          ),
                        if (!view.searching &&
                            items.isEmpty &&
                            view.error == null)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Text(
                              view.enabled.isEmpty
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
