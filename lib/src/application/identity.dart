import 'dart:async';
import '../domain/model.dart';
import '../domain/matching.dart';
import '../infrastructure/network/request_telemetry.dart';
import '../common/provider_errors.dart';

/// A fetched page, not merely a search hit. Selected links are user-selected
/// seeds; corroborated links have cross-page evidence. A shared Y/YM page
/// may exist without a directly accessible YouTube catalog.
class ResolvedPage {
  final SourceDetail sample;
  final String evidence;
  final List<String> sharedWorks;
  final bool? cachedSampleHasCatalog;
  final bool sampleReused;
  const ResolvedPage(this.sample,this.evidence,
      {this.sharedWorks=const [], this.cachedSampleHasCatalog, this.sampleReused=false});
  Hit get root=>sample.root;
  bool get hasCatalog=>sample.children.any((h)=>h.kind!='artists');
  Json toJson()=>{'platform':root.platform,'id':root.id,'url':root.url,'name':root.title,'evidence':evidence,'shared_works':sharedWorks,'sample_items':sample.children.length,'direct_catalog':hasCatalog,'page_fetched':!sampleReused,if(sampleReused)'sample_reused':true,'warnings':sample.warnings};
}

/// A directly fetched, compatible track withheld while its edition is uncertain.
/// The sample is offered for inspection outside the verified identity pages.
class PossibleTrackSource {
  final SourceDetail sample;
  final String? searchVideoType;
  final String reason;

  const PossibleTrackSource._(this.sample, this.searchVideoType, this.reason);

  Hit get track => sample.root;

  Json toJson() {
    final releases = sample.children.where((hit) =>
        hit.kind == 'albums' && hit.platform == track.platform);
    return {
      'provider': track.platform,
      'id': track.id,
      'url': track.url,
      'title': track.title,
      'raw_title': track.rawTitle,
      'artists': track.artists,
      'duration_ms': track.durationMs,
      if (track.isrc.isNotEmpty) 'isrc': track.isrc,
      if (track.releaseDate.isNotEmpty) 'release_date': track.releaseDate,
      if (track.year.isNotEmpty) 'year': track.year,
      'provenance': 'direct_page',
      'reason': reason,
      if (track.videoType.isNotEmpty) 'video_type': track.videoType,
      if (searchVideoType != null) 'search_video_type': searchVideoType,
      if (sample.metadata['watch_counterpart'] case final Map counterpart)
        'watch_counterpart': counterpart,
      if (sample.metadata['music'] case final List music)
        'structured_music': [
          for (final row in music.whereType<Map>())
            {for (final key in ['song', 'artist', 'album']) key: row[key]},
        ],
      'release_pointers': [
        for (final release in releases)
          {
            'id': release.id,
            'url': release.url,
            'title': release.title,
            'type': release.releaseType.name,
            if (release.releaseDate.isNotEmpty) 'date': release.releaseDate,
            if (release.year.isNotEmpty) 'year': release.year,
          },
      ],
      'observed_release_tracklists': [
        for (final release in releases)
          if (release.releaseTracks.isNotEmpty)
            {
              'release_id': release.id,
              'track_ids': [
                for (final slot in release.releaseTracks)
                  if (slot.kind == 'tracks' && slot.platform == release.platform)
                    slot.id,
              ],
            },
      ],
    };
  }
}

class ResolvedIdentity {
  final MusicItem selected;
  final List<ResolvedPage> pages;
  final Map<String,Json> providers;
  final Map<String,List<Json>> unresolved;
  final List<PossibleTrackSource> possibleSources;
  final int elapsedMs;
  final bool cacheHit;
  final int? cacheAgeMs;
  ResolvedIdentity(this.selected,List<ResolvedPage> pages,Map<String,Json> providers,Map<String,List<Json>> unresolved,this.elapsedMs,{this.cacheHit=false,this.cacheAgeMs,List<PossibleTrackSource> possibleSources=const []}):pages=List.unmodifiable(pages),providers=Map.unmodifiable(providers),unresolved=Map.unmodifiable(unresolved),possibleSources=List.unmodifiable(possibleSources);
  /// Selected URLs whose fetched pages contradict this entity. A timeout or
  /// an inconclusive comparison leaves any earlier evidence intact.
  Set<String> get contradictedUrls => {
    for(final e in unresolved.entries)
      for(final rejection in e.value)
        if(rejection['url']==selected.links[e.key] &&
            !pages.any((page)=>page.root.url==rejection['url']) &&
            const {'page_identity_metadata_mismatch','conflicting_isrc','release_type_mismatch','release_year_mismatch'}
                .contains(rejection['reason']))
          rejection['url'] as String,
  };

  /// Prefer direct, corroborated channel pages over shared Topic aliases.
  Map<String,String> get links=>{for(final p in pages.reversed)p.root.platform:p.root.url};
  MusicItem get item=>MusicItem(kind:selected.kind,name:selected.name,artists:selected.artists,links:links,matchStatus:selected.matchStatus,source:{...selected.source,'selected_links':selected.links,'identity_pages':pages.map((p)=>{...p.toJson(),if(cacheHit)...{'cached_reference':true,'page_fetched':false}}).toList()});
  Json toJson()=>{'stage':'identity','elapsed_ms':elapsedMs,'cache_hit':cacheHit,if(cacheAgeMs!=null)'cache_age_ms':cacheAgeMs,'item':item.toJson(),'pages':pages.map((p)=>{...p.toJson(),if(cacheHit)...{'cached_reference':true,'page_fetched':false}}).toList(),'providers':providers,'unresolved':unresolved,if(possibleSources.isNotEmpty)'possible_sources':possibleSources.map((source)=>source.toJson()).toList()};
}

bool _name(String a,String b)=>norm(a).isNotEmpty&&(norm(a)==norm(b)||scriptCandidate(a,b));
// A VEVO label is only a name compatibility hint for independently
// corroborated YouTube owner IDs. It is not evidence on its own.
bool matchesVevoLabel(String label,String artist){
  final m=RegExp(r'VEVO$',caseSensitive:false).firstMatch(label.trim());
  if(m==null)return false;
  final base=label.trim().substring(0,m.start).trim();
  return base.isNotEmpty&&_name(base,artist);
}
bool _credits(Set<String> a,Set<String> b){if(a.isEmpty||a.length!=b.length)return false;final rest={...b};for(final n in a){final m=rest.where((x)=>_name(x,n)).toList();if(m.length!=1)return false;rest.remove(m.single);}return true;}
bool _track(Hit a,Hit b){
  if(a.kind!='tracks'||b.kind!='tracks')return false;
  if(conflictingRecordingCodes(a,b))return false;
  if(sameResource(a,b))return true;
  if(a.isrc.isNotEmpty&&b.isrc.isNotEmpty)return a.isrc.toUpperCase()==b.isrc.toUpperCase();
  return _trackMetadata(a, b);
}

bool _trackMetadata(Hit a, Hit b) {
  final (x,xc)=metadata(a);final(y,yc)=metadata(b);
  return _name(x,y)&&_credits(xc,yc)&&a.durationMs!=null&&b.durationMs!=null&&a.durationMs!>0&&b.durationMs!>0&&(a.durationMs!-b.durationMs!).abs()<=2500;
}
String? _trackEvidence(Hit candidate, Iterable<Hit> anchors, {bool matchesSelection = true}) {
  final peers = anchors.where((anchor) => anchor.platform != candidate.platform);
  if (peers.any((anchor) => sameResource(anchor, candidate))) {
    return 'shared_youtube_resource';
  }
  if (matchesSelection && candidate.isrc.isNotEmpty && peers.any((anchor) =>
      anchor.isrc.toUpperCase() == candidate.isrc.toUpperCase())) {
    return 'recording_isrc';
  }
  return peers.any((anchor) => _trackMetadata(anchor, candidate)) ? 'recording_metadata' : null;
}

