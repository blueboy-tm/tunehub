/// Session-owned bounded registry. Observed or in-flight entries are never
/// evicted merely because another detail page is opened.
class DetailRegistry<T> {
  final int capacity;
  final bool Function(T) canEvict;
  final void Function(String, T) onEvict;
  final _entries = <String, T>{};

  DetailRegistry({
    this.capacity = 60,
    required this.canEvict,
    required this.onEvict,
  }) : assert(capacity > 0);

  Iterable<T> get values => _entries.values;
  bool containsKey(String key) => _entries.containsKey(key);

  T obtain(String key, T Function() create) {
    final entry = _entries.remove(key) ?? create();
    _entries[key] = entry;
    if (_entries.length > capacity) {
      final evictable = _entries.entries
          .where((e) => e.key != key && canEvict(e.value))
          .firstOrNull;
      if (evictable != null) {
        _entries.remove(evictable.key);
        onEvict(evictable.key, evictable.value);
      }
    }
    return entry;
  }
}
