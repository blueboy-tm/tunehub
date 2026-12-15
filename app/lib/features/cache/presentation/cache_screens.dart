import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/cache/application/cache_controller.dart';
import 'package:tunehub_app/features/cache/domain/cache_selection.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';

class StorageScreen extends ConsumerStatefulWidget {
  const StorageScreen({super.key});
  @override
  ConsumerState<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends ConsumerState<StorageScreen> {
  final selected = <CacheCategory>{};
  String? provider;
  bool busy = false;
  bool inspecting = true;
  bool confirming = false;
  String? error;
  Map<CacheCategory, CacheUsage> usage = {};
  int? fileBytes;
  @override
  void initState() {
    super.initState();
    _inspect();
  }

  Future<void> _inspect() async {
    if (!mounted) return;
    setState(() {
      inspecting = true;
      error = null;
    });
    try {
      final result = await ref.read(cacheControllerProvider).inspect();
      if (mounted) {
        setState(() {
          usage = result.usage;
          fileBytes = result.fileBytes;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          error = 'inspect';
          usage = {};
          fileBytes = null;
        });
      }
    } finally {
      if (mounted) setState(() => inspecting = false);
    }
  }

  Future<void> _clear(
    Set<CacheCategory> categories, {
    bool expired = false,
    bool all = false,
  }) async {
    if (busy || inspecting || confirming) return;
    final scope = all ? null : provider;
    if (!expired) {
      setState(() => confirming = true);
      final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(all ? AppLocalizations.of(c)!.clearAllCacheConfirmation
              : AppLocalizations.of(c)!.clearSelectedConfirmation),
          content: Text([
            AppLocalizations.of(c)!.cacheClearScope(scope == null
                ? AppLocalizations.of(c)!.allProviders : providerNames[scope] ?? scope),
            AppLocalizations.of(c)!.cacheClearPreservesSettings,
          ].join('\n\n')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(AppLocalizations.of(c)!.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(AppLocalizations.of(c)!.clear),
            ),
          ],
        ),
      );
      if (!mounted) return;
      setState(() => confirming = false);
      if (yes != true) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await ref.read(cacheControllerProvider).clear(
        CacheSelection(
          categories,
          provider: scope,
          expiredOnly: expired,
        ),
      );
      await _inspect();
    } catch (_) {
      if (mounted) setState(() => error = 'clear');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final images = PaintingBinding.instance.imageCache;
    final limits = ref.watch(cacheLimitsProvider);
    final controller = ref.read(cacheControllerProvider);
    final l = AppLocalizations.of(context)!;
    final locked = busy || inspecting || confirming;
    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.storageAndCache),
      ),
      body: SafeArea(child: Center(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
        key: const PageStorageKey('storage-scroll'),
        padding: const EdgeInsets.all(BrandSpace.lg),
        children: [
          Card(child: Padding(padding: const EdgeInsets.all(BrandSpace.lg),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [Expanded(child: Text(l.cacheUsageOverview,
                  style: Theme.of(context).textTheme.titleLarge)),
                IconButton(tooltip: l.refreshCacheUsage,
                    onPressed: locked ? null : _inspect, icon: const Icon(AppIcons.arrowClockwise)),
              ]),
              if (inspecting || busy) LinearProgressIndicator(
                  value: MediaQuery.disableAnimationsOf(context) ? 0 : null),
              _UsageLine(label: l.cacheDatabaseFiles,
                  value: fileBytes == null ? l.cacheMeasurementUnavailable : cacheBytes(context, fileBytes!)),
              _UsageLine(label: l.artworkFiles,
                  value: usage[CacheCategory.artwork] == null ? l.cacheMeasurementUnavailable
                      : cacheBytes(context, usage[CacheCategory.artwork]!.bytes)),
              _UsageLine(label: l.decodedArtwork,
                  value: cacheBytes(context, images.currentSizeBytes)),
              Text(l.cacheSeparateMeasurements, style: Theme.of(context).textTheme.bodySmall),
            ]),
          )),
          const SizedBox(height: BrandSpace.md),
          Text(l.cacheClearPreservesSettings),
          Wrap(spacing: BrandSpace.sm, runSpacing: BrandSpace.sm, children: [
            FilledButton(onPressed: locked ? null : () => _clear(CacheCategory.values.toSet(), all: true),
                child: Text(l.clearAllCache)),
            OutlinedButton(onPressed: locked ? null : () => _clear(CacheCategory.values.toSet(), expired: true, all: true),
                child: Text(l.clearExpired)),
          ]),
          if (error != null) Padding(padding: const EdgeInsets.all(BrandSpace.sm),
            child: Semantics(liveRegion: true, child: Text(error == 'inspect' ? l.cacheInspectFailed : l.cacheClearFailed))),
          const SizedBox(height: BrandSpace.lg),
          Card(child: ExpansionTile(
            key: const PageStorageKey('storage-advanced'),
            title: Text(l.settingsAdvanced),
            children: [
              Padding(padding: const EdgeInsets.all(BrandSpace.md), child: Text(l.cacheCategoryScopeHint)),
          _CacheChoice(
            title: AppLocalizations.of(context)!.searchCacheLimit,
            child: DropdownButton<int>(
              isExpanded: true,
              value: limits.search,
              items: [
                for (final count in {
                  16,
                  64,
                  128,
                  256,
                  limits.search,
                }.toList()..sort())
                  DropdownMenuItem(value: count, child: Text(MaterialLocalizations.of(context).formatDecimal(count))),
              ],
              onChanged: locked
                  ? null
                  : (limit) {
                      if (limit != null) {
                        controller.setSearchLimit(limit);
                      }
                    },
            ),
          ),
          _CacheChoice(
            title: AppLocalizations.of(context)!.imageMemoryLimit,
            child: DropdownButton<int>(
              isExpanded: true,
              value: limits.artworkMiB,
              items: [
                for (final size in {
                  16,
                  32,
                  64,
                  128,
                  limits.artworkMiB,
                }.toList()..sort())
                  DropdownMenuItem(value: size, child: Text(AppLocalizations.of(context)!.mebibytes(MaterialLocalizations.of(context).formatDecimal(size)))),
              ],
              onChanged: locked
                  ? null
                  : (size) {
                      if (size != null) {
                        controller.setArtworkLimit(size);
                      }
                    },
            ),
          ),
          _CacheChoice(
            title: AppLocalizations.of(context)!.provider,
            child: DropdownButton<String>(
              key: const Key('cache-provider-scope'),
              isExpanded: true,
              value: provider ?? 'all',
              items: [
                DropdownMenuItem(
                  value: 'all',
                  child: Text(AppLocalizations.of(context)!.allProviders),
                ),
                for (final p in providerNames.entries)
                  DropdownMenuItem(value: p.key, child: Text(p.value)),
              ],
              onChanged: locked
                  ? null
                  : (v) => setState(() => provider = v == 'all' ? null : v),
            ),
          ),
          for (final c in CacheCategory.values)
            CheckboxListTile(
              key: ValueKey(('cache-category', c)),
              title: Text(switch (c) {
                CacheCategory.search => AppLocalizations.of(context)!.search,
                CacheCategory.identity => AppLocalizations.of(context)!.identities,
                CacheCategory.catalog => AppLocalizations.of(context)!.catalogs,
                CacheCategory.metadata => AppLocalizations.of(context)!.metadata,
                CacheCategory.negative => AppLocalizations.of(context)!.negativeLookups,
                CacheCategory.decodedArtwork => AppLocalizations.of(context)!.decodedArtwork,
                CacheCategory.artwork => AppLocalizations.of(context)!.artworkFiles,
              }),
              subtitle: Text(c == CacheCategory.decodedArtwork
                  ? l.cacheCountAndSize(images.currentSize, cacheBytes(context, images.currentSizeBytes))
                  : usage[c] == null ? l.cacheMeasurementUnavailable
                  : c == CacheCategory.search ? l.cacheEntries(usage[c]!.entries)
                  : c == CacheCategory.artwork ? l.cacheCountAndSize(usage[c]!.entries, cacheBytes(context, usage[c]!.bytes))
                  : l.cacheEstimatedCountAndSize(usage[c]!.entries, cacheBytes(context, usage[c]!.bytes))),
              value: selected.contains(c),
              onChanged: locked
                  ? null
                  : (yes) => setState(() {
                      if (yes == true) {
                        selected.add(c);
                      } else {
                        selected.remove(c);
                      }
                    }),
            ),
              Padding(padding: const EdgeInsets.all(BrandSpace.md), child: FilledButton(
                onPressed: locked || selected.isEmpty ? null : () => _clear({...selected}),
                child: Text(l.clearSelected),
              )),
            ],
          )),
        ],
      )))),
    );
  }
}

