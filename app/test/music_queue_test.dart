import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/playback/application/music_queue.dart';
import 'package:tunehub_core/tunehub_core.dart';

MusicItem track(String title) => MusicItem(
  kind: MusicKind.track,
  name: title,
  artists: const [],
  links: {'Y': 'https://www.youtube.com/watch?v=$title'},
);

void main() {
  late ProviderContainer container;
  late MusicQueueController controller;
  setUp(() {
    container = ProviderContainer();
    controller = container.read(musicQueueProvider.notifier);
  });
  tearDown(() => container.dispose());
  MusicQueue queue() => container.read(musicQueueProvider);
  List<String> titles(Iterable<QueueEntry> entries) =>
      entries.map((e) => e.item.name).toList();

  test(
    'selecting middle occurrence snapshots order and preserves duplicates',
    () {
      final a = track('a'), b = track('b');
      final items = [a, b, a];
      controller.start(items, 1, context: 'Mix');
      items.clear();
      expect(queue().context, 'Mix');
      expect(queue().current!.item.name, 'b');
      expect(titles(queue().previous), ['a']);
      expect(titles(queue().upcoming), ['a']);
      expect(queue().previous.single.id, isNot(queue().upcoming.single.id));
    },
  );
  test(
    'new context preserves pending manual additions, not old automatic rows',
    () {
      controller.start([track('a'), track('b')], 0);
      controller.add(track('manual-last'));
      controller.add(track('manual-next'), next: true);
      controller.start([track('c'), track('d')], 0);
      expect(titles(queue().upcoming), ['manual-next', 'manual-last', 'd']);
      expect(queue().upcoming.take(2).every((e) => e.manual), isTrue);
    },
  );
  test(
    'next skips ineligible item and previous returns to eligible occurrence',
    () {
      controller.start([track('a'), track('b'), track('c')], 0);
      bool allowed(MusicItem item) => item.name != 'b';
      expect(controller.advance(allowed)!.item.name, 'c');
      expect(controller.back(allowed)!.item.name, 'a');
    },
  );
  test('repeat all is bounded and keeps IDs', () {
    controller.start([track('a')], 0);
    final id = queue().current!.id;
    controller.setRepeat(QueueRepeat.all);
    expect(controller.advance((_) => false), isNull);
    expect(controller.advance((_) => true)!.id, id);
  });
  test(
    'repeat all wraps past a disabled tail while keeping playlist slot identity',
    () {
      final song = track('same');
      controller.start(
        [song, song, track('disabled')],
        1,
        playlistId: 7,
        slotIds: [21, 22, 23],
      );
      expect(queue().current!.playlistSlot, (playlistId: 7, slotId: 22));
      controller.setRepeat(QueueRepeat.all);
      expect(
        controller.advance((item) => item.name != 'disabled')!.playlistSlot,
        (playlistId: 7, slotId: 21),
      );
      expect(queue().upcoming.map((entry) => entry.playlistSlot!.slotId), [
        22,
        23,
      ]);
    },
  );

  test('manual reorder/remove and clear never mutate current', () {
    controller.start([track('a'), track('b'), track('c')], 0);
    final b = queue().upcoming.first.id;
    controller.reorder(b, 1);
    expect(titles(queue().upcoming), ['c', 'b']);
    controller.remove(b);
    expect(titles(queue().upcoming), ['c']);
    controller.clearUpcoming();
    expect(queue().current!.item.name, 'a');
    expect(queue().upcoming, isEmpty);
  });
  test('shuffle leaves manual slot intact and keeps all occurrences', () {
    controller.start([track('a'), track('b'), track('b'), track('c')], 0);
    controller.add(track('manual'), next: true);
    final before = queue().upcoming.map((e) => e.id).toSet();
    controller.shuffleUpcoming();
    expect(queue().upcoming.first.item.name, 'manual');
    expect(queue().upcoming.map((e) => e.id).toSet(), before);
  });
}
