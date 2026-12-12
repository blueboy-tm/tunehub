part of '../../discovery/presentation/screens.dart';

class ItemActions extends StatelessWidget {
  final Discovery discovery;
  final MusicItem item;
  final DetailEntry? entry;
  const ItemActions({
    super.key,
    required this.discovery,
    required this.item,
    this.entry,
  });

  @override
  Widget build(BuildContext context) {
    final labels = {
      'refresh': tr(context, 'Refresh details', 'به‌روزرسانی جزئیات'),
      'missing': tr(context, 'Resolve missing sources', 'یافتن منابع ناشناخته'),
      'scratch': tr(
        context,
        'Search again from scratch',
        'جستجوی دوباره از ابتدا',
      ),
      for (final p in discovery.priority.where(
        (p) => discovery.enabled.contains(p) && item.links.containsKey(p),
      ))
        p: '${tr(context, "Refresh", "به‌روزرسانی")} ${providerNames[p]}',
      'clear': tr(context, 'Clear item cache', 'پاک کردن حافظهٔ این مورد'),
      'inspect': tr(context, 'View diagnostics', 'مشاهدهٔ عیب‌یابی'),
    };
    return PopupMenuButton<String>(
      tooltip: tr(context, 'Item actions', 'عملیات مورد'),
      itemBuilder: (_) => [
        for (final e in labels.entries)
          PopupMenuItem(value: e.key, child: Text(e.value)),
      ],
      onSelected: (action) async {
        final detail = entry ?? discovery.entryFor(item);
        if (action == 'clear') {
          try {
            await discovery.clearCached(
              CacheSelection(CacheCategory.values.toSet(), item: detail.item),
            );
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    tr(context, 'Item cache cleared', 'حافظهٔ مورد پاک شد'),
                  ),
                ),
              );
            }
          } catch (error) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text('$error')));
            }
          }
          return;
        }
        if (action == 'inspect') {
          final report = const JsonEncoder.withIndent('  ').convert({
            'selection': detail.item.toJson(),
            'disk_snapshot': detail.cached,
            'identity': detail.snapshot?['identity'],
            'providers': detail.snapshot?['providers'],
            'events': discovery.diagnostics
                .where((e) => e['entity_key'] == detail.key)
                .toList(),
          });
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                appBar: AppBar(title: Text(labels[action]!)),
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: SelectableText(report),
                ),
              ),
            ),
          );
          return;
        }
        final mode = switch (action) {
          'scratch' => IdentityResolutionMode.revalidate,
          'missing' => IdentityResolutionMode.missingOnly,
          _ => IdentityResolutionMode.knownOnly,
        };
        final work = detail.load(
          mode: mode,
          target: providerNames.containsKey(action) ? action : null,
        );
        if (entry == null) {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => DetailScreen(discovery: discovery, entry: detail),
            ),
          );
        }
        await work;
      },
    );
  }
}

