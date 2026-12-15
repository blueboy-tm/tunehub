import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/app/dependencies.dart';

typedef AppPreferences = ({ThemeMode theme, String localeTag, bool persian});

final preferencesControllerProvider =
    NotifierProvider<PreferencesController, AppPreferences>(
      PreferencesController.new,
    );

/// Narrow projection while legacy discovery coordination migrates.
class PreferencesController extends Notifier<AppPreferences> {
  @override
  AppPreferences build() {
    final session = ref.watch(discoveryProvider);
    AppPreferences snapshot() => (
      theme: session.theme,
      localeTag: session.localeTag,
      persian: session.persian,
    );
    void changed() {
      final next = snapshot();
      if (next != state) state = next;
    }
    session.addListener(changed);
    ref.onDispose(() => session.removeListener(changed));
    return snapshot();
  }

  void update({ThemeMode? theme, String? localeTag, bool? persian}) {
    ref.read(discoveryProvider).updateSettings(
      mode: theme,
      languageTag: localeTag,
      usePersian: persian,
    );
  }
}
