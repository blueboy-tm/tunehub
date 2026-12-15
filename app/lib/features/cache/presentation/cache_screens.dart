import 'package:flutter/material.dart';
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
      final result = await ref.read(cacheControllerProvider).inspect();
      if (mounted) {
        setState(() {
          usage = result.usage;
          fileBytes = result.fileBytes;
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = 'inspect');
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
          title: Text(AppLocalizations.of(c)!.clearAllCacheConfirmation),
          content: Text(
            AppLocalizations.of(c)!.cacheClearPreservesSettings,
          ),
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
      if (yes != true || !mounted) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await ref.read(cacheControllerProvider).clear(
        CacheSelection(
          categories,
          provider: all ? null : provider,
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
    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.storageAndCache),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (fileBytes != null)
            Text(
              AppLocalizations.of(context)!.cacheFileBytes(fileBytes!),
            ),
          Text(
            AppLocalizations.of(context)!.decodedImagesUsage(images.currentSize, images.currentSizeBytes),
          ),
          ListTile(
            title: Text(AppLocalizations.of(context)!.searchCacheLimit),
            trailing: DropdownButton<int>(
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
              onChanged: busy
                  ? null
                  : (limit) {
                      if (limit != null) {
                        controller.setSearchLimit(limit);
                      }
                    },
            ),
          ),
          ListTile(
            title: Text(AppLocalizations.of(context)!.imageMemoryLimit),
            trailing: DropdownButton<int>(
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
              onChanged: busy
                  ? null
                  : (size) {
                      if (size != null) {
                        controller.setArtworkLimit(size);
                      }
                    },
            ),
          ),
          ListTile(
            title: Text(AppLocalizations.of(context)!.provider),
            trailing: DropdownButton<String>(
              value: provider ?? 'all',
              items: [
                DropdownMenuItem(
                  value: 'all',
                  child: Text(AppLocalizations.of(context)!.allProviders),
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
                CacheCategory.search => AppLocalizations.of(context)!.search,
                CacheCategory.identity => AppLocalizations.of(context)!.identities,
                CacheCategory.catalog => AppLocalizations.of(context)!.catalogs,
                CacheCategory.metadata => AppLocalizations.of(context)!.metadata,
                CacheCategory.negative => AppLocalizations.of(context)!.negativeLookups,
                CacheCategory.decodedArtwork => AppLocalizations.of(context)!.decodedArtwork,
                CacheCategory.artwork => AppLocalizations.of(context)!.artworkFiles,
              }),
              subtitle: Text(
                usage[c] == null
                    ? '…'
                    : c == CacheCategory.search
                        ? AppLocalizations.of(context)!.cacheEntries(usage[c]!.entries)
                        : AppLocalizations.of(context)!.cacheEntriesAndBytes(usage[c]!.entries, usage[c]!.bytes),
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
          if (error != null)
            Text(error == 'inspect'
                ? AppLocalizations.of(context)!.cacheInspectFailed
                : AppLocalizations.of(context)!.cacheClearFailed),
          if (busy) const LinearProgressIndicator(),
          FilledButton(
            onPressed: busy || selected.isEmpty
                ? null
                : () => _clear({...selected}),
            child: Text(
              AppLocalizations.of(context)!.clearSelected,
            ),
          ),
          TextButton(
            onPressed: busy
                ? null
                : () => _clear(CacheCategory.values.toSet(), expired: true),
            child: Text(AppLocalizations.of(context)!.clearExpired),
          ),
          TextButton(
            onPressed: busy
                ? null
                : () => _clear(CacheCategory.values.toSet(), all: true),
            child: Text(
              AppLocalizations.of(context)!.clearAllCache,
            ),
          ),
        ],
      ),
    );
  }
}
