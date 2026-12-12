import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/core/storage/cache_types.dart';

class CacheSelection {
  final Set<CacheCategory> categories;
  final String? provider;
  final MusicItem? item;
  final bool expiredOnly;
  const CacheSelection(
    this.categories, {
    this.provider,
    this.item,
    this.expiredOnly = false,
  });

  bool itemMatches(Map? links) =>
      item == null ||
      item!.links.values.any((url) => links?.containsValue(url) == true);

  bool matches(Map? links) =>
      itemMatches(links) &&
      (provider == null || links?.containsKey(provider) == true);

  bool stale(Object? timestamp, Duration ttl) =>
      !expiredOnly ||
      timestamp is int &&
          DateTime.now().millisecondsSinceEpoch - timestamp >=
              ttl.inMilliseconds;
}

/// A cached display envelope can contain several independent providers. Keep
/// the remaining projections when clearing just one catalog.
Json omitProvider(Map source, String provider) {
  dynamic project(dynamic value) {
    if (value is List) {
      return [
        for (final child in value)
          if (child != provider &&
              !(child is Map && child['platform'] == provider) &&
              !(child is Map &&
                  child['links'] is Map &&
                  (child['links'] as Map).keys.every((p) => p == provider)))
            project(child),
      ];
    }
    if (value is Map) {
      return {
        for (final e in value.entries)
          if (e.key != provider && !e.key.toString().startsWith('$provider:'))
            e.key.toString(): project(e.value),
      };
    }
    return value;
  }

  return Json.from(project(source) as Map);
}
