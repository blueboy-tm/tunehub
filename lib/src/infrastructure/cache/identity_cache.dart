import 'dart:convert';
import '../../application/identity.dart';
import '../../domain/model.dart';

/// Local, application-owned storage. Values contain public artist identity
/// references, not session credentials, raw catalogs or continuation tokens.
abstract interface class IdentityCacheStore {
  Future<Json?> read(String key);
  Future<void> write(String key, Json value);
  Future<void> clear();
}

/// Native stores support an atomic, ordered mutation alongside normal writes.
abstract interface class ManagedCacheStore implements IdentityCacheStore {
  Future<Map<String, Json>> entries();
  Future<void> edit(void Function(Map<String, Json>) change);
}

class MemoryIdentityCacheStore implements ManagedCacheStore {
  final int maxEntries;
  final _entries=<String,Json>{};
  MemoryIdentityCacheStore({this.maxEntries=128}) {
    if(maxEntries<1)throw ArgumentError.value(maxEntries,'maxEntries');
  }
  @override Future<Map<String, Json>> entries() async =>
      {for (final e in _entries.entries) e.key: Json.from(e.value)};
  @override Future<void> edit(void Function(Map<String, Json>) change) async {
    final copy = _copy();
    change(copy);
    while(copy.length>maxEntries) {copy.remove(copy.keys.first);}
    _entries..clear()..addAll(copy);
  }
  Map<String, Json> _copy() => {
    for (final e in _entries.entries) e.key: Json.from(e.value),
  };
  @override Future<Json?> read(String key)async {
    final row=_entries.remove(key);
    if(row!=null)_entries[key]=row;
    return row;
  }
  @override Future<void> write(String key,Json value)async {
    _entries.remove(key);_entries[key]=value;
    while(_entries.length>maxEntries)_entries.remove(_entries.keys.first);
  }
  @override Future<void> clear()async=>_entries.clear();
}

/// Conservative artist identity cache. A different set of selected IDs is
/// deliberately a different key; a matching display name is never enough.
class ArtistIdentityCache {
  final IdentityCacheStore store;
  final Duration ttl;
  ArtistIdentityCache(this.store,this.ttl);
  String? key(MusicItem item,List<SearchProvider> providers,int searchLimit,bool resolveMissing){
    if(ttl<=Duration.zero||item.kind!=MusicKind.artist||!resolveMissing||item.links.isEmpty)return null;
    final urls=item.links.entries.toList()..sort((a,b)=>a.key.compareTo(b.key));
    final active=providers.whereType<DetailProvider>().map((p)=>p.platform).toSet().toList()..sort();
    if(active.isEmpty||!urls.any((e)=>active.contains(e.key)&&e.value.isNotEmpty))return null;
    return jsonEncode([1,item.kind.name,item.name.trim(),item.artists,[for(final e in urls)[e.key,e.value]],active,searchLimit,if(item.source['profile_selection']=='search_group')...['search_group',item.links.keys.first]]);
  }
  bool _complete(ResolvedIdentity value,List<SearchProvider> providers){
    final active=providers.whereType<DetailProvider>().map((p)=>p.platform).toSet();
    if(active.isEmpty||value.pages.isEmpty)return false;
    if(!active.every((p)=>value.pages.any((x)=>x.root.platform==p)))return false;
    // A Topic alias alone must not suppress independent channel discovery.
    if(active.contains('Y')&&!value.pages.any((p)=>p.root.platform=='Y'&&p.evidence!='shared_youtube_resource'))return false;
    return true;
  }
  Json _root(Hit h)=>{'kind':h.kind,'platform':h.platform,'id':h.id,'title':h.title,...h.presentationMetadata,'url':h.url,'artists':h.artists,'rank':h.rank,'youtube_id':h.youtubeId,'isrc':h.isrc,'year':h.year,'tentative':h.tentative,'profile_id':h.profileId,'profile_name':h.profileName,'profile_url':h.profileUrl,'raw_title':h.rawTitle,'video_type':h.videoType,'channel_id':h.channelId,'artist_ids':h.artistIds,if(h.durationMs!=null)'duration_ms':h.durationMs};
  Future<ResolvedIdentity?> lookup(String key,MusicItem item,List<SearchProvider> providers)async{
    final watch=Stopwatch()..start();
    try{
      final raw=await store.read(key);
      if(raw==null||raw['schema']!=1||raw['key']!=key)return null;
      final age=DateTime.now().millisecondsSinceEpoch-(raw['saved_ms'] as int);
      if(age<0||age>=ttl.inMilliseconds)return null;
      final active=providers.whereType<DetailProvider>().map((p)=>p.platform).toSet();
      final pages=<ResolvedPage>[];
      final seen=<String>{};
      for(final value in raw['pages'] as List){
        final row=Map<String,dynamic>.from(value as Map);
        final h=Hit.fromJson(Map<String,dynamic>.from(row['root'] as Map));
        final uri=Uri.tryParse(h.url);
        if(h.kind!='artists'||!active.contains(h.platform)||h.id.isEmpty||h.title.isEmpty||uri==null||uri.scheme!='https'||!seen.add('${h.platform}:${h.id}'))return null;
        // Persist only previously resolved roots. A new catalog fetch starts
        // directly from these URLs; no old track rows or cursors are restored.
        pages.add(ResolvedPage(SourceDetail(h),row['evidence'] as String,sharedWorks:List<String>.from(row['shared_works'] as List),cachedSampleHasCatalog:row['sample_has_catalog'] as bool?));
      }
      final result=ResolvedIdentity(item,pages,{for(final p in active)p:{'status':'resolved','pages':pages.where((x)=>x.root.platform==p).length,'cache_hit':true}}, {},watch.elapsedMilliseconds,cacheHit:true,cacheAgeMs:age);
      return _complete(result,providers)?result:null;
    }catch(_){return null;}
  }
  Future<void> forgetContradictions(
    Set<String> contradicted,
    Set<String> validated,
  ) async {
    final cache = store;
    if (cache is! ManagedCacheStore || validated.isEmpty) return;
    await cache.edit((entries) {
      entries.removeWhere((_, row) {
        final urls = (row['pages'] as List? ?? []).whereType<Map>().map(
          (p) => p['root']?['url'],
        );
        return urls.any(contradicted.contains) && urls.any(validated.contains);
      });
    });
  }
  Future<void> remember(String key,ResolvedIdentity value,List<SearchProvider> providers)async{
    if(!_complete(value,providers))return;
    try{
      await store.write(key,{'schema':1,'key':key,'saved_ms':DateTime.now().millisecondsSinceEpoch,'pages':[for(final p in value.pages){'root':_root(p.root),'evidence':p.evidence,'shared_works':p.sharedWorks,'sample_has_catalog':p.hasCatalog}]});
    }catch(_){/* Cache failures must not turn a successful identity into an error. */}
  }
}
