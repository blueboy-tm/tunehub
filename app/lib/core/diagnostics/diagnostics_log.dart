import 'package:tunehub_core/tunehub_core.dart';

/// Bounded, UI-independent diagnostic event storage.
class DiagnosticsLog {
  final int capacity;
  final DateTime Function() _clock;
  final _events = <Json>[];

  DiagnosticsLog({this.capacity = 150, DateTime Function()? clock})
    : assert(capacity > 0),
      _clock = clock ?? DateTime.now;

  List<Json> get events =>
      List.unmodifiable(_events.map((event) => Map<String, dynamic>.unmodifiable(event)));

  void record(String stage, Json data) {
    _events.add({
      'stage': stage,
      'at': _clock().toUtc().toIso8601String(),
      ...data,
    });
    if (_events.length > capacity) _events.removeAt(0);
  }
}
