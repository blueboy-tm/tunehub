import 'package:tunehub_core/tunehub_core.dart';

/// Guards operation starts even in an engine constructed before a setting changed.
class PolicyProvider
    implements
        IncrementalDetailProvider,
        IdentitySearchProvider,
        VideoOwnerProvider,
        ArtistEvidenceProvider {
  final DetailProvider delegate;
  final bool Function(String) enabled;

  PolicyProvider(this.delegate, this.enabled);

  @override
  String get platform => delegate.platform;

  Future<T> _run<T>(Future<T> Function() action) =>
      ProviderRequestPolicy.run(() => enabled(platform), action);

  @override
  Future<ProviderResult> search(String query, {int limit = 10}) =>
      _run(() => delegate.search(query, limit: limit));

  @override
  Future<ProviderResult> searchIdentity(
    MusicKind kind,
    String query, {
    int limit = 10,
  }) => _run(() {
    final adapter = delegate;
    return adapter is IdentitySearchProvider
        ? (adapter as IdentitySearchProvider).searchIdentity(
            kind,
            query,
            limit: limit,
          )
        : adapter.search(query, limit: limit);
  });

  @override
  Future<SourceDetail> fetchDetail(
    MusicItem item,
    String url,
    DetailOptions options,
  ) => _run(() => delegate.fetchDetail(item, url, options));

  @override
  Future<SourceDetail> extendDetail(
    MusicItem item,
    String url,
    DetailOptions options,
    SourceDetail previous,
  ) => _run(() {
    final adapter = delegate;
    return adapter is IncrementalDetailProvider
        ? adapter.extendDetail(item, url, options, previous)
        : adapter.fetchDetail(item, url, options);
  });

  @override
  Future<SourceDetail> fetchArtistEvidence(
    MusicItem item,
    String url,
    DetailOptions options,
  ) => _run(() {
    final adapter = delegate;
    return adapter is ArtistEvidenceProvider
        ? (adapter as ArtistEvidenceProvider).fetchArtistEvidence(
            item,
            url,
            options,
          )
        : adapter.fetchDetail(item, url, options);
  });

  @override
  Future<Hit> lookupVideo(String videoId) => _run(() {
    final adapter = delegate;
    if (adapter is! VideoOwnerProvider) {
      throw UnsupportedError('Video ownership lookup unavailable');
    }
    return (adapter as VideoOwnerProvider).lookupVideo(videoId);
  });

  Future<List<RelatedRecording>> relatedRadio(
    MusicItem seed, {
    required bool Function() cancelled,
  }) => _run(() {
    final adapter = delegate;
    return adapter is YouTubeMusicProvider
        ? adapter.relatedRadio(seed, cancelled: cancelled)
        : Future.value(const <RelatedRecording>[]);
  });

  // Adapter ownership belongs to the app session across policy generations.
  @override
  void close() {}
}
