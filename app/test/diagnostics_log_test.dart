import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/diagnostics/diagnostics_log.dart';

void main() {
  test('bounded log preserves order and protects event maps', () {
    final log = DiagnosticsLog(capacity: 2, clock: () => DateTime.utc(2026));
    log.record('first', {});
    log.record('second', {});
    log.record('third', {'count': 3});
    expect(log.events.map((event) => event['stage']), ['second', 'third']);
    expect(log.events.last['at'], '2026-01-01T00:00:00.000Z');
    expect(() => log.events.last['count'] = 4, throwsUnsupportedError);
  });
}
