import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/tunehub_app.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/offline_media/application/network_availability.dart';
import 'package:tunehub_app/features/offline_media/application/offline_media_providers.dart';
import 'package:tunehub_app/features/offline_media/data/offline_media_store.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  testWidgets('offline mode replaces browsing and leaves settings reachable', (tester) async {
    final changes = StreamController<bool>.broadcast(sync: true);
    final discovery = Discovery(LocalRepository(MemoryIdentityCacheStore()),
      MemoryIdentityCacheStore(), []);
    discovery.updateSettings(languageTag: 'en');
    await tester.pumpWidget(ProviderScope(
      overrides: [
        discoveryProvider.overrideWithValue(discovery),
        offlineNavigationProvider.overrideWith((ref) => changes.stream),
        offlineAssetsProvider.overrideWith((ref) async => const []),
      ],
      child: MusicApp(discovery: discovery,
        offlineMediaStore: OfflineMediaStore(Directory.systemTemp)),
    ));
    changes.add(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(const Key('search-field')).hitTestable(), findsOneWidget);
    changes.add(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(const Key('search-field')).hitTestable(), findsNothing);
    expect(find.text('No downloaded media here yet.'), findsOneWidget);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('Settings').hitTestable(), findsOneWidget);
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    changes.add(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(const Key('search-field')).hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    unawaited(changes.close());
  });
}
