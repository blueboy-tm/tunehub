const providerNames = {
  'YM': 'YouTube Music',
  'Y': 'YouTube',
  'Spotify': 'Spotify',
  'SC': 'SoundCloud',
};

/// Immutable selection of enabled music providers and their presentation order.
/// A policy change is applied transactionally by the session coordinator.
class ProviderSelection {
  final List<String> priority;
  final Set<String> enabled;

  ProviderSelection({Iterable<String>? order, Iterable<String>? active})
      : priority = List.unmodifiable({
          ...(order ?? providerNames.keys).where(providerNames.containsKey),
          ...providerNames.keys,
        }),
        enabled = Set.unmodifiable(
          (active ?? providerNames.keys).where(providerNames.containsKey),
        );

  bool sameEnabledAs(ProviderSelection other) =>
      enabled.length == other.enabled.length &&
      enabled.containsAll(other.enabled);

  ProviderSelection update({Iterable<String>? order, Iterable<String>? active}) =>
      ProviderSelection(order: order ?? priority, active: active ?? enabled);

  Map<String, dynamic> toJson() => {
    'order': priority.toList(),
    'enabled': enabled.toList(),
  };
}
