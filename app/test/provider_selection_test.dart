import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';

void main() {
  test('normalizes order and preserves all 16 enabled-provider combinations', () {
    final providers = providerNames.keys.toList();
    for (var mask = 0; mask < 16; mask++) {
      final active = {
        for (var i = 0; i < providers.length; i++)
          if ((mask & (1 << i)) != 0) providers[i],
      };
      final policy = ProviderSelection(
        order: ['SC', 'SC', 'invalid', 'YM'],
        active: [...active, 'invalid'],
      );
      expect(policy.priority, ['SC', 'YM', 'Y', 'Spotify']);
      expect(policy.enabled, active);
      final reordered = policy.update(order: providers.reversed);
      expect(reordered.sameEnabledAs(policy), isTrue);
      expect(reordered.enabled, active);
      expect(policy.toJson()['enabled'], active.toList());
      expect(() => policy.priority.clear(), throwsUnsupportedError);
      expect(() => policy.enabled.clear(), throwsUnsupportedError);
    }
  });
}
