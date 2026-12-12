import 'dart:async';
import '../domain/model.dart';
import '../domain/matching.dart';
import '../infrastructure/providers/providers.dart';
import 'detail_engine.dart';
import 'identity.dart';
import '../infrastructure/cache/identity_cache.dart';
import 'catalog.dart';
import '../infrastructure/network/request_telemetry.dart';

enum IdentityResolutionMode { automatic, knownOnly, missingOnly, revalidate }
enum CachePolicy { reuse, bypass }

class UnifiedMusicSearch {
  final List<SearchProvider> providers;
  final Duration timeout,cacheTtl,identityCacheTtl;
  final IdentityCacheStore identityCacheStore;
  late final ArtistIdentityCache _artistIdentityCache=ArtistIdentityCache(identityCacheStore,identityCacheTtl);
  late final ResultCache<ProviderResult> _cache=ResultCache(cacheTtl);
  late final DetailEngine _details=DetailEngine(providers,timeout,_searchProvider,cacheTtl:cacheTtl);
  final _inflight=<String,Future<ProviderResult>>{};
  bool _closed=false;
  int _identityGeneration=0;
  UnifiedMusicSearch({List<SearchProvider>? providers,this.timeout=const Duration(seconds:25),this.cacheTtl=const Duration(minutes:5),this.identityCacheTtl=const Duration(hours:24),IdentityCacheStore? identityCacheStore}):identityCacheStore=identityCacheStore??MemoryIdentityCacheStore(),providers=providers??[YouTubeMusicProvider(),YouTubeProvider(),SpotifyProvider(),SoundCloudProvider()];
  Future<ProviderResult> _searchProvider(SearchProvider p,String query,int limit)async{
    if(_closed)throw StateError('Engine closed');final key='${p.platform}|$query|$limit';final cached=_cache.get(key);if(cached!=null)return cached;
    final f=_inflight[key]??=p.search(query,limit:limit).timeout(timeout);
    try{final r=await f;if(!_closed&&identical(_inflight[key],f)&&r.warnings.isEmpty)_cache.put(key,r);return r;}finally{if(identical(_inflight[key],f))_inflight.remove(key);}
  }
  /// Each event is a complete replacement snapshot, not a delta. Results can
  /// be re-ranked or grouped when a later catalog finishes.
  /// Cancellation suppresses stale results; already-started network IO may
  /// finish (third-party clients do not all expose abort handles).
  Stream<SearchSnapshot> searchStream(String query,{int limit=10,bool strictRecordings=false,bool includeCandidates=false,bool expandQuery=true,CancellationToken? cancellation})async*{
    query=query.trim();if(query.isEmpty)throw ArgumentError('Query is empty');if(limit<1||limit>50)throw ArgumentError('limit must be 1..50');if(_closed)throw StateError('Engine closed');cancellation?.check();
    final watch=Stopwatch()..start();final hits=<Hit>[];final status=<String,Json>{for(final p in providers)p.platform:{'status':'pending'}};final errors=<String,String>{};
    final controller=StreamController<(String,ProviderResult?,String?,Map<String, int>)>();
    Future<void> execute(SearchProvider p) async {
      final metrics = RequestTelemetry();
      try {
        final result = await metrics.measure(() => _searchProvider(p, query, limit));
        if (!controller.isClosed) controller.add((p.platform, result, null, metrics.toJson()));
      } catch (error) {
        if (!controller.isClosed) controller.add((p.platform, null, safeError(error), metrics.toJson()));
      }
    }
    unawaited(Future.wait(providers.map(execute)).whenComplete(()=>controller.close()));
    SearchSnapshot snapshot(String stage) {
      final results = mergeHits(hits, query, strictRecordings: strictRecordings,
          includeCandidates: includeCandidates, showDirectProfiles: true);
      describeRows(results,hits,query,search:true);
      for (final kind in ['albums','tracks']) {
        results[kind]=[for(final row in results[kind]!) {...row,'selection_origin':'search'}];
      }
      results['artists'] = results['artists']!.map((row) => {
        ...row,
        'profile_selection': 'search_group',
      }).toList();
      return SearchSnapshot(stage, query, watch.elapsedMilliseconds, results,
          {for (final entry in status.entries) entry.key: {...entry.value}}, {...errors});
    }
    await for(final (platform,result,error,metrics) in controller.stream){cancellation?.check();if(result!=null){hits.addAll(result.hits);status[platform]={'status':result.warnings.isEmpty?'ok':'partial','hits':result.hits.length,...metrics,if(result.warnings.isNotEmpty)'warnings':result.warnings};}else{status[platform]={'status':'error',...metrics};errors[platform]=error??'unknown error';}yield snapshot('provider');}
    // If the query is a Persian artist name and the initial results expose a
    // unique Latin spelling, run one bounded alias query only on providers
    // that did not return that artist. Never guess an identity from phonetics.
    cancellation?.check();
    if(expandQuery&&RegExp(r'[\u0600-\u06ff]').hasMatch(query)){
      final names=<String,String>{for(final h in hits.where((h)=>h.kind=='artists'&&!h.tentative&&scriptCandidate(query,h.title)))norm(h.title):h.title};
      if(names.length==1){final alt=names.values.single;final missing=providers.where((p)=>!hits.any((h)=>h.platform==p.platform&&h.kind=='artists'&&norm(h.title)==norm(alt))).toList();
        final more=await Future.wait<(SearchProvider,ProviderResult?,String?,Map<String,int>)>(missing.map((p)async{final metrics=RequestTelemetry();try{final r=await metrics.measure(()=>_searchProvider(p,alt,limit));return (p,r,null as String?,metrics.toJson());}catch(e){return (p,null as ProviderResult?,safeError(e),metrics.toJson());}}));cancellation?.check();
        for(final (p,r,error,metrics) in more){if(r!=null){hits.addAll(r.hits.where((h)=>h.kind=='artists'?norm(h.title)==norm(alt):credits(h.artists).contains(norm(alt))));status[p.platform]={...(status[p.platform]??{}),'expanded_query':alt,'expanded_hits':r.hits.length,'expansion_requests':metrics};}else{status[p.platform]={...(status[p.platform]??{}),'expansion_error':error,'expansion_requests':metrics};}}
        if(more.isNotEmpty)yield snapshot('expanded');
      }
    }
    cancellation?.check();yield snapshot('complete');
  }
  Future<SearchSnapshot> search(String query,{int limit=10,bool strictRecordings=false,bool includeCandidates=false,bool expandQuery=true,CancellationToken? cancellation})=>searchStream(query,limit:limit,strictRecordings:strictRecordings,includeCandidates:includeCandidates,expandQuery:expandQuery,cancellation:cancellation).last;
  late final IdentityResolver _identity=IdentityResolver(providers,timeout:timeout);
  late final CatalogFetcher _catalog=CatalogFetcher(providers,timeout:timeout);
  Future<ResolvedIdentity> resolveIdentity(MusicItem item,{Map<String,SourceDetail> knownSamples=const {},List<SourceDetail> referenceSamples=const [],IdentityResolutionMode mode=IdentityResolutionMode.automatic,CachePolicy cachePolicy=CachePolicy.reuse,bool resolveMissing=true,bool searchKnownProviders=true,Set<String> skipIdentitySearchFor=const {},Map<String, SourceDetail> knownAlbumDetails=const {},int searchLimit=10,bool refreshIdentity=false,CancellationToken? cancellation,FutureOr<void> Function(ResolvedIdentity)? onProgress})async{
    if(_closed)throw StateError('Engine closed');
    if(searchLimit<1||searchLimit>50||item.name.trim().isEmpty)throw ArgumentError('Invalid identity request');
    cancellation?.check();
    if (mode != IdentityResolutionMode.automatic) {
      resolveMissing = mode != IdentityResolutionMode.knownOnly;
      searchKnownProviders = mode == IdentityResolutionMode.revalidate;
    }
    refreshIdentity = refreshIdentity || cachePolicy == CachePolicy.bypass ||
        mode == IdentityResolutionMode.revalidate;
    final identityGeneration=_identityGeneration;
    final baseKey=_artistIdentityCache.key(item,providers,searchLimit,resolveMissing);
    final skipped = skipIdentitySearchFor.toList()..sort();
    final key = baseKey == null ? null : searchKnownProviders && skipped.isEmpty
        ? baseKey : '$baseKey:$searchKnownProviders:${skipped.join(",")}';
    if(key!=null&&!refreshIdentity){
      final cached=await _artistIdentityCache.lookup(key,item,providers);
      cancellation?.check();if(_closed)throw StateError('Engine closed');
      if(cached!=null)return cached;
    }
    final result=await _identity.resolve(item,referenceSamples:referenceSamples,knownSamples:mode==IdentityResolutionMode.revalidate?const {}:knownSamples,revalidate:mode==IdentityResolutionMode.revalidate,resolveMissing:resolveMissing,searchKnownProviders:searchKnownProviders,skipIdentitySearchFor:skipIdentitySearchFor,knownAlbumDetails:knownAlbumDetails,searchLimit:searchLimit,cancellation:cancellation,onProgress:onProgress);
    cancellation?.check();if(_closed)throw StateError('Engine closed');
    if(identityGeneration==_identityGeneration && result.contradictedUrls.isNotEmpty && result.pages.isNotEmpty){
      _identityGeneration++;
      await _artistIdentityCache.forgetContradictions(result.contradictedUrls,result.links.values.toSet());
    }else if(key!=null && identityGeneration==_identityGeneration)await _artistIdentityCache.remember(key,result,providers);
    cancellation?.check();return result;
  }
  /// Explicitly clear persisted artist identities; close() does not erase them.
  Future<void> clearIdentityCache(){_identityGeneration++;return identityCacheStore.clear();}
  Future<ResolvedCatalog> fetchResolvedCatalog(ResolvedIdentity identity,{Map<String,SourceDetail> freshSources=const {},DetailOptions options=const DetailOptions(),CancellationToken? cancellation,void Function(ResolvedCatalog)? onUpdate}){
    if(_closed)throw StateError('Engine closed');return _catalog.fetch(identity,freshSources:freshSources,options:options,cancellation:cancellation,onUpdate:onUpdate);
  }
  /// Present the already validated direct samples without making requests.
  Future<ResolvedCatalog> previewCatalog(ResolvedIdentity identity,
      {DetailOptions options = const DetailOptions(), CancellationToken? cancellation}) =>
      _catalog.fetch(identity, options: options, cancellation: cancellation, previewOnly: true);
  Future<ResolvedCatalog> fetchArtistCatalog(ResolvedIdentity identity,{DetailOptions options=const DetailOptions(),CancellationToken? cancellation,void Function(ResolvedCatalog)? onUpdate}){
    if(identity.selected.kind!=MusicKind.artist)throw ArgumentError('Expected artist identity');return fetchResolvedCatalog(identity,options:options,cancellation:cancellation,onUpdate:onUpdate);
  }
  Future<ResolvedCatalog> fetchAlbumTracks(ResolvedIdentity identity,{DetailOptions options=const DetailOptions(),CancellationToken? cancellation,void Function(ResolvedCatalog)? onUpdate}){
    if(identity.selected.kind!=MusicKind.album)throw ArgumentError('Expected album identity');return fetchResolvedCatalog(identity,options:options,cancellation:cancellation,onUpdate:onUpdate);
  }
  Future<ResolvedCatalog> fetchTrackDetails(ResolvedIdentity identity,{DetailOptions options=const DetailOptions(),CancellationToken? cancellation,void Function(ResolvedCatalog)? onUpdate}){
    if(identity.selected.kind!=MusicKind.track)throw ArgumentError('Expected track identity');return fetchResolvedCatalog(identity,options:options,cancellation:cancellation,onUpdate:onUpdate);
  }
  Future<ResolvedCatalog> loadMoreCatalog(ResolvedCatalog previous,{required DetailOptions options,CancellationToken? cancellation,void Function(ResolvedCatalog)? onUpdate}){
    if(_closed)throw StateError('Engine closed');return _catalog.fetch(previous.identity,options:options,cancellation:cancellation,onUpdate:onUpdate,previous:previous);
  }
  Stream<ResolvedCatalog> fetchCatalogStream(ResolvedIdentity identity,{DetailOptions options=const DetailOptions(),CancellationToken? cancellation}){
    final token=cancellation??CancellationToken();late StreamController<ResolvedCatalog> c;var disposed=false;
    Future<void> run()async{try{final result=await fetchResolvedCatalog(identity,options:options,cancellation:token,onUpdate:(s){if(!disposed&&!token.isCancelled)c.add(s);});if(!disposed&&!token.isCancelled)c.add(result);}catch(e,st){if(!disposed)c.addError(e,st);}finally{await c.close();}}
    c=StreamController<ResolvedCatalog>(onListen:(){unawaited(run());},onCancel:(){disposed=true;if(cancellation==null)token.cancel();});return c.stream;
  }
  // Legacy 0.4.x detail APIs remain available to compare results during migration.
  Future<MusicDetails> fetchDetails(MusicItem item,{DetailOptions options=const DetailOptions(),CancellationToken? cancellation,void Function(MusicDetails)? onUpdate}){if(_closed)throw StateError('Engine closed');return _details.fetch(item,options:options,cancellation:cancellation,onUpdate:onUpdate);}
  /// Detail snapshots are full replacements. `core` is emitted before any
  /// optional related-artist resolution, and `complete` is the final event.
  Stream<MusicDetails> fetchDetailsStream(MusicItem item,{DetailOptions options=const DetailOptions(),CancellationToken? cancellation}){
    final token=cancellation??CancellationToken();
    late StreamController<MusicDetails> controller;
    var disposed=false;
    Future<void> run()async{
      try{
        final result=await fetchDetails(item,options:options,cancellation:token,onUpdate:(s){if(!disposed&&!token.isCancelled)controller.add(s);});
        if(!disposed&&!token.isCancelled)controller.add(result);
      }catch(e,st){if(!disposed)controller.addError(e,st);}
      finally{await controller.close();}
    }
    controller=StreamController<MusicDetails>(onListen:(){unawaited(run());},onCancel:(){disposed=true;if(cancellation==null)token.cancel();});
    return controller.stream;
  }
  /// SoundCloud resumes its in-memory page cursor; other providers re-fetch a
  /// larger bounded prefix. Old results survive
  /// partial errors; a different root ID is never silently unioned.
  Future<MusicDetails> loadMoreArtist(MusicDetails previous,{required DetailOptions options,CancellationToken? cancellation,void Function(MusicDetails)? onUpdate}){
    if(_closed)throw StateError('Engine closed');
    if(previous.item.kind!=MusicKind.artist||previous.stage!='complete')throw ArgumentError('Expected completed artist detail');
    options.validate();final old=previous.options;
    if(options.albumLimit<old.albumLimit||options.trackLimit<old.trackLimit||options.expandAlbums<old.expandAlbums||
      (options.albumLimit==old.albumLimit&&options.trackLimit==old.trackLimit&&options.expandAlbums==old.expandAlbums))throw ArgumentError('Increase at least one catalog limit without decreasing others');
    return _details.fetch(previous.item,options:options,cancellation:cancellation,onUpdate:onUpdate,previous:previous);
  }
  Future<MusicDetails> fetchArtist(MusicItem item,{DetailOptions options=const DetailOptions(),CancellationToken? cancellation,void Function(MusicDetails)? onUpdate})=>_fetchKind(MusicKind.artist,item,options,cancellation,onUpdate);
  Future<MusicDetails> fetchAlbum(MusicItem item,{DetailOptions options=const DetailOptions(),CancellationToken? cancellation,void Function(MusicDetails)? onUpdate})=>_fetchKind(MusicKind.album,item,options,cancellation,onUpdate);
  Future<MusicDetails> fetchTrack(MusicItem item,{DetailOptions options=const DetailOptions(),CancellationToken? cancellation,void Function(MusicDetails)? onUpdate})=>_fetchKind(MusicKind.track,item,options,cancellation,onUpdate);
  Future<MusicDetails> _fetchKind(MusicKind kind,MusicItem item,DetailOptions options,CancellationToken? token,void Function(MusicDetails)? update){if(item.kind!=kind)throw ArgumentError('Expected ${kind.name}');return fetchDetails(item,options:options,cancellation:token,onUpdate:update);}
  /// Carry only completed, unexpired provider responses across a policy change.
  void reuseSearchResults(UnifiedMusicSearch previous)=>_cache.copyFresh(previous._cache);
  void setSearchCacheLimit(int entries)=>_cache.resize(entries);
  int get searchCacheEntries => _cache.length;
  void invalidateSearch({String? provider, Set<String>? entityUrls, String? query, bool expiredOnly = false}) {
    bool applies(String key) => provider == null || key.startsWith('$provider|');
    _cache.discard((key, result) => applies(key) && (entityUrls == null ||
        result.hits.any((h) => entityUrls.contains(h.url)) || key.contains('|${query ?? ''}|')),
        expiredOnly: expiredOnly);
    if (!expiredOnly) _inflight.removeWhere((key, _) => applies(key));
  }
  void clearCache(){invalidateSearch();_details.cache.clear();}
  void close(){if(_closed)return;_closed=true;clearCache();for(final p in providers)p.close();}
}

/// UI helper: debounce and latest-query-wins, without Flutter dependencies.
/// Closing it does not close the shared engine.
class SearchSession {
  final UnifiedMusicSearch engine;
  final Duration debounce;
  final _events=StreamController<SearchSnapshot>.broadcast();
  Timer? _timer;CancellationToken? _token;bool _closed=false;
  SearchSession(this.engine,{this.debounce=const Duration(milliseconds:350)});
  Stream<SearchSnapshot> get stream=>_events.stream;
  void submit(String query,{int limit=10}){
    if(_closed)throw StateError('Session closed');_timer?.cancel();_token?.cancel();if(query.trim().isEmpty)return;
    final token=CancellationToken();_token=token;_timer=Timer(debounce,()async{try{await for(final s in engine.searchStream(query,limit:limit,cancellation:token)){if(!_closed&&!token.isCancelled)_events.add(s);}}catch(e,st){if(!_closed&&!token.isCancelled)_events.addError(e,st);}});
  }
  void cancel(){_timer?.cancel();_token?.cancel();}
  Future<void> close()async{if(_closed)return;_closed=true;cancel();await _events.close();}
}
