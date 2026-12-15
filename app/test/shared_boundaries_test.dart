import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('explicit presentation icons use the shared icon vocabulary', () {
    for (final entry in Directory('lib').listSync(recursive: true).whereType<File>()) {
      final path = entry.path.replaceAll('\\', '/');
      if (!path.endsWith('.dart') || path.contains('/l10n/generated/') ||
          path.endsWith('/shared/theme/app_icons.dart')) {
        continue;
      }
      expect(RegExp(r'\bIcons\.\w+').hasMatch(entry.readAsStringSync()), isFalse,
          reason: path);
    }
  });
  test('shared music widgets do not import the concrete discovery session', () {
    for (final path in [
      'lib/shared/widgets/music_tiles.dart',
      'lib/shared/widgets/item_actions.dart',
      'lib/shared/navigation/navigation.dart',
      'lib/shared/navigation/adaptive_shell.dart',
      'lib/shared/widgets/design_components.dart',
      'lib/shared/widgets/catalog_anchor.dart',
      'lib/shared/widgets/sort_menu.dart',
      'lib/shared/application/sort_preferences.dart',
      'lib/shared/domain/catalog_sort.dart',
      'lib/shared/widgets/brand_assets.dart',
      'lib/features/artwork/presentation/artwork_view.dart',
      'lib/features/cache/presentation/cache_screens.dart',
      'lib/features/settings/presentation/settings_page.dart',
      'lib/features/discovery/application/detail_entry.dart',
      'lib/features/search/presentation/search_page.dart',
      'lib/features/search/presentation/search_home.dart',
      'lib/features/discovery/presentation/detail_page.dart',
      'lib/features/history/presentation/recently_viewed_page.dart',
      'lib/features/diagnostics/presentation/diagnostics_page.dart',
      'lib/app/router.dart',
    ]) {
      final source = File(path).readAsStringSync();
      expect(source.contains('application/discovery.dart'), isFalse,
          reason: path);
      expect(source.contains("import 'discovery.dart'"), isFalse,
          reason: path);
      expect(source.contains("part of 'discovery.dart'"), isFalse,
          reason: path);
    }
  });

  test('feature domain code has no Flutter or Riverpod dependencies', () {
    final pattern = RegExp(r"""(?:import|export)\s+['"](?:dart:ui|package:(?:flutter|flutter_riverpod|riverpod)/)""");
    for (final file in Directory('lib/features').listSync(recursive: true).whereType<File>()) {
      if (!file.path.contains('/domain/') || !file.path.endsWith('.dart')) {
        continue;
      }
      expect(pattern.hasMatch(file.readAsStringSync()), isFalse,
          reason: file.path);
    }
  });
}
