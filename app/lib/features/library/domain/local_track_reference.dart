const localTrackProvider = 'Local';

/// An opaque app-owned identifier, never an external path or a network URL.
String? localTrackKey(String value) {
  final match = RegExp(r'^tunehub-local:///([a-f0-9]{64})$').firstMatch(value);
  return match?.end == value.length ? match!.group(1) : null;
}
