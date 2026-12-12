import 'package:flutter/foundation.dart';
import 'package:tunehub_core/tunehub_core.dart';

/// Capabilities required by a detail operation. Implemented by the session
/// composition boundary; DetailEntry does not depend on the concrete session.
abstract interface class DetailSession implements Listenable {
  List<String> get priority;
  Set<String> get enabled;
  int get policyGeneration;
  int get viewRevision;
  Future<void>? get maintenance;
  bool hasAdapter(String provider);
  MusicItem? project(MusicKind kind, Json row);
  List<MusicItem> visible(MusicKind kind, List<Json> rows, {
    bool preserveSlots = false,
  });
  Future<Json?> readDetail(String key);
  void saveDetail(String key, Json row);
  UnifiedMusicSearch engineFor({String? only});
  Map<String, SourceDetail> knownAlbumDetails(MusicItem item);
  Map<String, SourceDetail> knownProofSamples(MusicItem selection);
  void rememberArtworkSample(Json sample);
  void reprojectAfterDetail();
  void forgetContradictions(ResolvedIdentity identity);
  void registerIdentity(ResolvedIdentity identity, {String? anchor});
  void indexLinks(String key, String kind, Iterable<String> urls);
  void record(String stage, Json data);
}
