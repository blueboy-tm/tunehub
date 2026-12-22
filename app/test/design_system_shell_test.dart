import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/navigation/adaptive_shell.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:tunehub_app/shared/widgets/brand_dropdown.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return x >= y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
}

void main() {
  test('Wave semantic text, controls and focus pass contrast targets', () {
    for (final brightness in Brightness.values) {
      final theme = Brand.theme(brightness);
      final colors = theme.colorScheme;
      final status = theme.extension<BrandStatusColors>()!;
      for (final surface in [
        theme.scaffoldBackgroundColor, colors.surface, colors.surfaceContainerHigh,
      ]) {
        for (final foreground in [
          colors.onSurface, colors.onSurfaceVariant, colors.primary, colors.error,
          status.success, status.warning,
        ]) {
          expect(contrast(foreground, surface), greaterThanOrEqualTo(4.5),
              reason: '$brightness $foreground on $surface');
        }
        expect(contrast(colors.outline, surface), greaterThanOrEqualTo(3));
        expect(contrast(status.focus, surface), greaterThanOrEqualTo(3));
      }
      final fill = theme.filledButtonTheme.style!.backgroundColor!.resolve({})!;
      final onFill = theme.filledButtonTheme.style!.foregroundColor!.resolve({})!;
      expect(contrast(fill, onFill), greaterThanOrEqualTo(4.5));
      final hero = Brand.heroGradient(theme, TextDirection.ltr);
      expect(Brand.heroGradient(theme, TextDirection.rtl).center,
          Alignment.topLeft);
      for (final surface in hero.colors) {
        expect(contrast(colors.onSurface, surface), greaterThanOrEqualTo(4.5));
        expect(contrast(colors.onSurfaceVariant, surface), greaterThanOrEqualTo(4.5));
      }
    }
  });

  testWidgets('mobile scroll indicator uses the slim Wave style', (tester) async {
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      await tester.pumpWidget(MaterialApp(
        theme: Brand.theme(Brightness.dark).copyWith(platform: platform),
        scrollBehavior: const BrandScrollBehavior(),
        home: Scaffold(body: ListView.builder(
          itemCount: 100,
          itemExtent: 48,
          itemBuilder: (_, index) => Text('Fixture $index'),
        )),
      ));
      final scrollbars = find.byType(RawScrollbar);
      expect(scrollbars, findsOneWidget);
      final scrollbar = tester.widget<RawScrollbar>(scrollbars);
      expect(scrollbar.thickness, 4);
      expect(scrollbar.radius, const Radius.circular(8));
      expect(scrollbar.interactive, isFalse);
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  test('provider colors are distinct from status and meet icon contrast', () {
    for (final brightness in Brightness.values) {
      final theme = Brand.theme(brightness);
      final colors = theme.colorScheme;
      expect(BrandAssets.providerColor('Y', theme), BrandAssets.providerColor('YM', theme));
      expect(BrandAssets.providerColor('Spotify', theme), isNot(BrandAssets.providerColor('SC', theme)));
      for (final provider in BrandAssets.providers.keys) {
        final color = BrandAssets.providerColor(provider, theme);
        for (final surface in [colors.surface, colors.surfaceContainerHigh, theme.scaffoldBackgroundColor]) {
          expect(contrast(color, surface), greaterThanOrEqualTo(3), reason: '$brightness $provider');
        }
        expect(BrandAssets.providerColor(provider, theme, muted: true), colors.onSurfaceVariant);
      }
    }
  });

  testWidgets('shared selector keeps settings style and current value', (tester) async {
    var selected = 'a';
    await tester.pumpWidget(MaterialApp(
      theme: Brand.theme(Brightness.dark),
      home: Scaffold(body: StatefulBuilder(builder: (context, setState) {
        return BrandChoiceSetting(
          title: 'Fixture',
          child: BrandDropdown<String>(
            label: 'Fixture',
            value: selected,
            items: const [
              DropdownMenuItem(value: 'a', child: Text('Alpha')),
              DropdownMenuItem(value: 'b', child: Text('Beta')),
            ],
            onChanged: (value) {
              if (value != null) setState(() => selected = value);
            },
          ),
        );
      })),
    ));
    final button = find.byType(DropdownButton<String>);
    final widget = tester.widget<DropdownButton<String>>(button);
    expect(widget.isExpanded, isTrue);
    expect(widget.isDense, isFalse);
    expect(widget.borderRadius, BorderRadius.circular(BrandRadius.control));
    expect(widget.icon, isA<Icon>());
    expect((widget.icon! as Icon).icon, AppIcons.priorityDown);
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
    widget.onChanged!('b');
    await tester.pumpAndSettle();
    expect(selected, 'b');
    expect(tester.widget<DropdownButton<String>>(button).value, 'b');
    expect(tester.takeException(), isNull);
  });

  test('YouTube colorways retain white details in both themes', () {
    for (final provider in ['Y', 'YM']) {
      final svg = File(BrandAssets.providers[provider]!).readAsStringSync();
      expect(svg, contains('fill="#ff0000"'));
      expect(svg, contains('fill="#ffffff"'));
      if (provider == 'YM') expect(svg, contains('stroke="#ffffff"'));
      for (final brightness in Brightness.values) {
        final theme = Brand.theme(brightness);
        for (final muted in [false, true]) {
          final accent = BrandAssets.providerColor(provider, theme, muted: muted);
          final mapper = ProviderAccentMapper(accent);
          expect(mapper.substitute(null, 'path', 'fill', const Color(0xffff0000)), accent);
          expect(mapper.substitute(null, 'path', 'fill', Colors.white), Colors.white);
          expect(mapper.substitute(null, 'circle', 'stroke', Colors.white), Colors.white);
        }
      }
    }
  });

  test('runtime brand asset paths exist and are explicitly declared', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final assets = [BrandAssets.mark, BrandAssets.darkLogo, BrandAssets.lightLogo,
      ...BrandAssets.providers.values];
    expect(assets.toSet().length, 7);
    for (final path in assets) {
      expect(File(path).existsSync(), isTrue, reason: path);
      expect(pubspec.contains('    - $path'), isTrue, reason: path);
      expect(File(path).readAsStringSync().contains('<svg'), isTrue, reason: path);
    }
  });

  testWidgets('local brand SVG masters decode', (tester) async {
    await tester.runAsync(() async {
      for (final path in [BrandAssets.mark, BrandAssets.darkLogo, BrandAssets.lightLogo,
          ...BrandAssets.providers.values]) {
        final info = await vg.loadPicture(SvgStringLoader(File(path).readAsStringSync()), null);
        expect(info.size.width, greaterThan(0), reason: path);
        expect(info.size.height, greaterThan(0), reason: path);
        info.picture.dispose();
      }
    });
  });

  testWidgets('shell retains independent navigation, text and player across breakpoints', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    var recentBuilds = 0;
    await tester.pumpWidget(MaterialApp(
      theme: Brand.theme(Brightness.light),
      darkTheme: Brand.theme(Brightness.dark),
      locale: const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: AdaptiveShell(
        search: (context) => Scaffold(
          appBar: AppBar(title: const Text('Search fixture')),
          body: Column(children: [
            const TextField(key: Key('query-fixture')),
            TextButton(
              key: const Key('open-detail-fixture'),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => Scaffold(appBar: AppBar(title: const Text('Detail fixture'))),
              )),
              child: const Text('Open fixture'),
            ),
          ]),
        ),
        recent: (_) {
          recentBuilds++;
          return const Scaffold(body: Text('Recent fixture'));
        },
        settings: (_) => const Scaffold(body: Text('Settings fixture')),
        library: (_) => const Scaffold(body: Text('Library fixture')),
        player: const SizedBox(height: 40, child: Text('Player fixture')),
      ),
    ));
    await tester.pumpAndSettle();
    expect(recentBuilds, 0);
    expect(find.byKey(const Key('shell-bottom-navigation')), findsOneWidget);
    final query = find.byKey(const Key('query-fixture'));
    await tester.enterText(query, 'retained query');
    await tester.tap(find.byKey(const Key('open-detail-fixture')));
    await tester.pumpAndSettle();
    expect(find.text('Detail fixture'), findsOneWidget);
    final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(bar.destinations.cast<NavigationDestination>().map((entry) => entry.label),
        ['Search', 'Your library', 'Recently viewed', 'Settings']);
    bar.onDestinationSelected!(1);
    await tester.pumpAndSettle();
    expect(find.text('Library fixture'), findsOneWidget);
    bar.onDestinationSelected!(2);
    await tester.pumpAndSettle();
    expect(find.text('Recent fixture'), findsOneWidget);
    expect(find.text('Player fixture'), findsOneWidget);
    tester.view.physicalSize = const Size(1280, 840);
    await tester.pump();
    final rail = find.byKey(const Key('shell-rail'));
    expect(tester.widget<NavigationRail>(rail).selectedIndex, 2);
    expect(tester.widget<NavigationRail>(rail).extended, isTrue);
    expect(tester.getSize(rail).width, 232);
    final expandedIconX = tester.getCenter(find.byIcon(AppIcons.historyActive)).dx;
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.getSize(rail).width, 232);
    expect(tester.getCenter(find.byIcon(AppIcons.historyActive)).dx, expandedIconX);
    await tester.pumpAndSettle();
    tester.widget<NavigationRail>(rail).onDestinationSelected!(0);
    await tester.pumpAndSettle();
    expect(find.text('Detail fixture'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('retained query'), findsOneWidget);
    tester.view.physicalSize = const Size(700, 840);
    await tester.pump();
    expect(tester.widget<NavigationRail>(rail).extended, isFalse);
    expect(tester.getSize(rail).width, 80);
    final compactIconX = tester.getCenter(find.byIcon(AppIcons.searchActive)).dx;
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.getSize(rail).width, 80);
    expect(tester.getCenter(find.byIcon(AppIcons.searchActive)).dx, compactIconX);
    await tester.pumpAndSettle();
    expect(find.text('retained query'), findsOneWidget);
    // Exercise the exact tablet -> desktop transition before settling.
    tester.view.physicalSize = const Size(1024, 840);
    await tester.pump();
    expect(tester.getSize(rail).width, 232);
    final searchLabel = find.descendant(of: rail, matching: find.text('Search'));
    final activeIcon = find.byIcon(AppIcons.searchActive);
    final labelX = tester.getTopLeft(searchLabel).dx;
    final iconX = tester.getCenter(activeIcon).dx;
    expect(labelX, greaterThan(iconX));
    expect(tester.getSize(searchLabel).width, greaterThan(0));
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.getTopLeft(searchLabel).dx, closeTo(labelX, .01));
    expect(tester.getCenter(activeIcon).dx, closeTo(iconX, .01));
    expect(find.text('retained query'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact bottom bar consumes only the bottom safe area', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.padding = const FakeViewPadding(top: 59, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 59, bottom: 34);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    const player = Key('safe-area-player');
    const content = Key('safe-area-content');
    final showPlayer = ValueNotifier(true);
    addTearDown(showPlayer.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: Brand.theme(Brightness.dark).copyWith(platform: TargetPlatform.iOS),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: AdaptiveShell(
        search: (_) => const Scaffold(body: SafeArea(child: SizedBox.expand(key: content))),
        recent: (_) => const Scaffold(body: SizedBox()),
        settings: (_) => const Scaffold(body: SizedBox()),
        player: ValueListenableBuilder<bool>(
          valueListenable: showPlayer,
          builder: (_, visible, _) => visible
              ? const SafeArea(top: false, child: SizedBox(key: player, height: 80))
              : const SizedBox.shrink(),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final bar = find.byKey(const Key('shell-bottom-navigation'));
    final barContext = tester.element(bar);
    expect(MediaQuery.paddingOf(barContext).top, 0);
    expect(MediaQuery.paddingOf(barContext).bottom, 34);
    expect(tester.getSize(bar).height, closeTo(80 + 34, .1));
    expect(tester.getRect(find.byKey(player)).bottom,
        closeTo(tester.getRect(bar).top, .1));
    expect(tester.getRect(bar).bottom, closeTo(844, .1));
    expect(tester.getRect(find.byKey(content)).top, closeTo(59, .1));
    expect(tester.getRect(find.byKey(content)).bottom,
        closeTo(tester.getRect(find.byKey(player)).top, .1));
    showPlayer.value = false;
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(content)).bottom,
        closeTo(tester.getRect(bar).top, .1));
    showPlayer.value = true;
    await tester.pumpAndSettle();
    // The rail layout still leaves the player responsible for its bottom
    // inset, rather than removing it globally.
    for (final width in [800.0, 1280.0]) {
      tester.view.physicalSize = Size(width, 844);
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      expect(find.byKey(const Key('shell-rail')), findsOneWidget);
      expect(tester.getRect(find.byKey(player)).bottom, closeTo(810, .1));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('keyboard inset is applied once and bottom chrome stays mounted', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    const query = Key('keyboard-query');
    const results = Key('keyboard-results');
    const player = Key('keyboard-player');
    double? innerInset;
    await tester.pumpWidget(MaterialApp(
      theme: Brand.theme(Brightness.dark).copyWith(platform: TargetPlatform.iOS),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: AdaptiveShell(
        search: (_) => Scaffold(body: Column(children: [
          const TextField(key: query),
          Expanded(child: Builder(builder: (context) {
            innerInset = MediaQuery.viewInsetsOf(context).bottom;
            return ListView.builder(
              key: results,
              itemExtent: 48,
              itemCount: 100,
              itemBuilder: (_, index) => Text('Result $index'),
            );
          })),
        ])),
        recent: (_) => const Scaffold(body: SizedBox()),
        settings: (_) => const Scaffold(body: SizedBox()),
        player: const SizedBox(key: player, height: 80, child: Text('Player fixture')),
      ),
    ));
    await tester.pumpAndSettle();
    final playerElement = tester.element(find.byKey(player));
    final listElement = tester.element(find.byKey(results));
    await tester.enterText(find.byKey(query), 'retained query');
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    expect(innerInset, 0);
    expect(find.byKey(const Key('shell-bottom-navigation')), findsNothing);
    expect(find.byKey(player), findsNothing);
    expect(tester.element(find.byKey(player, skipOffstage: false)), same(playerElement));
    expect(tester.element(find.byKey(results)), same(listElement));
    expect(tester.getBottomRight(find.byKey(results)).dy, closeTo(524, .1));
    expect(tester.getSize(find.byKey(results)).height, greaterThan(400));
    await tester.drag(find.byKey(results), const Offset(0, -180));
    await tester.pumpAndSettle();
    final scrollable = find.descendant(
      of: find.byKey(results), matching: find.byType(Scrollable),
    );
    expect(tester.state<ScrollableState>(scrollable).position.pixels,
        greaterThan(0));
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shell-bottom-navigation')), findsOneWidget);
    expect(tester.element(find.byKey(player)), same(playerElement));
    expect(tester.element(find.byKey(results)), same(listElement));
    expect(find.text('retained query'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long list remains mounted and retains its offset across tab and width changes', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 840);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
      theme: Brand.theme(Brightness.light),
      locale: const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: AdaptiveShell(
        search: (_) => Scaffold(body: ListView.builder(
          key: const Key('long-list-fixture'),
          itemCount: 500, itemExtent: 56,
          itemBuilder: (_, index) => Text('Fixture $index'),
        )),
        recent: (_) => const Scaffold(body: SizedBox()),
        settings: (_) => const Scaffold(body: SizedBox()),
        player: const SizedBox.shrink(),
      ),
    ));
    await tester.pumpAndSettle();
    final scroll = find.descendant(
      of: find.byKey(const Key('long-list-fixture')),
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scroll).position;
    position.jumpTo(12000);
    await tester.pumpAndSettle();
    tester.widget<NavigationRail>(find.byType(NavigationRail)).onDestinationSelected!(2);
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    tester.widget<NavigationBar>(find.byType(NavigationBar)).onDestinationSelected!(0);
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(scroll).position, same(position));
    expect(position.pixels, 12000);
    expect(find.text('Fixture 215').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dark Persian and large text shell keeps working destinations', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
      theme: Brand.theme(Brightness.dark),
      locale: const Locale('fa'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2), disableAnimations: true),
        child: child!,
      ),
      home: AdaptiveShell(
        search: (context) => Scaffold(body: ContentState.loading(context)),
        recent: (_) => const Scaffold(body: SizedBox()),
        settings: (_) => const Scaffold(body: SizedBox()),
        player: const SizedBox.shrink(),
      ),
    ));
    await tester.pumpAndSettle();
    final nav = find.byType(NavigationBar);
    expect(Directionality.of(tester.element(nav)), TextDirection.rtl);
    expect(tester.widget<NavigationBar>(nav).destinations.length, 3);
    expect(find.text('در حال بارگیری'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
