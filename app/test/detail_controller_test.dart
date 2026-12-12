import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/discovery/application/detail_controller.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test('detail controllers isolate entries and release observers with their scope', () async {
    final session = Discovery(
      LocalRepository(MemoryIdentityCacheStore()),
      MemoryIdentityCacheStore(),
      [],
    );
    final first = session.entryFor(MusicItem(
      kind: MusicKind.track, name: 'First',
      links: {'YM': 'https://music.youtube.com/watch?v=one'},
    ));
    final second = session.entryFor(MusicItem(
      kind: MusicKind.track, name: 'Second',
      links: {'YM': 'https://music.youtube.com/watch?v=two'},
    ));
    final container = ProviderContainer();
    final a = detailControllerProvider(first);
    final b = detailControllerProvider(second);
    final subA = container.listen(a, (_, _) {});
    final subB = container.listen(b, (_, _) {});
    try {
      expect(first.observed, isTrue);
      expect(second.observed, isTrue);
      expect(container.read(a).item.name, 'First');
      expect(container.read(b).item.name, 'Second');
      first.error = 'fixture failure';
      first.notifyCacheChange();
      expect(container.read(a).error, 'fixture failure');
      expect(container.read(b).error, isNull);
      expect(() => container.read(a).rows(MusicKind.track).clear(),
        throwsUnsupportedError);
      subA.close();
      await container.pump();
      expect(first.observed, isFalse);
      expect(second.observed, isTrue);
      expect(session.entryFor(first.seed), same(first));
    } finally {
      subA.close();
      subB.close();
      container.dispose();
      session.dispose();
    }
  });
}