bool _independentTrackPair(Hit a, Hit b) {
  const youtube = {'Y', 'YM'};
  return a.platform != b.platform &&
      !(youtube.contains(a.platform) && youtube.contains(b.platform)) &&
      _track(a, b);
}

// A surviving page needs an independent peer. Withhold a group with
// competing recordings or a chain of only pairwise matches.
List<SourceDetail> _survivingTrackGroup(List<SourceDetail> samples) {
  final supported = samples.where((a) =>
      samples.any((b) => _independentTrackPair(a.root, b.root))).toList();
  return supported.every((a) => supported.every((b) =>
      identical(a, b) || _independentTrackPair(a.root, b.root) ||
      (a.root.platform != b.root.platform && sameResource(a.root, b.root) &&
          !conflictingRecordingCodes(a.root, b.root))))
      ? supported
      : [];
}

const _incompleteCandidateVerification = 'incomplete_candidate_verification';

({List<ResolvedPage> pages, Map<SourceDetail, String> rejected}) _proveTrackCandidates(
  MusicItem item,
  Iterable<SourceDetail> samples,
  List<ResolvedPage> anchors,
  Set<SourceDetail> reused,
  Map<String, Set<String>> unavailableTrackIds, {
  bool requireConsensus = false,
}) {
  final rejected = <SourceDetail, String>{};
  final byProvider = <String, List<ResolvedPage>>{};
  for (final sample in samples) {
    final root = sample.root;
    if (anchors.any((page) => identical(page.sample, sample))) continue;
    if (anchors.any((page) => conflictingRecordingCodes(page.root, root))) {
      rejected[sample] = 'conflicting_isrc';
      continue;
    }
    final evidence = _trackEvidence(root, anchors.map((page) => page.root),
        matchesSelection: _validRoot(item, root));
    final disagreesWithGroup = requireConsensus && evidence != 'shared_youtube_resource' &&
        anchors.any((page) => !_track(page.root, root));
    if (evidence == null || disagreesWithGroup) {
      rejected[sample] = 'insufficient_page_evidence';
    } else {
      (byProvider[root.platform] ??= []).add(ResolvedPage(
        sample, evidence, sampleReused: reused.contains(sample),
      ));
    }
  }
  final candidates = <ResolvedPage>[];
  for (final alternatives in byProvider.values) {
    final exact = alternatives.where((page) => page.evidence != 'recording_metadata');
    final winner = alternatives.singleOrNull ?? exact.singleOrNull;
    for (final page in alternatives) {
      if (identical(page, winner)) {
        candidates.add(page);
      } else {
        rejected[page.sample] = 'multiple_proven_candidates';
      }
    }
  }
  final accepted = <ResolvedPage>[];
  for (final page in candidates) {
    if (candidates.any((peer) => conflictingRecordingCodes(peer.root, page.root))) {
      rejected[page.sample] = 'conflicting_candidate_isrcs';
    } else if (page.evidence == 'recording_metadata' &&
        unavailableTrackIds[page.root.platform]?.any((id) => id != page.root.id) == true) {
      // A failed read leaves a competing native edition unevaluated. Exact
      // evidence can establish the winner independently of that alternative.
      rejected[page.sample] = _incompleteCandidateVerification;
    } else {
      accepted.add(page);
    }
  }
  return (pages: accepted, rejected: rejected);
}

List<String> _shared(SourceDetail a, SourceDetail b) {
  Iterable<Hit> creditedTracks(SourceDetail page) sync* {
    bool credited(Hit hit) {
      if (page.root.kind != 'artists') return true;
      final names = metadata(hit).$2;
      return names.any(
            (name) =>
                _name(name, page.root.title) ||
                matchesVevoLabel(page.root.title, name),
          ) ||
          hit.artistIds.entries.any(
            (credit) =>
                credit.value == page.root.id &&
                names.contains(norm(credit.key)),
          );
    }

    // Expanded release slots may have been omitted from the flat, bounded
    // popular-track section. They are already observed on this exact page.
    final observed = <String>{};
    for (final child in page.children) {
      if (!credited(child)) continue;
      final recordings = child.kind == 'albums' ? child.releaseTracks : [child];
      for (final hit in recordings) {
        if (hit.kind == 'tracks' &&
            hit.platform == page.root.platform &&
            credited(hit) &&
            observed.add(hit.id))
          yield hit;
      }
    }
  }

  final out = <String>{};
  final right = creditedTracks(b).toList();
  for (final x in creditedTracks(a)) {
    for (final y in right) {
      if (!conflictingRecordingCodes(x, y) &&
          (sameResource(x, y) ||
              (!x.tentative && !y.tentative && _track(x, y)))) {
        out.add(metadata(x).$1);
      }
    }
  }
  return out.where((s) => s.isNotEmpty).toList()..sort();
}

/// Complete release evidence is positional. A shared pair of popular songs
/// can occur on unrelated compilations, playlists and alternate editions.
String? _releaseMismatch(SourceDetail a, SourceDetail b) {
  final left = a.root, right = b.root;
  final types = {left.releaseType, right.releaseType}
    ..remove(ReleaseType.unknown);
  if (types.contains(ReleaseType.playlist) || types.length > 1)
    return 'release_type_mismatch';
  if (left.year.isNotEmpty && right.year.isNotEmpty && left.year != right.year)
    return 'release_year_mismatch';
  if (metadata(left).$2.intersection(metadata(right).$2).isEmpty)
    return 'release_credit_mismatch';
  final x = a.children.where((h) => h.kind == 'tracks').toList();
  final y = b.children.where((h) => h.kind == 'tracks').toList();
  if (x.isEmpty || x.length != y.length) return 'tracklist_length_mismatch';
  int? count(SourceDetail s) {
    final total =
        s.metadata['trackCount'] ??
        s.metadata['track_count'] ??
        s.metadata['total_tracks'];
    return int.tryParse('$total');
  }

  if ((count(a) ?? x.length) != (count(b) ?? y.length) ||
      ((a.warnings.containsKey('tracks') || b.warnings.containsKey('tracks')) &&
          (count(a) == null || count(b) == null)))
    return 'incomplete_tracklist';
  final alignedX = alignReleaseCredits(y, x),
      alignedY = alignReleaseCredits(x, y);
  for (var i = 0; i < x.length; i++) {
    if (!_track(alignedX[i], alignedY[i]) || (x[i].tentative && y[i].tentative))
      return 'tracklist_slot_mismatch';
  }
  return null;
}

