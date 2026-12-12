import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';

final providerPolicyControllerProvider =
    NotifierProvider<ProviderPolicyController, ProviderSelection>(
      ProviderPolicyController.new,
    );

/// Publishes only policy changes, not unrelated search or artwork updates.
class ProviderPolicyController extends Notifier<ProviderSelection> {
  @override
  ProviderSelection build() {
    final session = ref.watch(discoveryProvider);
    void changed() {
      final next = session.providerSelection;
      if (!identical(state, next)) state = next;
    }
    session.addListener(changed);
    ref.onDispose(() => session.removeListener(changed));
    return session.providerSelection;
  }

  void reorder(int old, int next) {
    final session = ref.read(discoveryProvider);
    final order = session.priority.toList();
    order.insert(next, order.removeAt(old));
    session.updateSettings(order: order);
  }

  void setEnabled(String provider, bool enabled) {
    final session = ref.read(discoveryProvider);
    final next = {...session.enabled};
    if (enabled) {
      next.add(provider);
    } else {
      next.remove(provider);
    }
    session.updateSettings(active: next);
  }
}
