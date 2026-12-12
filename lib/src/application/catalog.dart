import '../domain/artwork.dart';
import 'dart:async';
import 'identity.dart';
import '../domain/matching.dart';
import '../infrastructure/network/request_telemetry.dart';
import '../domain/model.dart';
import '../infrastructure/providers/providers.dart' show safeError;
import '../infrastructure/providers/youtube_page.dart' show hasVideoMetadata;

/// Full replacement snapshot. Keys include platform AND ID, so an official
/// channel and a Topic channel never overwrite one another.
class ResolvedCatalog {
  final ResolvedIdentity identity;
  final Map<String,SourceDetail> sources;
  final Map<String,Json> providers;
  final Map<String,List<Json>> results;
  final DetailOptions options;
  final int elapsedMs;
  final String stage;
  final int mergeElapsedUs;
  final int? firstUsefulMs;
  ResolvedCatalog(this.identity,this.sources,this.providers,this.results,this.options,this.elapsedMs,this.stage,
      {this.mergeElapsedUs = 0, this.firstUsefulMs});
  MusicItem get item {
    final selected = identity.item;
    final roots = sources.values.map((source) => source.root).toList();
    final source = Map<String, dynamic>.from(selected.source);
    final artwork = Map<String, dynamic>.from(source['artwork'] as Map? ?? {});
    final types = Map<String, dynamic>.from(source['raw_release_types'] as Map? ?? {});
    for (final root in roots) {
      if (root.artwork.isNotEmpty) {
        artwork[root.platform] = mergeArtwork([
          ...artworkList(artwork[root.platform]),
          ...observedArtwork(root),
        ]);
      }
      if (root.rawReleaseType.isNotEmpty) types[root.platform] = root.rawReleaseType;
    }
    final type = selected.releaseType == ReleaseType.unknown
        ? roots.map((root) => root.releaseType).firstWhere(
            (type) => type != ReleaseType.unknown, orElse: () => ReleaseType.unknown)
        : selected.releaseType;
    if (artwork.isNotEmpty) source['artwork'] = artwork;
    if (types.isNotEmpty) source['raw_release_types'] = types;
    if (selected.kind != MusicKind.artist) source['release_type'] = type.name;
    return MusicItem(kind: selected.kind, name: selected.name, artists: selected.artists,
        links: selected.links, matchStatus: selected.matchStatus, source: source);
  }
  List<MusicItem> items(MusicKind kind)=>(results[kind.plural]??[]).map((r)=>MusicItem.fromRow(kind,r)).toList();
  List<MusicItem> get artists=>items(MusicKind.artist);
  List<MusicItem> get albums=>items(MusicKind.album);
  List<MusicItem> get tracks=>items(MusicKind.track);
  Json toJson()=>{'stage':stage,'elapsed_ms':elapsedMs,'merge_elapsed_us':mergeElapsedUs,'first_useful_ms':firstUsefulMs,'identity_elapsed_ms':identity.elapsedMs,'identity_cache_hit':identity.cacheHit,'item':item.toJson(),'identity':identity.toJson(),'catalog_limits':{'albums':options.albumLimit,'tracks':options.trackLimit,'expand_albums':options.expandAlbums,'youtube_metadata_budget':options.youtubeMetadataBudget},...results,'providers':providers,'sources':{for(final e in sources.entries)e.key:e.value.toJson()}};
}

