import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/storage/maintenance_queue.dart';

void main() {
  test('maintenance runs serially and retains the latest request barrier', () async {
    final queue = MaintenanceQueue();
    final gate = Completer<void>();
    final events = <String>[];
    final first = queue.run(() async {
      events.add('first start');
      await gate.future;
      events.add('first end');
    });
    final second = queue.run(() async {
      events.add('second');
    });
    expect(queue.pending, isNotNull);
    expect(events, ['first start']);
    gate.complete();
    await Future.wait([first, second]);
    expect(events, ['first start', 'first end', 'second']);
    expect(queue.pending, isNull);
  });

  test('a failed operation releases the barrier for subsequent work', () async {
    final queue = MaintenanceQueue();
    await expectLater(queue.run(() async {
      throw StateError('fixture failure');
    }), throwsStateError);
    expect(queue.pending, isNull);
    await queue.run(() async {});
    expect(queue.pending, isNull);
  });
}
