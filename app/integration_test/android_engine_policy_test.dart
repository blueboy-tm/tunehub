import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Android native updater stays closed without a standalone trust anchor',
    (_) async {
      const updates = MethodChannel('dev.tunehub/engine_updates');
      const standalone = bool.fromEnvironment('EXPECT_ENGINE_STANDALONE');
      final status = await updates.invokeMapMethod<String, Object?>('status');
      expect(status?['standalone'], standalone);
      expect(status?['enabled'], isFalse);
      expect(status?['state'], 'bundled');
      for (final action in ['check', 'install', 'rollback', 'restore', 'reload']) {
        await expectLater(
          updates.invokeMethod<Object?>(action),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'distribution_disabled',
            ),
          ),
        );
      }
    },
    skip: !Platform.isAndroid,
  );
}