/// Positive evidence that can be reused outside the selected detail page.
bool provenPagePair(ResolvedPage left, ResolvedPage right) {
  final a = left.root, b = right.root;
  if (a.platform == b.platform ||
      a.kind != b.kind ||
      conflictingRecordingCodes(a, b))
    return false;
  if (sameResource(a, b)) return true;
  if (a.kind == 'tracks') return _track(a, b);
  if (a.kind == 'albums')
    return _releaseMismatch(left.sample, right.sample) == null;
  if (!_name(a.title, b.title)) return false;
  if (a.platform == 'Y' || b.platform == 'Y') {
    final youtube = a.platform == 'Y' ? left : right,
        anchor = a.platform == 'Y' ? right : left;
    return _channelOverlap(
          youtube.sample,
          _artistPageVideos(
            anchor.sample,
            anchor.root.title,
          ).map((h) => h.youtubeId).toSet(),
          anchor.root.title,
        ).length >=
        2;
  }
  return _shared(left.sample, right.sample).length >= 2;
}
bool _validRoot(MusicItem item,Hit root){
  if(root.kind!=item.kind.plural)return false;
  if(item.kind==MusicKind.artist)return _name(item.name,root.title);
  if (item.kind==MusicKind.track && root.platform=='Y' && item.links['Y']==root.url) {
    final uri=Uri.tryParse(root.url);
    if (uri?.host=='www.youtube.com' && uri?.queryParameters['v']==root.id &&
        item.artists.isNotEmpty && _name(item.name,cleanTrackTitle(root.rawTitle.isEmpty?
            root.title:root.rawTitle,item.artists))) return true;
  }
  final seed=Hit(kind:item.kind.plural,platform:'',id:'',title:item.name,url:'',artists:item.artists);
  final (a,x)=metadata(seed);final (b,y)=metadata(root.kind=='albums'&&root.platform=='Y'?root.copyWith(title:root.title.replaceFirst(RegExp(r'^Album - ',caseSensitive:false),'')):root);
  if (root.kind == 'tracks' && root.platform == 'Y' && y.isEmpty &&
      _isMarkedTrackCandidate(item, root)) return true;
  return _name(a,b)&&(x.isEmpty||y.isEmpty||x.any((n)=>y.any((m)=>_name(n,m))));
}

bool _isMarkedTrackCandidate(MusicItem item, Hit hit) {
  final title = hit.rawTitle.isEmpty ? hit.title : hit.rawTitle;
  return officialLabel.hasMatch(title) &&
      _name(cleanTrackTitle(item.name, item.artists), cleanTrackTitle(title, item.artists));
}

// A video listed on the directly fetched YM artist page is eligible for an
// EXACT resource/owner comparison even when its music classification is
// tentative (artist-page video rows often omit videoType). Do not promote it
// for title-only matching or treat the page's credit as uploader ownership.
Iterable<Hit> _artistPageVideos(SourceDetail page,String artist)=>page.children.where((h)=>
  h.platform=='YM'&&h.kind=='tracks'&&RegExp(r'^[\w-]{11}$').hasMatch(h.youtubeId)&&
  h.artists.any((n)=>_name(n,artist)));
Set<String> _channelOverlap(SourceDetail candidate,Set<String> ids,String artist)=>candidate.children.where((h)=>
  h.platform=='Y'&&h.kind=='tracks'&&h.channelId==candidate.root.id&&h.id==h.youtubeId&&
  ids.contains(h.id)&&h.artists.any((n)=>_name(n,artist))).map((h)=>h.id).toSet();