/// No search method is called here. Only exact pages accepted by the identity
/// resolver may be fetched. Incremental adapters receive their own prior page.
class CatalogFetcher {
  final List<SearchProvider> providers;
  final Duration timeout;
  CatalogFetcher(this.providers,{this.timeout=const Duration(seconds:25)});
  String _key(Hit h)=>'${h.platform}:${h.id}';
  SourceDetail _retain(SourceDetail old,SourceDetail fresh){
    if(old.root.id!=fresh.root.id||old.root.platform!=fresh.root.platform)throw StateError('Catalog page changed identity');
    final children=<String,Hit>{for(final h in old.children)'${h.kind}:${h.id}':h};
    for(final h in fresh.children){final k='${h.kind}:${h.id}';final prior=children[k];children[k]=prior==null?h:(h.platform=='Y'&&h.kind=='tracks'&&hasVideoMetadata(prior)!=hasVideoMetadata(h))?(hasVideoMetadata(h)?h:prior):retainHit(prior,h);}
    final meta=<String,dynamic>{...old.metadata,...fresh.metadata};
    final before=old.metadata['catalog'],after=fresh.metadata['catalog'];
    if(before is Map&&after is Map&&after.containsKey('expanded_release_ids')){
      final ids=<String>{...List<String>.from(before['expanded_release_ids'] as List? ?? []),...List<String>.from(after['expanded_release_ids'] as List? ?? [])};
      meta['catalog']={...after,'expanded_release_ids':ids.toList(),'expanded_releases':ids.length,if(after['releases_found'] is int)'unexpanded_releases':((after['releases_found'] as int)-ids.length).clamp(0,99999)};
    }
    final retained = fresh.root.kind == 'albums'
        ? _retainAlbumSlots(old, fresh, children)
        : children.values.toList();
    return SourceDetail(retainHit(old.root,fresh.root),children:retained,metadata:meta,warnings:fresh.warnings,catalogState:{...old.catalogState,...fresh.catalogState});
  }
  List<Hit> _retainAlbumSlots(SourceDetail old, SourceDetail fresh, Map<String, Hit> hits) {
    final before = old.children.where((hit) => hit.kind == 'tracks').toList();
    final after = fresh.children.where((hit) => hit.kind == 'tracks').toList();
    final (ordered, other) = after.length >= before.length ? (after, before) : (before, after);
    final remaining = <String, int>{};
    final out = <Hit>[];
    for (final slot in ordered) {
      remaining.update(slot.id, (count) => count + 1, ifAbsent: () => 1);
      out.add(hits['tracks:${slot.id}']!);
    }
    for (final slot in other) {
      final count = remaining[slot.id] ?? 0;
      if (count > 0) {
        remaining[slot.id] = count - 1;
      } else {
        out.add(hits['tracks:${slot.id}']!);
      }
    }
    out.addAll(hits.values.where((hit) => hit.kind != 'tracks'));
    return out;
  }
  SourceDetail _limitAlbumSample(SourceDetail sample, int limit) {
    if (sample.children.where((hit) => hit.kind == 'tracks').length <= limit) return sample;
    var slots = 0;
    return SourceDetail(sample.root, children: [
      for (final row in sample.children)
        if (row.kind != 'tracks' || ++slots <= limit) row,
    ], metadata: sample.metadata, warnings: {...sample.warnings, 'tracks': 'Track limit reached'});
  }
  Future<ResolvedCatalog> fetch(ResolvedIdentity identity,{Map<String,SourceDetail> freshSources=const {},DetailOptions options=const DetailOptions(),CancellationToken? cancellation,void Function(ResolvedCatalog)? onUpdate,ResolvedCatalog? previous,bool previewOnly=false})async{
    options.validate();cancellation?.check();
    if(previous!=null){if(!identical(previous.identity,identity)||previous.stage!='complete')throw ArgumentError('Expected completed catalog for this identity');final old=previous.options;if(options.albumLimit<old.albumLimit||options.trackLimit<old.trackLimit||options.expandAlbums<old.expandAlbums)throw ArgumentError('Catalog limits cannot decrease');}
    final watch=Stopwatch()..start();final sources=<String,SourceDetail>{...?previous?.sources};final reports=<String,Json>{for(final p in identity.pages)_key(p.root):{'status':previewOnly&&p.root.kind=='tracks'?'ok':'pending'}};
    final kind=identity.selected.kind;
    var mergeElapsedUs = 0;
    int? firstUsefulMs;
    ResolvedCatalog snapshot(String stage){
      final mergeTimer = Stopwatch()..start();
      final ordered=identity.pages.map((p)=>sources[_key(p.root)]).whereType<SourceDetail>().toList();
      List<Hit> tracklist(SourceDetail source) =>
          source.children.where((hit) => hit.kind == 'tracks').toList();
      final releaseAnchors = kind == MusicKind.album
          ? ordered.where((source) => source.warnings.isEmpty).toList()
          : const <SourceDetail>[];
      final alignedTracks = <String, Hit>{};
      for (final source in releaseAnchors) {
        final original = tracklist(source);
        for (final anchor in releaseAnchors) {
          if (identical(anchor, source)) continue;
          final aligned = alignReleaseCredits(tracklist(anchor), original);
          if (identical(aligned, original)) continue;
          for (final hit in aligned) {
            alignedTracks[_key(hit)] = hit;
          }
          break;
        }
      }
      final hits=ordered.expand((s)=>s.children.map((h){
        // Normalize the publishing label only in the matching view of a
        // corroborated VEVO channel. Keep source metadata and all URLs intact.
        final verifiedLabel=kind==MusicKind.artist&&s.root.platform=='Y'&&matchesVevoLabel(s.root.title,identity.selected.name)&&identity.pages.any((p)=>p.root.id==s.root.id&&p.root.platform=='Y'&&p.evidence=='shared_channel_videos'&&p.sharedWorks.length>=2);
        if(kind==MusicKind.album&&h.kind=='tracks')return alignedTracks[_key(h)]??h;
        if(!verifiedLabel||h.platform!='Y'||h.kind!='tracks'||h.channelId!=s.root.id)return h;
        final names=h.artists.map((n)=>matchesVevoLabel(n,identity.selected.name)?identity.selected.name:n).toList();
        return h.copyWith(artists:names,title:cleanTrackTitle(h.title,[...h.artists,...names]));
      })).toList();
      final ymIds=hits.where((h)=>h.platform=='YM'&&h.kind=='tracks').map((h)=>h.youtubeId).where((id)=>id.isNotEmpty).toSet();
      final usableHits=hits.where((h)=>h.platform!='Y'||h.kind!='tracks'||hasVideoMetadata(h)||ymIds.contains(h.id));
      final input=[...usableHits,...ordered.map((s)=>s.root).where((h)=>h.kind=='artists')];
      final merged=mergeHits(input,identity.selected.name,requireArtistEvidence:true,includeCandidates:kind==MusicKind.album);
      describeRows(merged,input,identity.selected.name);
      mergeElapsedUs += mergeTimer.elapsedMicroseconds;
      if (kind == MusicKind.artist) {
        merged['artists'] = [];
        // The first catalog uses release dates and native track order. Later
        // pages are reconciled against the application's existing row slots.
        String date(Json r) => (r['source_rows'] as Map).values
            .map((s) => (s['release_date'] ?? s['year'] ?? '').toString())
            .firstWhere((v) => RegExp(r'^\d{4}').hasMatch(v), orElse: () => '');
        final albums = merged['albums']!;
        final position = {for (final (i, r) in albums.indexed) r: i};
        albums.sort((a, b) {
          final d = date(b).compareTo(date(a));
          return d != 0 ? d : position[a]!.compareTo(position[b]!);
        });
        final tracks = merged['tracks']!;
        final native = {for (final (i, h) in usableHits.indexed) h.url: i};
        int rank(Json r) => (r['links'] as Map).values
            .map((u) => native[u] ?? native.length)
            .fold(native.length, (a, b) => a < b ? a : b);
        tracks.sort((a, b) => rank(a).compareTo(rank(b)));
      }
      if (kind == MusicKind.track || kind == MusicKind.album) {
        final credited = credits([
          ...identity.selected.artists,
          ...ordered.expand((s) => s.root.artists),
        ]);
        final guests = {for (final s in ordered) ...featuredCredits(s.root)};
        final names = [...credited, ...guests];
        merged['artists'] = merged['artists']!
            .where((r) => names.contains(norm(r['name'] as String)))
            .toList();
        for (final r in merged['artists']!) {
          r['credit_role'] = guests.contains(norm(r['name'] as String))
              ? 'featured'
              : 'primary';
        }
        merged['artists']!.sort((a, b) {
          final byRole =
              (a['credit_role'] == 'featured' ? 1 : 0) -
              (b['credit_role'] == 'featured' ? 1 : 0);
          return byRole != 0
              ? byRole
              : names
                    .indexOf(norm(a['name']))
                    .compareTo(names.indexOf(norm(b['name'])));
        });
      }
      if(kind==MusicKind.album){
        final base = [...releaseAnchors, ...ordered].map(tracklist)
            .firstWhere((tracks) => tracks.isNotEmpty, orElse: () => []);
        final separate = releaseAnchors.any((source) => tracklist(source).isNotEmpty);
        final rows = merged['tracks']!;
        final byUrl = <String, int>{};
        for (final (index, row) in rows.indexed) {
          final links = row['links'] as Map;
          final alternatives = row['alternatives'] as Map? ?? {};
          for (final url in links.values) {
            byUrl.putIfAbsent(url as String, () => index);
          }
          for (final urls in alternatives.values) {
            for (final url in urls as List) {
              byUrl.putIfAbsent(url as String, () => index);
            }
          }
        }
        final orderedRows = <Json>[];
        final referenced = <int>{};
        for (final track in base) {
          final index = byUrl[track.url];
          if (index == null) continue;
          orderedRows.add(rows[index]);
          referenced.add(index);
        }
        final unmatched = [
          for (final (index, row) in rows.indexed)
            if (!referenced.contains(index)) row,
        ];
        if (separate && unmatched.isNotEmpty) {
          merged['alternate_tracks'] = unmatched;
        } else {
          orderedRows.addAll(unmatched);
        }
        merged['tracks'] = orderedRows;
      }
      // Mark derived shared-ID links separately from actual returned pages.
      final directUrls=hits.where((h)=>h.platform!='Y'||h.kind!='tracks'||hasVideoMetadata(h)).map((h)=>h.url).toSet();
      final idOnlyUrls=hits.where((h)=>h.platform=='Y'&&h.kind=='tracks'&&!hasVideoMetadata(h)).map((h)=>h.url).toSet();
      for(final k in kinds){merged[k]=merged[k]!.map((row){
        final links=Map<String,String>.from(row['links'] as Map? ?? {});
        return <String,dynamic>{...row,'link_provenance':{for(final entry in links.entries)entry.key:directUrls.contains(entry.value)?'direct_page':idOnlyUrls.contains(entry.value)?'direct_id_only':entry.key=='Y'?'shared_id_alias':'derived_reference'}};
      }).toList();}
      final status=<String,Json>{};
      for(final platform in platforms){final pages=identity.pages.where((p)=>p.root.platform==platform).toList();final rows=pages.map((p)=>reports[_key(p.root)]!).toList();final allDone=rows.every((r)=>r['status']!='pending');final anyData=pages.any((p)=>sources.containsKey(_key(p.root)));
        final direct=pages.expand((p)=>sources[_key(p.root)]?.children??const <Hit>[]).map((h)=>'${h.kind}:${h.id}').toSet().length;
        status[platform]={'status':pages.isEmpty?(identity.providers[platform]?['status']??'not_requested'):!allDone?'pending':!anyData?'error':rows.every((r)=>r['status']=='ok')?'ok':'partial','direct_hits':direct,'pages':{for(final p in pages)p.root.id:reports[_key(p.root)]}};
        if(platform=='Y'){final raw=pages.expand((p)=>sources[_key(p.root)]?.children??const <Hit>[]).where((h)=>h.kind=='tracks');status[platform]!['usable_video_metadata']=raw.where(hasVideoMetadata).map((h)=>h.id).toSet().length;status[platform]!['incomplete_video_metadata']=raw.where((h)=>!hasVideoMetadata(h)).map((h)=>h.id).toSet().length;final ym=ordered.where((s)=>s.root.platform=='YM').expand((s)=>s.children).toList();status[platform]!['alias_hits']=aliases(ym).where((h)=>h.platform=='Y').map((h)=>'${h.kind}:${h.id}').toSet().length;}
      }
      if (merged.values.any((rows) => rows.isNotEmpty)) {
        firstUsefulMs ??= watch.elapsedMilliseconds;
      }
      return ResolvedCatalog(identity,{...sources},status,merged,options,
          watch.elapsedMilliseconds,stage,
          mergeElapsedUs: mergeElapsedUs, firstUsefulMs: firstUsefulMs);
    }
    void emit(String stage){if(cancellation?.isCancelled!=true)onUpdate?.call(snapshot(stage));}
    // A validated sample is already usable while a full catalog is loading.
    for(final p in identity.pages){sources.putIfAbsent(_key(p.root),()=>kind==MusicKind.album?_limitAlbumSample(p.sample,options.trackLimit):p.sample);}
    if (previewOnly) return snapshot('identity');
    emit('identity');
    Future<void> fetchPage(ResolvedPage page)async{
      final metrics=RequestTelemetry();
      final root=page.root,key=_key(root),timer=Stopwatch()..start();final adapter=providers.whereType<DetailProvider>().where((p)=>p.platform==root.platform).firstOrNull;
      if(adapter==null){reports[key]={'status':'unsupported'};return;}
      try{
        final seed=MusicItem(kind:kind,name:root.title,artists:root.artists,links:{root.platform:root.url});
        final old=previous?.sources[key];
        // Track metadata was already fetched during identity validation. For
        // artist catalogs the sample also carries actual SoundCloud cursors.
        final sampleTracks=page.sample.children.where((h)=>h.kind=='tracks').length;
        // An empty independently proven channel sample is not a catalog.
        // Retry the exact accepted page, even if Identity enumeration failed.
        // An empty shared-ID alias may skip redundant fetches, including Load More.
        final canReuse=kind==MusicKind.track||(kind==MusicKind.album&&page.sample.warnings.isEmpty&&sampleTracks>0&&(page.sampleReused||(sampleTracks<30&&options.trackLimit>=sampleTracks)))||(kind==MusicKind.artist&&root.platform=='Y'&&page.evidence=='shared_youtube_resource'&&(identity.cacheHit?page.cachedSampleHasCatalog==false:!page.hasCatalog));
        SourceDetail fetched;
        final fresh=freshSources[root.url];
        final useFresh=fresh!=null && fresh.root.id==root.id && fresh.root.kind==kind.plural &&
            fresh.root.platform==root.platform;
        if(useFresh){fetched=fresh;}
        else if(canReuse){fetched=kind==MusicKind.album?_limitAlbumSample(page.sample,options.trackLimit):page.sample;}
        else if((kind==MusicKind.artist || (old??page.sample).catalogState.containsKey('playlist_slots'))&&adapter is IncrementalDetailProvider){fetched=await metrics.measure(() => adapter.extendDetail(seed,root.url,options,old??page.sample)).timeout(timeout);}
        else{fetched=await metrics.measure(() => adapter.fetchDetail(seed,root.url,options)).timeout(timeout);}
        cancellation?.check();
        if(fetched.root.id!=root.id||fetched.root.platform!=root.platform||fetched.root.kind!=root.kind)throw StateError('Catalog page identity changed');
        if(old!=null){fetched=_retain(old,fetched);}else if(kind==MusicKind.artist&&options.trackLimit>=30&&options.albumLimit>=20){fetched=_retain(page.sample,fetched);}
        sources[key]=fetched;
        final count=fetched.children.where((h)=>h.kind!='artists').length;
        reports[key]={'status':fetched.warnings.isEmpty&&(kind==MusicKind.track||count>0)?'ok':'partial','hits':fetched.children.length,'reused_sample':canReuse,'reused_catalog':useFresh,'elapsed_ms':timer.elapsedMilliseconds,...metrics.toJson(),'warnings':fetched.warnings};
      }on SearchCancelled{rethrow;}catch(e){reports[key]={'status':'partial','error':safeError(e),'retained_sample':sources[key]?.children.length??0,'elapsed_ms':timer.elapsedMilliseconds,...metrics.toJson()};}
      emit('provider');
    }
    await Future.wait(identity.pages.map(fetchPage));cancellation?.check();return snapshot('complete');
  }
}
