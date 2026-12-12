import 'dart:io';
import 'package:test/test.dart';

void main() {
  test('core has no Flutter or Riverpod imports', () {
    final files = Directory('lib').listSync(recursive: true)
        .whereType<File>().where((file) => file.path.endsWith('.dart'));
    final forbidden = RegExp(r"""(?:import|export)\s+['"](?:dart:ui|package:(?:flutter|flutter_riverpod|riverpod)/)""");
    for (final file in files) {
      expect(forbidden.hasMatch(file.readAsStringSync()), isFalse,
          reason: file.path);
    }
  });
}
