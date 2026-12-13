import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Android keeps its active packaged runtime and prunes obsolete trees',
    (tester) async {
      final support = await getApplicationSupportDirectory();
      final home = Directory('${support.parent.path}/no_backup/tunehub-python');
      await home.create(recursive: true);
      final random = Random.secure();
      final digest = List.generate(
        64,
        (_) => random.nextInt(16).toRadixString(16),
      ).join();
      final obsolete = await Directory('${home.path}/x86_64-$digest').create();
      final interrupted = await Directory(
        '${home.path}/.stage-$digest.tmp',
      ).create();
      final unrelated = await home.createTemp('unrelated-fixture-');
      final data = File('${unrelated.path}/value');
      await data.writeAsString('preserved');
      addTearDown(() async {
        for (final directory in [obsolete, interrupted, unrelated]) {
          if (await directory.exists()) await directory.delete(recursive: true);
        }
      });

      const channel = MethodChannel('dev.tunehub/android_python_smoke');
      final inventory = RuntimeCatalog.parse(
        await rootBundle.loadString('packages/tunehub_ytdlp/runtime.lock.json'),
      );
      // The production bridge initializes Python, then rejects this host
      // locally. This exercises the actual activation path without network I/O.
      const extraction = MethodChannel('dev.tunehub/media_extraction');
      final rejected = await extraction.invokeMethod<String>('extract', {
        'url': 'https://example.invalid/fixture',
      });
      expect(jsonDecode(rejected!), {
        'ok': false,
        'error': 'unsupported_source',
      });
      expect(await obsolete.exists(), isFalse);
      expect(await interrupted.exists(), isFalse);

      final response = await channel.invokeMethod<String>('smoke');
      final report = jsonDecode(response!) as Map;
      expect(report['ok'], isTrue);
      expect(report['python'], inventory.mobile.python);
      expect(await data.readAsString(), 'preserved');
      final active = await home
          .list()
          .where(
            (file) => RegExp(
              r'/(x86_64|arm64-v8a)-[a-f0-9]{64}$',
            ).hasMatch(file.path),
          )
          .toList();
      expect(active, hasLength(1));
      expect(
        await File('${active.single.path}/runtime.sha256').exists(),
        isTrue,
      );
      final reused =
          jsonDecode((await channel.invokeMethod<String>('smoke'))!) as Map;
      expect(reused['ok'], isTrue);
      expect(reused['calls'], 2);
    },
    skip: !Platform.isAndroid,
  );
}
