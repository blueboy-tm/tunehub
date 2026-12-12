import 'dart:async';
import 'dart:convert';

import 'package:tunehub_core/identity_file_store.dart';
import 'package:tunehub_core/tunehub_core.dart';

/// Namespaces leave room for future libraries without recording playback.
enum Collection { settings, entity, catalog, history, recent }

class LocalRepository {
  final IdentityCacheStore store;
  final IdentityCacheStore? preferences;
  Future<void> _writes = Future.value();

  LocalRepository(this.store, {this.preferences});

  factory LocalRepository.file(String path) => LocalRepository(
    FileIdentityCacheStore(path, maxEntries: 120),
    preferences: FileIdentityCacheStore('$path.preferences', maxEntries: 16),
  );

  IdentityCacheStore _store(Collection collection) => switch (collection) {
    Collection.settings ||
    Collection.history ||
    Collection.recent => preferences ?? store,
    _ => store,
  };

  String _key(Collection collection, String key) =>
      'v1:${collection.name}:$key';

  Future<Json?> read(Collection collection, String key) async {
    final primary = _store(collection);
    final scoped = _key(collection, key);
    final value = await primary.read(scoped);
    if (value != null || identical(primary, store)) return value;
    // Older builds placed direct settings writes in the catalog store.
    return store.read(scoped);
  }

  Future<void> write(Collection collection, String key, Json value) {
    final operation = _writes.then(
      (_) => _store(collection).write(_key(collection, key), value),
    );
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> remember(Collection collection, Json value, String field) {
    final key = _key(collection, 'list');
    final store = _store(collection);
    final operation = _writes.then((_) async {
      final previous = (await store.read(key))?['rows'] as List? ?? [];
      await store.write(key, {
        'rows': [
          value,
          ...previous.whereType<Map>().where(
            (row) => row[field] != value[field],
          ),
        ].take(30).toList(),
      });
    });
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<List<Json>> list(Collection collection) async =>
      ((await read(collection, 'list'))?['rows'] as List? ?? [])
          .whereType<Map>()
          .map(Json.from)
          .toList();
}

enum CacheCategory {
  search,
  identity,
  catalog,
  metadata,
  negative,
  artwork,
  decodedArtwork,
}

class CacheUsage {
  int entries = 0;
  int bytes = 0;
  void add(Object? value) {
    entries++;
    bytes += utf8.encode(jsonEncode(value)).length;
  }
}

extension CacheMaintenance on LocalRepository {
  Future<int?> cacheFileBytes(IdentityCacheStore identities) async {
    var bytes = 0;
    var found = false;
    for (final native in {
      store,
      identities,
    }.whereType<FileIdentityCacheStore>()) {
      found = true;
      if (await native.file.exists()) bytes += await native.file.length();
    }
    return found ? bytes : null;
  }

  Future<void> rememberEntity(String key, Json selection) {
    if (store is! ManagedCacheStore) {
      return write(Collection.entity, key, selection);
    }
    return editCache((records) {
      final scoped = _key(Collection.entity, key);
      final old = records.remove(scoped);
      records[scoped] = {
        ...?old,
        ...selection,
        'links': {...?old?['links'] as Map?, ...?selection['links'] as Map?},
        'saved_ms': old?['saved_ms'] ?? DateTime.now().millisecondsSinceEpoch,
      };
    });
  }

  Future<void> writeDetail(String key, Json envelope) {
    if (store is! ManagedCacheStore) {
      return write(Collection.catalog, key, envelope);
    }
    return editCache((records) {
      final snapshot = Json.from(envelope['snapshot'] as Map);
      final item = Json.from(snapshot['item'] as Map);
      records.remove(_key(Collection.entity, key));
      records.remove(_key(Collection.catalog, key));
      records[_key(Collection.entity, key)] = {
        ...item,
        'saved_ms': envelope['saved_ms'],
        'sources': snapshot.remove('sources'),
        'fields': snapshot.remove('fields'),
      };
      records[_key(Collection.catalog, key)] = {
        ...envelope,
        'snapshot': snapshot,
      };
    });
  }

  Future<Json?> detail(String key) async {
    await settled;
    final record = await read(Collection.catalog, key);
    final meta = await read(Collection.entity, key);
    if (meta?['sources'] is! Map) return record;
    return {
      ...?record,
      'snapshot': {
        'item': {
          for (final field in meta!.entries)
            if (!{'sources', 'fields', 'saved_ms'}.contains(field.key))
              field.key: field.value,
        },
        ...?record?['snapshot'] as Map?,
        'sources': meta['sources'],
        'fields': meta['fields'],
      },
      'saved_ms': record?['saved_ms'] ?? meta['saved_ms'],
    };
  }

  Future<void> get settled => _writes;

  Future<void> editCache(void Function(Map<String, Json>) edit) {
    final operation = _writes.then(
      (_) => (store as ManagedCacheStore).edit(edit),
    );
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }
}