/// IEC units; no totals that mix physical file sizes, JSON estimates and RAM.
String cacheBytes(BuildContext context, int bytes) {
  final value = bytes < 0 ? 0 : bytes;
  final l = AppLocalizations.of(context)!;
  final format = NumberFormat.decimalPatternDigits(
      locale: Localizations.localeOf(context).toLanguageTag(), decimalDigits: 1);
  if (value >= 1024 * 1024 * 1024) {
    return l.gibibytes(format.format(value / (1024 * 1024 * 1024)));
  }
  if (value >= 1024 * 1024) return l.mebibytes(format.format(value / (1024 * 1024)));
  if (value >= 1024) return l.kibibytes(format.format(value / 1024));
  return l.engineByteCount(value);
}

class _UsageLine extends StatelessWidget {
  const _UsageLine({required this.label, required this.value});
  final String label, value;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: BrandSpace.sm),
    child: Wrap(alignment: WrapAlignment.spaceBetween, spacing: BrandSpace.md,
        runSpacing: BrandSpace.xs, children: [Text(label),
          Text(value, style: Theme.of(context).textTheme.titleMedium)]),
  );
}

class _CacheChoice extends StatelessWidget {
  const _CacheChoice({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: BrandSpace.md, vertical: BrandSpace.xs),
    child: LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth < 480 || MediaQuery.textScalerOf(context).scale(14) > 21) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [Text(title), child]);
      }
      return Row(children: [Expanded(child: Text(title)),
        const SizedBox(width: BrandSpace.md), SizedBox(width: 220, child: child)]);
    }),
  );
}
