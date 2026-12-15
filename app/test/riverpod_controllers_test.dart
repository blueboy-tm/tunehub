import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/search/application/search_controller.dart';
import 'package:tunehub_app/features/settings/application/preferences_controller.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test('controllers share one session and expose independent state', () async {
    final repository = LocalRepository(MemoryIdentityCacheStore());
    final session = Discovery(repository, MemoryIdentityCacheStore(), []);
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
    ]);
    final subscription = container.listen(preferencesControllerProvider,
        (previous, next) {});
    final searchSubscription = container.listen(searchControllerProvider,
        (previous, next) {});
    addTearDown(() async {
      searchSubscription.close();
      subscription.close();
      container.dispose();
      session.dispose();
      await repository.settled;
    });
    expect(container.read(preferencesControllerProvider).theme, ThemeMode.system);
    container.read(preferencesControllerProvider.notifier)
        .update(theme: ThemeMode.dark, localeTag: 'fa');
    expect(container.read(preferencesControllerProvider).theme, ThemeMode.dark);
    expect(container.read(preferencesControllerProvider).localeTag, 'fa');
    final search = container.read(searchControllerProvider.notifier);
    search.submit('');
    search.lockOrder();
    final view = container.read(searchControllerProvider);
    expect(view.query, isEmpty);
    expect(view.searching, isFalse);
    expect(session.searchOrderLocked, isTrue);
    expect(() => view.rows.clear(), throwsUnsupportedError);
    await repository.settled;
    expect((await repository.read(Collection.settings, 'providers'))?['theme'],
        'dark');
  });
}
