import 'dart:convert';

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
