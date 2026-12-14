import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/artwork/data/artwork_cache.dart';

/// Narrow artwork capability. Gallery observation and request admission retain
/// the session lifetime; widgets do not need the discovery coordinator itself.
abstract interface class ArtworkAccess implements Listenable {
  factory ArtworkAccess.forSession(Discovery session) = _SessionArtworkAccess;

  ArtworkCache get artwork;
  List<String> get priority;
  Set<String> get enabled;
  MusicItem? projectItem(MusicItem item);
  bool artworkAllowed(String provider);
  void record(String stage, Json data);
}

class _SessionArtworkAccess implements ArtworkAccess {
  final Discovery _session;
  const _SessionArtworkAccess(this._session);

  @override
  ArtworkCache get artwork => _session.artwork;
  @override
  List<String> get priority => _session.priority;
  @override
  Set<String> get enabled => _session.enabled;
  @override
  MusicItem? projectItem(MusicItem item) => _session.projectItem(item);
  @override
  bool artworkAllowed(String provider) => _session.artworkAllowed(provider);
  @override
  void record(String stage, Json data) => _session.record(stage, data);
  @override
  void addListener(VoidCallback listener) => _session.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => _session.removeListener(listener);
}

final artworkAccessProvider = Provider<ArtworkAccess>(
  (ref) => _SessionArtworkAccess(ref.watch(discoveryProvider)),
);