/// Identity resolution intentionally uses only selected entity searches and
/// bounded direct page samples. It never searches an artist's songs by name.
class IdentityResolver {
  final List<SearchProvider> providers;
  final Duration timeout;
  IdentityResolver(this.providers,{this.timeout=const Duration(seconds:25)});
  Future<ResolvedIdentity> resolve(MusicItem item,{Map<String,SourceDetail> knownSamples=const {},List<SourceDetail> referenceSamples=const [],bool revalidate=false,bool resolveMissing=true,bool searchKnownProviders=true,Set<String> skipIdentitySearchFor=const {},Map<String, SourceDetail> knownAlbumDetails=const {},int searchLimit=10,CancellationToken? cancellation,FutureOr<void> Function(ResolvedIdentity)? onProgress})async{
    if(searchLimit<1||searchLimit>50||item.name.trim().isEmpty)throw ArgumentError('Invalid identity request');
    cancellation?.check();final watch=Stopwatch()..start();
    // Bound the profile evidence probe. Album samples may
    // be truncated and must not be presented as complete tracklists.
    final searchArtist = item.kind == MusicKind.artist &&
        item.source['profile_selection'] == 'search_group';
    final verifyGroup = revalidate || searchArtist || item.source['selection_origin']=='search' ||
        item.matchStatus=='possible_editions' || item.matchStatus=='possible_releases';
    final searchEvidence=item.source['direct_search_evidence']==true;
    final probe=DetailOptions(albumLimit:20,trackLimit:searchEvidence?60:30,expandAlbums:searchEvidence?1:0,resolveMissing:false,resolveRelatedArtists:false,youtubeMetadataBudget:0);
    // SoundCloud can expose an artist's recordings only through label releases.
    final scArtistProbe = DetailOptions(albumLimit: 20, trackLimit: 30, expandAlbums: 1,
        resolveMissing: false, resolveRelatedArtists: false, youtubeMetadataBudget: 0);
    // YM artist previews often omit duration. A small direct Songs section
    // sample supplies durations without lowering the recording proof gate.
    final ymSearchProbe = DetailOptions(albumLimit: 20, trackLimit: searchEvidence?60:40,
        expandAlbums: searchEvidence?1:0, resolveMissing: false, resolveRelatedArtists: false,
        youtubeMetadataBudget: 0);
    final pages=<ResolvedPage>[];final reports=<String,Json>{};final unresolved=<String,List<Json>>{};
    final active=providers.whereType<DetailProvider>().toList();
    final queried=<String,Set<String>>{};
    final attempts=<String,List<Json>>{};
    final reused = <SourceDetail>{};
    final trackSamples = <SourceDetail>[];
    final unavailableTrackIds = <String, Set<String>>{};
    final preliminaryIncompleteTracks = <SourceDetail>[];
    final directTrackCounterparts = <SourceDetail>[];
    final searchVideoTypes = <(String, String, String), String>{};
    final possibleSources = <PossibleTrackSource>[];
    Json? exactTrackLookup;
    void reject(String p,String url,String reason,{String? name}){(unresolved[p]??=[]).add({'url':url,'reason':reason,if(name!=null)'name':name});}
    Future<SourceDetail?> read(DetailProvider p,String url,{String? provenOwnerId,String? exactVideoId,String? trackCandidateId})async{
      if(!(queried[p.platform]??=<String>{}).add(url))return null;
      cancellation?.check();final timer=Stopwatch()..start();
      // A host can supply an exact, still-fresh release expansion previously
      // returned by this engine. Reuse only the selected provider URL.
      final sample = knownSamples[url];
      if (exactVideoId == null && sample != null && sample.root.url==url && item.links[p.platform]==url &&
          sample.root.platform==p.platform && _validRoot(item,sample.root)) {
        reused.add(sample);
        (attempts[p.platform]??=[]).add({'url':url,'status':'reused',
          'reason':'fresh_identity_sample',...RequestTelemetry().toJson()});
        return sample;
      }
      final known = knownAlbumDetails[url];
      if (item.kind == MusicKind.album && known != null &&
          url == item.links[p.platform] && known.root.url == url &&
          known.root.platform == p.platform && _validRoot(item, known.root) &&
          known.warnings.isEmpty && known.root.releaseTracks.isNotEmpty) {
        final detail = SourceDetail(known.root, children: [
          ...known.root.releaseTracks,
          ...known.children.where((hit) => hit.kind == 'artists' &&
              hit.platform == p.platform && known.root.artistIds.values.contains(hit.id)),
        ], metadata: known.metadata);
        reused.add(detail);
        (attempts[p.platform] ??= []).add({
          'url': url, 'status': 'reused', 'items': detail.children.length,
          'elapsed_ms': timer.elapsedMilliseconds,
          ...RequestTelemetry().toJson(),
        });
        return detail;
      }
      final metrics = RequestTelemetry();
      try{
        // The short YM landing preview often omits recording durations.
        // Use its bounded direct Songs probe whenever those recordings will
        // be used to prove another enabled catalog, including a missing YM page.
        final gatherEvidence = item.kind == MusicKind.artist &&
            p.platform == 'YM' &&
            active.any((provider) => provider.platform != 'YM') &&
            (resolveMissing || (searchArtist && item.links.length > 1));
        final sparseSoundCloudProbe = item.kind == MusicKind.artist &&
            p.platform == 'SC' && active.length > 1 &&
            (resolveMissing || (searchArtist && item.links.length > 1));
        var d = await metrics.measure(() => gatherEvidence && p is ArtistEvidenceProvider
            ? (p as ArtistEvidenceProvider).fetchArtistEvidence(item, url, ymSearchProbe)
            : p.fetchDetail(item, url, sparseSoundCloudProbe ? scArtistProbe : probe)).timeout(timeout);
        if (gatherEvidence && p is! ArtistEvidenceProvider &&
            p is IncrementalDetailProvider && d.root.platform == 'YM' &&
            _validRoot(item, d.root)) {
          try {
            final enriched = await metrics.measure(() => p.extendDetail(item, url, ymSearchProbe, d))
                .timeout(const Duration(seconds: 10));
            if (enriched.root.id == d.root.id && enriched.root.platform == 'YM') {
              final children = <String, Hit>{
                for (final hit in d.children) '${hit.kind}:${hit.id}': hit,
              };
              for (final hit in enriched.children) {
                final key = '${hit.kind}:${hit.id}';
                final preview = children[key];
                children[key] = preview == null ? hit : retainHit(preview, hit);
              }
              d = SourceDetail(d.root, children: children.values.toList(),
                  metadata: enriched.metadata,
                  warnings: {...d.warnings, ...enriched.warnings});
            }
          } catch (error) {
            (attempts[p.platform] ??= []).add({
              'url': url, 'status': 'partial', 'error': safeError(error),
              'reason': 'section_probe_failed',
            });
          }
        }
        cancellation?.check();
        final provenVevo=item.kind==MusicKind.artist&&p.platform=='Y'&&d.root.kind=='artists'&&d.root.id==provenOwnerId&&matchesVevoLabel(d.root.title,item.name);
        final valid = exactVideoId == null
            ? (_validRoot(item,d.root) || provenVevo ||
                (trackCandidateId != null && d.root.kind == 'tracks' && d.root.url == url)) &&
                (trackCandidateId == null || d.root.id == trackCandidateId)
            : d.root.kind == 'tracks' && d.root.id == exactVideoId &&
                d.root.youtubeId == exactVideoId && d.root.url == url;
        if(d.root.platform!=p.platform||!valid){(attempts[p.platform]??=[]).add({'url':url,'status':'rejected','name':d.root.title,'reason':'page_identity_metadata_mismatch'});reject(p.platform,url,'page_identity_metadata_mismatch',name:d.root.title);return null;}
        (attempts[p.platform]??=[]).add({'url':url,'id':d.root.id,'status':'fetched','items':d.children.length,'elapsed_ms':timer.elapsedMilliseconds,...metrics.toJson()});return d;
      }on SearchCancelled{rethrow;}catch(e){(attempts[p.platform]??=[]).add({'url':url,'status':'error','error':safeError(e),'elapsed_ms':timer.elapsedMilliseconds,...metrics.toJson()});reject(p.platform,url,'page_unavailable');return null;}
    }
    final previews = <ResolvedPage>[];
    final selected = await Future.wait(active.map((p) async {
      final url = item.links[p.platform];
      if (url == null) return null;
      final detail = await read(p, url);
      if (detail != null && onProgress != null && cancellation?.isCancelled != true &&
          (!verifyGroup || p.platform == item.links.keys.firstOrNull)) {
        previews.add(ResolvedPage(detail, 'selected_page', sampleReused: reused.contains(detail)));
        await onProgress(ResolvedIdentity(item, previews, {
          for (final provider in active)
            provider.platform: {
              'status': previews.any((page) => page.root.platform == provider.platform)
                  ? 'resolved' : 'pending',
            },
        }, const {}, watch.elapsedMilliseconds));
      }
      return detail;
    }));
    cancellation?.check();
    final fetched = selected.whereType<SourceDetail>().toList();
    if (verifyGroup || item.kind == MusicKind.track) {
      // A search group can include plausible same-name profiles. The first
      // selected URL is the seed, and secondary pages need catalog evidence.
      final order = item.links.keys.toList();
      fetched.sort((a, b) => order.indexOf(a.root.platform)
          .compareTo(order.indexOf(b.root.platform)));
    }
    final seed = verifyGroup
        ? fetched.where((detail) => detail.root.platform == item.links.keys.firstOrNull).firstOrNull
        : fetched.firstOrNull;
    for (final detail in fetched) {
      final root = detail.root;
      final shared = root.platform == 'Y' && (verifyGroup
          ? pages.any((page) => page.root.platform == 'YM' && sameResource(page.root, root))
          : fetched.any((page) => page.root.platform == 'YM' && sameResource(page.root, root)));
      final trustedSample=knownSamples[root.url]==detail && !revalidate &&
          (item.source['validated_urls'] as List? ?? []).contains(root.url);
      if (!verifyGroup || identical(detail, seed) || trustedSample || (shared &&
          !pages.any((p)=>conflictingRecordingCodes(p.root,root)))) {
        pages.add(ResolvedPage(detail,
            shared ? 'shared_youtube_resource' : 'selected_page', sampleReused: reused.contains(detail)));
        continue;
      }
      if(item.kind!=MusicKind.artist) {
        final mismatch = seed == null ? 'missing_seed' : item.kind==MusicKind.album
            ? _releaseMismatch(seed,detail) : !_track(seed.root,root) ||
                pages.any((p)=>conflictingRecordingCodes(p.root,root)) ? 'recording_mismatch' : null;
        if (mismatch==null) {
          pages.add(ResolvedPage(detail,item.kind==MusicKind.album?'shared_tracklist':'recording_metadata'));
        } else {
          reject(root.platform,root.url,mismatch,name:root.title);
        }
        continue;
      }
      var proof = const <String>[];
      for (final anchor in pages.where((page) => page.evidence != 'shared_youtube_resource')) {
        SourceDetail withLinkedWorks(SourceDetail direct) {
          final extra =
              (item.source['source_rows']?[direct.root.url]?['linked_recordings']
                          as List? ??
                      [])
                  .whereType<Map>()
                  .map((r) => Hit.fromJson(Json.from(r)))
                  .where(
                    (h) =>
                        h.kind == 'tracks' &&
                        h.platform == direct.root.platform &&
                        (h.platform == 'SC'
                            ? h.profileId == direct.root.id
                            : h.artistIds.values.contains(direct.root.id)) &&
                        h.artists.any((n) => _name(n, direct.root.title)),
                  );
          return SourceDetail(direct.root, children: [...direct.children, ...extra]);
        }
        final sharedWorks = _shared(withLinkedWorks(anchor.sample),withLinkedWorks(detail));
        if (sharedWorks.length > proof.length) proof = sharedWorks;
        if (proof.length >= 2) break;
      }
      if(root.platform=='Y' && pages.any((p)=>provenPagePair(p,ResolvedPage(detail,'candidate')))){
        final ids=pages.where((p)=>p.root.platform=='YM').expand((p)=>_artistPageVideos(p.sample,item.name)).map((h)=>h.youtubeId).toSet();
        pages.add(ResolvedPage(detail,'shared_channel_videos',sharedWorks:_channelOverlap(detail,ids,item.name).toList()));
      } else if (root.platform != 'Y' && proof.length >= 2) {
        pages.add(ResolvedPage(detail, 'shared_catalog_works', sharedWorks: proof));
      } else {
        reject(root.platform, root.url, 'insufficient_page_evidence', name: root.title);
      }
    }
    final ym = pages.where((page) => page.root.platform == 'YM')
        .firstOrNull?.sample;
    final anchors=[...pages,if(pages.isEmpty)
      for(final sample in referenceSamples) if(_validRoot(item,sample.root)) ResolvedPage(sample,'saved_reference',sampleReused:true)];
    // A real album playlist ID exposed by YM is a legitimate direct lookup;
    // the same is true of a shared video ID. Artist aliases do NOT block
    // independent discovery of the official channel.
    Future<void> addSharedYouTubePage(Hit root) async {
      final isTrack = item.kind == MusicKind.track;
      final skip = !resolveMissing ? 'missing_resolution_disabled'
          : skipIdentitySearchFor.contains('Y') ? 'provider_skipped'
          : pages.any((page) => page.root.platform == 'Y') ? 'youtube_already_resolved'
          : null;
      if (skip != null) {
        if (isTrack) exactTrackLookup = {'status':'not_scheduled','reason':skip};
        return;
      }
      final id = root.youtubeId;
      final path = switch (item.kind) {
        MusicKind.artist when RegExp(r'^UC[\w-]{22}$').hasMatch(id) => 'channel/$id',
        MusicKind.album when id.startsWith('OLAK5uy_') => 'playlist?list=$id',
        MusicKind.track when root.kind == 'tracks' && root.id == id &&
            RegExp(r'^[\w-]{11}$').hasMatch(id) => 'watch?v=$id',
        _ => null,
      };
      final youtube = active.where((provider) => provider.platform == 'Y').firstOrNull;
      if (youtube == null || path == null) {
        if (isTrack) exactTrackLookup = {'status':'not_scheduled',
          'reason':youtube == null ? 'provider_disabled' : 'invalid_native_video_id'};
        return;
      }
      final url = 'https://www.youtube.com/$path';
      if (isTrack && queried['Y']?.contains(url) == true) {
        exactTrackLookup = {'status':'not_scheduled','reason':'url_already_attempted','url':url};
        return;
      }
      final detail = await read(youtube, url, exactVideoId: isTrack ? id : null);
      if (isTrack) {
        final attempt = attempts['Y']?.lastOrNull;
        exactTrackLookup = {
          'url': url,
          'status': detail == null ? 'failed' : 'fetched',
          if (detail == null) 'reason': attempt?['reason'] ?? 'page_unavailable',
        };
      }
      if (detail != null && sameResource(root, detail.root)) {
        if (isTrack) directTrackCounterparts.add(detail);
        if (pages.any((page) => conflictingRecordingCodes(page.root, detail.root))) {
          if (isTrack) exactTrackLookup = {'status':'failed','reason':'conflicting_isrc','url':url};
          reject('Y', detail.root.url, 'conflicting_isrc', name: detail.root.title);
          return;
        }
        pages.add(ResolvedPage(detail, 'shared_youtube_resource'));
      }
    }

    if (ym != null) await addSharedYouTubePage(ym.root);
    cancellation?.check();
    bool isManualTrackCandidate(SourceDetail sample, List<ResolvedPage> evidence) {
      final root = sample.root;
      return const {'YM', 'Y', 'SC'}.contains(root.platform) &&
          _validRoot(item, root) &&
          evidence.any((page) {
            final peer = page.root;
            final a = peer.durationMs, b = root.durationMs;
            return peer.platform != root.platform &&
                (a == null || b == null || (a - b).abs() <= 2500);
          }) &&
          !evidence.any((page) => conflictingRecordingCodes(page.root, root));
    }
    PossibleTrackSource manualTrackCandidate(SourceDetail sample, String reason) {
      final root = sample.root;
      return PossibleTrackSource._(
        sample, searchVideoTypes[(root.platform, root.id, root.url)], reason,
      );
    }

    Future<List<ResolvedPage>> discover(DetailProvider p, {String? verifiedAlternate})async{
      if (skipIdentitySearchFor.contains(p.platform)) return [];
      final selectedUrl=item.links[p.platform];
      final rejected=unresolved[p.platform]?.any((r)=>r['url']==selectedUrl &&
          r['reason']!='page_unavailable')??false;
      final known = !searchKnownProviders && selectedUrl!=null && !rejected;
      final existing=pages.where((x)=>x.root.platform==p.platform).toList();
      final independentY=item.kind==MusicKind.artist&&p.platform=='Y'&&(existing.isEmpty||existing.every((x)=>x.evidence=='shared_youtube_resource'||!x.hasCatalog));
      final knownSharedChannel = known && independentY && ym != null &&
          Uri.tryParse(item.links['Y'] ?? '')?.pathSegments.lastOrNull == ym.root.youtubeId;
      if ((known && !knownSharedChannel) || !resolveMissing ||
          (!revalidate && existing.isNotEmpty && !independentY) || (anchors.isEmpty && !revalidate)) return [];

      final query=item.kind==MusicKind.artist?(verifiedAlternate??item.name):'${item.artists.join(' ')} ${item.name}'.trim();
      final candidates=<String,String>{};
      final pageVideos=independentY&&ym!=null?_artistPageVideos(ym,item.name).toList():<Hit>[];
      final pageVideoIds=pageVideos.map((h)=>h.youtubeId).toSet();
      // Start narrow entity search concurrently with optional owner probes.
      // Capture errors inside the future so a failed search never becomes an
      // unhandled asynchronous error while the probes are still running.
      Future<(ProviderResult?,String?,int,Map<String, int>)> searchName(String text)async{
        final searchWatch=Stopwatch()..start();
        final metrics = RequestTelemetry();
        try {
          final result = await metrics.measure(() => p is IdentitySearchProvider
              ? (p as IdentitySearchProvider).searchIdentity(item.kind, text, limit: searchLimit)
              : p.search(text, limit: searchLimit)).timeout(timeout);
          return (result, null, searchWatch.elapsedMilliseconds, metrics.toJson());
        } catch (error) {
          return (null, safeError(error), searchWatch.elapsedMilliseconds, metrics.toJson());
        }
      }
      final searchFuture = known
          ? Future<(ProviderResult?, String?, int, Map<String, int>)>.value((null, null, 0, const <String, int>{}))
          : searchName(query);
      // Channel IDs explicitly returned in real YM artist-page video metadata.
      if(independentY&&ym!=null){for(final h in pageVideos){if(RegExp(r'^UC[\w-]{22}$').hasMatch(h.channelId))candidates[h.channelId]='https://www.youtube.com/channel/${h.channelId}';}}
      // Inspect a few already-known video IDs, favoring official music videos.
      // This is NOT an artist-name track search. A channel with two observed
      // matching video owners is eligible even if its uploads page is empty.
      final ownerEvidence=<String,Set<String>>{};
      final ownerReports=<Json>[];
      if(independentY&&ym!=null&&p is VideoOwnerProvider){
        final known=<String,Hit>{};
        for(final h in pageVideos){known.putIfAbsent(h.youtubeId,()=>h);}
        // Favor video-section entries over already-known audio/Topic rows.
        int priority(Hit h)=>h.videoType=='MUSIC_VIDEO_TYPE_OMV'||officialLabel.hasMatch(h.rawTitle)?3:h.tentative?2:1;
        final ordered=known.values.toList()..sort((a,b){final c=priority(b).compareTo(priority(a));return c!=0?c:a.rank.compareTo(b.rank);});
        final results=await Future.wait(ordered.take(4).map((h)async{
          final metrics = RequestTelemetry();
          try {
            final actual = await metrics.measure(() =>
                (p as VideoOwnerProvider).lookupVideo(h.youtubeId))
                .timeout(const Duration(seconds: 5));
            return (h, actual, null as String?, metrics.toJson());
          } catch (error) {
            return (h, null as Hit?, safeError(error), metrics.toJson());
          }
        }));
        cancellation?.check();
        for(final (original,actual,error,metrics) in results){
          if(actual==null){ownerReports.add({'video_id':original.youtubeId,'error':error,...metrics});continue;}
          final authors = actual.profileName.isEmpty
              ? actual.artists
              : [actual.profileName.replaceFirst(RegExp(r'\s+-\s+Topic$', caseSensitive: false), '')];
          final authorMatches=authors.any((n)=>_name(n,item.name)||matchesVevoLabel(n,item.name));
          ownerReports.add({'video_id':original.youtubeId,'channel_id':actual.channelId,'author':authors,'author_matches':authorMatches,...metrics});
          if(actual.id!=original.youtubeId||actual.kind!='tracks'||actual.platform!='Y'||!RegExp(r'^UC[\w-]{22}$').hasMatch(actual.channelId)||!authorMatches)continue;
          (ownerEvidence[actual.channelId]??=<String>{}).add(actual.id);
        }
        // Prioritize observed owners over ordinary name-only candidates.
        final hinted={...candidates};candidates.clear();
        for(final entry in ownerEvidence.entries.where((e)=>e.value.length>=2)){candidates[entry.key]='https://www.youtube.com/channel/${entry.key}';}
        for(final entry in hinted.entries){candidates.putIfAbsent(entry.key,()=>entry.value);}
      }
      final (searchResult,searchError,searchMs,searchMetrics)=await searchFuture;
      cancellation?.check();
      final previousQueries = reports[p.platform]?['identity_queries'] as List<Json>?;
      reports[p.platform]={'query':query,'query_kind':item.kind.name,'narrow_search':p is IdentitySearchProvider,'search_ms':searchMs,if(searchError!=null)'search_error':searchError,if(searchResult!=null)'search_warnings':searchResult.warnings,'video_owner_probes':ownerReports,if(independentY)'ym_page_video_ids':pageVideoIds.toList()};
      final searchReports=<Json>[...?previousQueries];
      void addSearch(String text,ProviderResult? result,String? error,int ms,Map<String, int> metrics){
        final eligible=result?.hits.where((h)=>h.platform==p.platform&&_validRoot(item,h)).toList()??<Hit>[];
        final hits = result?.hits.length ?? 0;
        searchReports.add({'query':text,'hits':hits,'eligible_hits':eligible.length,'elapsed_ms':ms,...metrics,if(error!=null)'error':error,if(result!=null)'warnings':result.warnings,
          if (item.kind == MusicKind.track) 'outcome': error != null ? 'search_error'
              : hits == 0 ? 'no_results' : eligible.isEmpty ? 'no_eligible_candidates' : 'eligible_candidates',
        });
        for(final h in eligible){
          candidates.putIfAbsent(h.id,()=>h.url);
          if (item.kind == MusicKind.track && h.videoType.isNotEmpty) {
            searchVideoTypes.putIfAbsent((h.platform, h.id, h.url), () => h.videoType);
          }
        }
      }
      if (!known) {
        addSearch(query,searchResult,searchError,searchMs,searchMetrics);
      } else {
        reports[p.platform]!['search_avoided'] = 'known_shared_channel';
      }
      // One alternate spelling, drawn from already fetched artist pages,
      // only if the first narrow search returned no eligible profiles.
      // The candidate still needs the normal independent catalog proof.
      if(item.kind==MusicKind.artist&&!independentY&&p is IdentitySearchProvider&&candidates.isEmpty&&verifiedAlternate==null){
        final alternate=anchors.map((a)=>a.root.title).where((n)=>norm(n)!=norm(query)&&scriptCandidate(n,query)).firstOrNull;
        if(alternate!=null){
          final (result,error,ms,metrics)=await searchName(alternate);cancellation?.check();
          addSearch(alternate,result,error,ms,metrics);
          if(error!=null)reports[p.platform]!['search_error']=error;
          else if(result!=null)reports[p.platform]!.remove('search_error');
        }
      }
      reports[p.platform]!['identity_queries']=searchReports;
      final channelReports=<Json>[];
      if(independentY)reports[p.platform]!['channel_evidence']=channelReports;
      final proofAnchors = [
        ...anchors,
        if (verifiedAlternate != null)
          ...pages.where((page) => page.evidence == 'shared_channel_videos'),
      ];
      final found=<ResolvedPage>[];
      final idsByUrl = <String, String>{};
      for (final entry in candidates.entries) {
        idsByUrl.putIfAbsent(entry.value, () => entry.key);
      }
      final urls=idsByUrl.keys.where((u)=>!(queried[p.platform]?.contains(u)??false)).take(3).toList();
      final samples=await Future.wait(urls.map((u){
        final id=Uri.tryParse(u)?.pathSegments.lastOrNull;
        return read(p,u,provenOwnerId:id!=null&&(ownerEvidence[id]?.length??0)>=2?id:null,
            trackCandidateId:item.kind == MusicKind.track ? idsByUrl[u] : null);
      }));
      if (item.kind == MusicKind.track) {
        // The URL may also have failed before search, for example during a
        // selected-page read. Reuse its outcome without repeating the read.
        final unavailableUrls = unresolved[p.platform]
            ?.where((entry) => entry['reason'] == 'page_unavailable')
            .map((entry) => entry['url']).toSet() ?? const {};
        final unavailable = candidates.entries
            .where((entry) => unavailableUrls.contains(entry.value)).toList()
          ..sort((a, b) => a.key.compareTo(b.key));
        if (unavailable.isNotEmpty) {
          unavailableTrackIds[p.platform] = unavailable.map((entry) => entry.key).toSet();
          reports[p.platform]!['incomplete_candidates'] = [
            for (final entry in unavailable)
              {'id': entry.key, 'url': entry.value, 'reason': 'page_unavailable'},
          ];
        }
        final fetchedTracks = samples.whereType<SourceDetail>().where((sample) =>
            !existing.any((page) => page.root.id == sample.root.id));
        trackSamples.addAll(fetchedTracks);
        if (onProgress != null && existing.isEmpty) {
          final manual = [
            for (final sample in fetchedTracks)
              if (isManualTrackCandidate(sample, proofAnchors))
                manualTrackCandidate(sample, 'verification_pending'),
          ];
          if (manual.isNotEmpty) {
            await onProgress(ResolvedIdentity(item, anchors, const {}, const {},
                watch.elapsedMilliseconds, possibleSources: manual));
            cancellation?.check();
          }
        }
        // The preliminary result schedules the existing exact Y lookup.
        // A newly eligible sample has no effect on the request budget.
        final proof = _proveTrackCandidates(item,
            fetchedTracks.where((sample) => _validRoot(item, sample.root)),
            proofAnchors, reused, unavailableTrackIds);
        preliminaryIncompleteTracks.addAll(proof.rejected.entries
            .where((entry) => entry.value == _incompleteCandidateVerification)
            .map((entry) => entry.key));
        return proof.pages;
      }
      for(final d in samples.whereType<SourceDetail>()){
        if(existing.any((x)=>x.root.id==d.root.id))continue;
        var best=<String>[];var evidence='';
        if(independentY){
          final overlap=_channelOverlap(d,pageVideoIds,item.name);
          final owners=ownerEvidence[d.root.id]??<String>{};
          final proof={...overlap,...owners};
          channelReports.add({'channel_id':d.root.id,'sample_videos':d.children.where((h)=>h.kind=='tracks').length,'exact_page_overlap_ids':overlap.toList(),'direct_owner_ids':owners.toList(),'distinct_evidence_ids':proof.length,'accepted':proof.length>=2});
          if(proof.length>=2){evidence='shared_channel_videos';best=proof.toList();}
        }
        for(final a in proofAnchors){
          if(evidence.isNotEmpty)break;
          if(a.root.platform==p.platform)continue;
          if(sameResource(a.root,d.root)){evidence='shared_youtube_resource';break;}
          final shared=_shared(a.sample,d);if(shared.length>best.length)best=shared;
          if(item.kind==MusicKind.artist){
            // A different Y channel needs actual shared video IDs from YM,
            // not just title matches with an uploader's reuploads.
            if(p.platform=='Y'){
              final ids=_artistPageVideos(a.sample,item.name).map((h)=>h.youtubeId).toSet();
              final overlap=_channelOverlap(d,ids,item.name);
              if(overlap.length>=2){evidence='shared_channel_videos';best=overlap.toList();break;}
            }else if(shared.length>=2){evidence='shared_catalog_works';break;}
          }else{
            if (_releaseMismatch(a.sample,d)==null) {evidence='shared_tracklist';break;}
          }
        }
        if(evidence.isEmpty){
          final reason=item.kind==MusicKind.album && proofAnchors.isNotEmpty
              ? _releaseMismatch(proofAnchors.first.sample,d) : null;
          reject(p.platform,d.root.url,reason??'insufficient_page_evidence',name:d.root.title);
          continue;
        }
        if(!found.any((x)=>x.root.id==d.root.id))found.add(ResolvedPage(d,evidence,sharedWorks:best));
      }
      if (found.length > 1 && (p.platform != 'Y' || item.kind != MusicKind.artist)) {
        final exact = found.where((page) => page.evidence == 'shared_youtube_resource' ||
            page.evidence == 'recording_isrc').toList();
        final uniqueExact = exact.length == 1 ? exact.single : null;
        for (final page in found.where((page) => !identical(page, uniqueExact))) {
          reject(p.platform, page.root.url, 'multiple_proven_candidates', name: page.root.title);
        }
        return uniqueExact == null ? [] : [uniqueExact];
      }
      return found;
    }
    final extra=await Future.wait(active.map(discover));cancellation?.check();
    final discovered=extra.expand((x)=>x).toList();
    final exactYouTube = pages.where((page) => page.root.platform == 'Y' &&
        page.evidence == 'shared_youtube_resource').firstOrNull;
    for(final page in discovered) {
      if (exactYouTube != null && conflictingRecordingCodes(exactYouTube.root, page.root)) {
        reject(page.root.platform, page.root.url, 'conflicting_isrc', name: page.root.title);
      } else if(discovered.any((peer)=>conflictingRecordingCodes(peer.root,page.root)) ||
          preliminaryIncompleteTracks.any((peer) => conflictingRecordingCodes(peer.root, page.root))) {
        reject(page.root.platform,page.root.url,'conflicting_candidate_isrcs',name:page.root.title);
      } else { pages.add(page); }
    }
    if (ym == null && item.kind != MusicKind.artist) {
      final discoveredYm = pages.where((page) => page.root.platform == 'YM').firstOrNull;
      if (discoveredYm != null) {
        // Withholding a provisional Y metadata match must not add a new Y
        // read. Final proof can still use an exact sibling already fetched.
        if (preliminaryIncompleteTracks.any((sample) => sample.root.platform == 'Y')) {
          exactTrackLookup = {'status':'not_scheduled','reason':'incomplete_y_verification'};
        } else {
          await addSharedYouTubePage(discoveredYm.root);
        }
      }
    }
    cancellation?.check();
    if (item.kind == MusicKind.track) {
      // Everything below operates on samples from the original request plan.
      // A metadata match can join the result, but cannot extend its proof.
      final preferred = item.links.keys.firstOrNull;
      final preferredUrl = item.links[preferred];
      final preferredUnavailable = unresolved[preferred]?.any((entry) =>
          entry['url'] == preferredUrl && entry['reason'] == 'page_unavailable') ?? false;
      final explicit = fetched.where((sample) =>
          (!verifyGroup && !preferredUnavailable) ||
          (verifyGroup && identical(sample, seed)) ||
          (reused.contains(sample) && !revalidate &&
              (item.source['validated_urls'] as List? ?? []).contains(sample.root.url))).toList();
      final preferredPage = explicit.where((sample) => sample.root.platform == preferred).firstOrNull;
      final compatibleExplicit = explicit.where((sample) => preferredPage == null ||
          !conflictingRecordingCodes(sample.root, preferredPage.root)).toList();
      final trusted = compatibleExplicit.where((sample) => identical(sample, preferredPage) ||
          compatibleExplicit.every((other) => !conflictingRecordingCodes(sample.root, other.root)));
      final fixed = <ResolvedPage>[];
      for (final sample in trusted) {
        final root = sample.root;
        final shared = root.platform == 'Y' && trusted.any((other) =>
            other.root.platform == 'YM' && sameResource(root, other.root));
        fixed.add(ResolvedPage(sample, shared ? 'shared_youtube_resource' : 'selected_page',
            sampleReused: reused.contains(sample)));
      }
      final useFallback = fixed.isEmpty && preferredUnavailable;
      if (useFallback) {
        final group = _survivingTrackGroup(fetched.where((sample) => !reused.contains(sample)).toList());
        for (final sample in group) {
          final peers = group.where((other) => _independentTrackPair(sample.root, other.root));
          fixed.add(ResolvedPage(sample, _trackEvidence(sample.root, peers.map((other) => other.root))!));
        }
      }
      final proofRoots = fixed.isNotEmpty ? fixed :
          anchors.where((page) => page.evidence == 'saved_reference').toList();
      final protectedPlatforms = fixed.map((page) => page.root.platform).toSet();
      bool anchoredCounterpart(SourceDetail sample) => proofRoots.any((anchor) =>
          anchor.root.platform == 'YM' && sameResource(anchor.root, sample.root));
      final candidates = <(String, String), SourceDetail>{
        for (final sample in [
          ...directTrackCounterparts.where(anchoredCounterpart),
          ...trackSamples,
          ...fetched,
        ])
          (sample.root.platform, sample.root.id): sample,
      }.values.where((sample) => !protectedPlatforms.contains(sample.root.platform)).toList();
      final first = _proveTrackCandidates(item, candidates, proofRoots, reused, unavailableTrackIds,
          requireConsensus: useFallback);
      // Only a unique, already accepted exact counterpart can provide new
      // proof. Its native resource was anchored before this round.
      final counterpart = fixed.isEmpty ? null :
          first.pages.where((page) => page.evidence == 'shared_youtube_resource').singleOrNull;
      final next = counterpart == null ? first : _proveTrackCandidates(
        item,
        candidates.where((sample) => sample.root.platform != counterpart.root.platform),
        [...proofRoots, counterpart],
        reused,
        unavailableTrackIds,
        requireConsensus: useFallback,
      );
      pages
        ..clear()
        ..addAll(fixed)
        ..addAll(next.pages);
      if (counterpart != null) pages.add(counterpart);

      final rejections = <SourceDetail, String>{
        ...first.rejected,
        ...next.rejected,
      };
      // A surviving metadata match can expose its exact sibling among the
      // samples already read, but neither sibling can now extend the proof.
      final accepted = [...pages];
      final unambiguous = [...candidates, ...directTrackCounterparts].toSet().where((sample) =>
          !accepted.any((page) => page.root.platform == sample.root.platform) &&
          !rejections.entries.any((entry) => entry.key.root.platform == sample.root.platform &&
              entry.value == 'multiple_proven_candidates') &&
          accepted.any((page) => page.root.platform != sample.root.platform &&
              sameResource(page.root, sample.root)));
      final sibling = unambiguous.singleOrNull;
      if (sibling != null) {
        if (accepted.any((page) => conflictingRecordingCodes(page.root, sibling.root))) {
          rejections[sibling] = 'conflicting_isrc';
        } else {
          pages.add(ResolvedPage(sibling, 'shared_youtube_resource', sampleReused: reused.contains(sibling)));
        }
      }
      final evaluated = {...fetched, ...trackSamples, ...directTrackCounterparts};
      final finalEvidence = [...proofRoots, ...pages];
      for (final sample in evaluated) {
        final root = sample.root;
        final entries = unresolved[root.platform];
        entries?.removeWhere((entry) => entry['url'] == root.url);
        if (entries?.isEmpty == true) unresolved.remove(root.platform);
        if (pages.any((page) => page.root.url == root.url)) continue;
        final reason = rejections[sample] ?? (pages.any((page) =>
            conflictingRecordingCodes(page.root, root)) ? 'conflicting_isrc' : null);
        reject(root.platform, root.url, reason ??
            (fixed.isEmpty && preferredUnavailable ? 'missing_seed' : 'insufficient_page_evidence'), name: root.title);
        final ambiguous = reason == 'multiple_proven_candidates' ||
            reason == _incompleteCandidateVerification;
        final plausible = ambiguous && finalEvidence.any((page) =>
            page.root.platform != root.platform &&
            (sameResource(page.root, root) || _trackMetadata(page.root, root)));
        if (!reused.contains(sample) &&
            !pages.any((page) => page.root.platform == root.platform) &&
            !finalEvidence.any((page) => conflictingRecordingCodes(page.root, root)) &&
            (plausible || ((reason == null || reason == 'insufficient_page_evidence') &&
                isManualTrackCandidate(sample, finalEvidence)))) {
          possibleSources.add(manualTrackCandidate(sample,
              reason ?? 'insufficient_page_evidence'));
        }
      }
      possibleSources.sort((a, b) {
        final provider = a.track.platform.compareTo(b.track.platform);
        return provider != 0 ? provider : a.track.id.compareTo(b.track.id);
      });
      final editionCounts = <String, int>{};
      final incompleteEditions = <String>{};
      for (final source in possibleSources.where((source) =>
          source.reason == 'multiple_proven_candidates' ||
          source.reason == _incompleteCandidateVerification)) {
        editionCounts.update(source.track.platform, (count) => count + 1, ifAbsent: () => 1);
        if (source.reason == _incompleteCandidateVerification) {
          incompleteEditions.add(source.track.platform);
        }
      }
      for (final entry in editionCounts.entries) {
        (reports[entry.key] ??= {})['edition_resolution'] = {
          'status': incompleteEditions.contains(entry.key)
              ? _incompleteCandidateVerification : 'insufficient_edition_evidence',
          'possible_sources':entry.value,
        };
      }
      if (active.any((provider) => provider.platform == 'Y')) {
        (reports['Y'] ??= {})['exact_youtube_lookup'] = exactTrackLookup ?? {
          'status':'not_scheduled',
          'reason': !resolveMissing ? 'missing_resolution_disabled'
              : skipIdentitySearchFor.contains('Y') ? 'provider_skipped'
              : incompleteEditions.contains('YM') ? 'incomplete_ym_verification'
              : editionCounts.containsKey('YM') ? 'ambiguous_ym'
              : 'no_accepted_ym_at_scheduling',
        };
      }
    }
    // The initial providers run concurrently. A separate YouTube channel can
    // establish a spelling that was unavailable when those searches began.
    // Retry only unresolved providers that have made a single spelling query.
    if (resolveMissing && item.kind == MusicKind.artist) {
      final alternates = <String, String>{
        for (final page in pages)
          if (page.evidence == 'shared_channel_videos' &&
              scriptCandidate(item.name, page.root.title))
            norm(page.root.title): page.root.title,
      };
      if (alternates.length == 1) {
        final alternate = alternates.values.single;
        final retries = active.where((provider) {
          if (provider.platform == 'Y' || provider is! IdentitySearchProvider ||
              pages.any((page) => page.root.platform == provider.platform)) {
            return false;
          }
          final queries = reports[provider.platform]?['identity_queries'] as List<Json>?;
          return queries?.length == 1 &&
              norm(queries!.single['query'] as String) != norm(alternate);
        });
        final recovered = await Future.wait(retries.map(
            (provider) => discover(provider, verifiedAlternate: alternate)));
        cancellation?.check();
        pages.addAll(recovered.expand((matches) => matches));
      }
    }
    // Prefer independent Y channel catalogs without losing the linked Topic page.
    int rank(ResolvedPage p)=>p.evidence=='shared_channel_videos'&&p.hasCatalog?0:p.evidence=='shared_youtube_resource'?2:1;
    pages.sort((a,b){final c=platforms.indexOf(a.root.platform).compareTo(platforms.indexOf(b.root.platform));return c!=0?c:rank(a).compareTo(rank(b));});
    for(final p in providers){final matched=pages.where((x)=>x.root.platform==p.platform).toList();reports[p.platform]={...?reports[p.platform],'status':p is! DetailProvider?'unsupported':matched.isNotEmpty?(matched.any((x)=>x.evidence!='shared_youtube_resource')?'resolved':'shared_resource'):unresolved.containsKey(p.platform)?'unresolved':!resolveMissing?'not_requested':anchors.isEmpty?'no_anchor':reports[p.platform]?['search_error']!=null?'error':'not_found','pages':matched.length,'attempts':attempts[p.platform]??[]};}
    return ResolvedIdentity(item,pages,reports,unresolved,watch.elapsedMilliseconds,
        possibleSources: possibleSources);
  }
}