class StorageScreen extends StatefulWidget {
  final Discovery discovery;
  const StorageScreen({super.key, required this.discovery});
  @override
  State<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends State<StorageScreen> {
  final selected = <CacheCategory>{};
  String? provider;
  bool busy = false;
  String? error;
  Map<CacheCategory, CacheUsage> usage = {};
  int? fileBytes;
  @override
  void initState() {
    super.initState();
    _inspect();
  }

  Future<void> _inspect() async {
    try {
      final counts = await widget.discovery.cacheUsage();
      final bytes = await widget.discovery.repository.cacheFileBytes(
        widget.discovery.identityStore,
      );
      final (files, size) = await widget.discovery.artwork.usage();
      counts[CacheCategory.artwork]!
        ..entries = files
        ..bytes = size;
      if (mounted) {
        setState(() {
          usage = counts;
          fileBytes = bytes;
        });
      }
    } catch (failure) {
      if (mounted) setState(() => error = '$failure');
    }
  }

  Future<void> _clear(
    Set<CacheCategory> categories, {
    bool expired = false,
    bool all = false,
  }) async {
    if (busy) return;
    if (all) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(tr(c, 'Clear all cache?', 'تمام حافظهٔ موقت پاک شود؟')),
          content: Text(
            tr(
              c,
              'Your settings and history will be kept.',
              'تنظیمات و تاریخچه حفظ می‌شوند.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(tr(c, 'Cancel', 'لغو')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(tr(c, 'Clear', 'پاک کردن')),
            ),
          ],
        ),
      );
      if (yes != true || !mounted) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.discovery.clearCached(
        CacheSelection(
          categories,
          provider: all ? null : provider,
          expiredOnly: expired,
        ),
      );
      await _inspect();
    } catch (failure) {
      if (mounted) setState(() => error = '$failure');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final images = PaintingBinding.instance.imageCache;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(context, 'Storage & Cache', 'فضای ذخیره‌سازی و حافظه')),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (fileBytes != null)
            Text(
              '${tr(context, "Cache files", "فایل‌های حافظه")}: $fileBytes B',
            ),
          Text(
            '${tr(context, "Decoded images", "تصاویر در حافظه")}: ${images.currentSize} · ${images.currentSizeBytes} B',
          ),
          ListTile(
            title: Text(tr(context, 'Search cache limit', 'سقف حافظهٔ جستجو')),
            trailing: DropdownButton<int>(
              value: widget.discovery.searchLimit,
              items: [
                for (final count in {
                  16,
                  64,
                  128,
                  256,
                  widget.discovery.searchLimit,
                }.toList()..sort())
                  DropdownMenuItem(value: count, child: Text('$count')),
              ],
              onChanged: busy
                  ? null
                  : (limit) {
                      if (limit != null) {
                        setState(() => widget.discovery.setSearchLimit(limit));
                      }
                    },
            ),
          ),
          ListTile(
            title: Text(tr(context, 'Image memory limit', 'سقف حافظهٔ تصاویر')),
            trailing: DropdownButton<int>(
              value: widget.discovery.artworkLimitMiB,
              items: [
                for (final size in {
                  16,
                  32,
                  64,
                  128,
                  widget.discovery.artworkLimitMiB,
                }.toList()..sort())
                  DropdownMenuItem(value: size, child: Text('$size MiB')),
              ],
              onChanged: busy
                  ? null
                  : (size) {
                      if (size != null) {
                        setState(() => widget.discovery.setArtworkLimit(size));
                      }
                    },
            ),
          ),
          ListTile(
            title: Text(tr(context, 'Provider', 'سرویس')),
            trailing: DropdownButton<String>(
              value: provider ?? 'all',
              items: [
                DropdownMenuItem(
                  value: 'all',
                  child: Text(tr(context, 'All providers', 'همهٔ سرویس‌ها')),
                ),
                for (final p in providerNames.entries)
                  DropdownMenuItem(value: p.key, child: Text(p.value)),
              ],
              onChanged: busy
                  ? null
                  : (v) => setState(() => provider = v == 'all' ? null : v),
            ),
          ),
          for (final c in CacheCategory.values)
            CheckboxListTile(
              title: Text(switch (c) {
                CacheCategory.search => tr(context, 'Search', 'جستجو'),
                CacheCategory.identity => tr(context, 'Identities', 'هویت‌ها'),
                CacheCategory.catalog => tr(context, 'Catalogs', 'فهرست آثار'),
                CacheCategory.metadata => tr(context, 'Metadata', 'فراداده'),
                CacheCategory.negative => tr(
                  context,
                  'Negative lookups',
                  'جستجوهای بدون نتیجه',
                ),
                CacheCategory.decodedArtwork => tr(
                  context,
                  'Decoded artwork',
                  'تصاویر در حافظه',
                ),
                CacheCategory.artwork => tr(
                  context,
                  'Artwork files',
                  'فایل‌های تصویر',
                ),
              }),
              subtitle: Text(
                usage[c] == null
                    ? '…'
                    : '${usage[c]!.entries} ${tr(context, "entries", "مورد")}${c == CacheCategory.search ? '' : ' · ${usage[c]!.bytes} B'}',
              ),
              value: selected.contains(c),
              onChanged: busy
                  ? null
                  : (yes) => setState(() {
                      if (yes == true) {
                        selected.add(c);
                      } else {
                        selected.remove(c);
                      }
                    }),
            ),
          if (error != null) SelectableText(error!),
          if (busy) const LinearProgressIndicator(),
          FilledButton(
            onPressed: busy || selected.isEmpty
                ? null
                : () => _clear({...selected}),
            child: Text(
              tr(context, 'Clear selected', 'پاک کردن انتخاب‌شده‌ها'),
            ),
          ),
          TextButton(
            onPressed: busy
                ? null
                : () => _clear(CacheCategory.values.toSet(), expired: true),
            child: Text(tr(context, 'Clear expired', 'پاک کردن منقضی‌ها')),
          ),
          TextButton(
            onPressed: busy
                ? null
                : () => _clear(CacheCategory.values.toSet(), all: true),
            child: Text(
              tr(context, 'Clear all cache', 'پاک کردن تمام حافظهٔ موقت'),
            ),
          ),
        ],
      ),
    );
  }
}
