import 'dart:async';
import '../domain/model.dart';
import '../domain/matching.dart';
import '../infrastructure/providers/providers.dart';

class _Timed<T>{final DateTime at=DateTime.now();final T value;_Timed(this.value);}
/// Bounded, in-memory cache. Errors/partial data are not cached as complete.
class ResultCache<T>{final Duration ttl;int maxEntries;final _values=<String,_Timed<T>>{};ResultCache(this.ttl,{this.maxEntries=128});
  T? get(String key){final entry=_values.remove(key);if(entry==null||DateTime.now().difference(entry.at)>=ttl)return null;_values[key]=entry;return entry.value;}
  void put(String key,T value){if(ttl<=Duration.zero||maxEntries<=0)return;_values.remove(key);_values[key]=_Timed(value);while(_values.length>maxEntries){_values.remove(_values.keys.first);}}
  void copyFresh(ResultCache<T> previous) {
    final now=DateTime.now();
    for(final entry in previous._values.entries) {
      if(now.difference(entry.value.at)<ttl) _values[entry.key]=entry.value;
    }
    resize(maxEntries);
  }
  int generation=0;
  int get length => _values.length;
  void resize(int limit) {
    if (limit < 1) throw ArgumentError.value(limit,'limit');
    maxEntries=limit;
    while (_values.length>maxEntries) { _values.remove(_values.keys.first); }
  }
  void discard(bool Function(String key, T value) matches, {bool expiredOnly = false}) {
    final now = DateTime.now();
    _values.removeWhere((key, row) =>
        (!expiredOnly || now.difference(row.at) >= ttl) && matches(key, row.value));
  }
  void clear(){generation++;_values.clear();}
}

/// ID-first detail fetching. A missing provider is searched separately and
/// its candidate is accepted only after comparing fetched metadata/catalogs.
class DetailEngine {
  final List<SearchProvider> providers;
  final Duration timeout;
  final ResultCache<SourceDetail> cache;
  final Future<ProviderResult> Function(SearchProvider,String,int) searchProvider;
  DetailEngine(this.providers,this.timeout,this.searchProvider,{Duration cacheTtl=const Duration(minutes:5)}):cache=ResultCache(cacheTtl,maxEntries:64);
  Future<SourceDetail> _fetch(DetailProvider p,MusicItem item,String url,DetailOptions o)async{
    final key='${p.platform}|${item.kind.name}|$url|${item.name}|${item.artists.join('|')}|${o.key}';final cached=cache.get(key);if(cached!=null)return cached;
    final generation=cache.generation;
    final d=await p.fetchDetail(item,url,o).timeout(timeout);if(d.root.kind!=item.kind.plural||d.root.platform!=p.platform)throw StateError('Detail resource mismatch');
    // Coverage notices describe intentional bounds, unlike request failures.
    if(generation==cache.generation && d.warnings.keys.every((k)=>k=='coverage'))cache.put(key,d);return d;
  }
  bool _nameMatch(String a,String b)=>norm(a)==norm(b)||scriptCandidate(a,b);
  bool _creditMatch(List<String> a,List<String> b){final x=credits(a),y=credits(b);if(x.isEmpty||x.length!=y.length)return false;final remaining={...y};for(final n in x){final m=remaining.where((s)=>_nameMatch(s,n)).toList();if(m.length!=1)return false;remaining.remove(m.single);}return true;}
  bool _sameSelected(MusicItem item,Hit h){
    if(h.kind!=item.kind.plural)return false;
    if(item.kind==MusicKind.artist)return _nameMatch(item.name,h.title);
    final seed=Hit(kind:item.kind.plural,platform:'',id:'',title:item.name,url:'',artists:item.artists);
    final (a,x)=metadata(seed);final (b,y)=metadata(h);return _nameMatch(a,b)&&_creditMatch(x.toList(),y.toList());
  }
  Set<String> _overlap(SourceDetail a,SourceDetail b){final matches=<String>{};for(final x in a.children){if(x.tentative||x.kind=='artists')continue;for(final y in b.children){if(y.tentative||x.kind!=y.kind||metadata(x).$1!=metadata(y).$1||!_creditMatch(metadata(x).$2.toList(),metadata(y).$2.toList()))continue;if(x.kind=='tracks'&&(x.durationMs==null||y.durationMs==null||(x.durationMs!-y.durationMs!).abs()>2500))continue;if(x.kind=='albums'&&x.year.isNotEmpty&&y.year.isNotEmpty&&x.year!=y.year)continue;matches.add('${x.kind}:${metadata(x).$1}');}}return matches;}
  bool _proven(MusicItem item,SourceDetail a,SourceDetail b){
    if(sameResource(a.root,b.root))return true;
    if(item.kind==MusicKind.artist)return _nameMatch(a.root.title,b.root.title)&&_overlap(a,b).length>=2;
    if(item.kind==MusicKind.track){final x=a.root,y=b.root;if(x.isrc.isNotEmpty&&y.isrc.isNotEmpty)return x.isrc.toUpperCase()==y.isrc.toUpperCase();final (xt,xc)=metadata(x);final (yt,yc)=metadata(y);return _nameMatch(xt,yt)&&_creditMatch(xc.toList(),yc.toList())&&x.durationMs!=null&&y.durationMs!=null&&(x.durationMs!-y.durationMs!).abs()<=2500;}
    if(!_nameMatch(a.root.title,b.root.title)||!_creditMatch(a.root.artists,b.root.artists))return false;
    if(a.root.year.isNotEmpty&&b.root.year.isNotEmpty&&a.root.year!=b.root.year)return false;
    final count=_overlap(a,b).length;final ac=a.children.where((h)=>h.kind=='tracks').length,bc=b.children.where((h)=>h.kind=='tracks').length;
    return count>=2||(count==1&&ac==1&&bc==1);
  }
  Future<MusicDetails> fetch(MusicItem item,{DetailOptions options=const DetailOptions(),CancellationToken? cancellation,void Function(MusicDetails)? onUpdate,MusicDetails? previous})async{
    options.validate();cancellation?.check();if(item.name.trim().isEmpty)throw ArgumentError('Empty item name');final watch=Stopwatch()..start();
    final supplemental=<String,Hit>{for(final h in previous?.supplementalTracks??const <Hit>[])'${h.platform}:${h.id}':h};
    final sources=<String,SourceDetail>{...?previous?.sources};final status=<String,Json>{for(final p in providers)p.platform:{'status':'pending'}};final links={...item.links};final unresolved=<String,List<MusicItem>>{};final relatedRows=<String,Json>{};
    String relatedKey(Json row){final urls=Map<String,String>.from(row['links'] as Map? ?? {}).values.toList()..sort();return urls.join('|');}
    MusicDetails snapshot([String stage='provider']){final mergeWatch=Stopwatch()..start();final roots=sources.values.map((s)=>s.root).toList();final hits=sources.values.expand((s)=>s.children).toList();
      // Roots contribute identity evidence for channel uploads but not another
      // result row representing the selected entity.
      final merged=mergeHits([...hits,...supplemental.values,...roots.where((r)=>r.kind=='artists')],item.name);
      if(item.kind==MusicKind.artist)merged['artists']=[];
      else merged['artists']=merged['artists']!.map((r)=>relatedRows[relatedKey(r)]??r).toList();
      if(item.kind==MusicKind.album){
        // Preserve the first available source's track order (rather than search relevance).
        final ordered=platforms.map((p)=>sources[p]).whereType<SourceDetail>().map((s)=>s.children.where((h)=>h.kind=='tracks').toList()).firstWhere((h)=>h.isNotEmpty,orElse:()=>[]);
        int order(Json row){final l=Map<String,String>.from(row['links'] as Map? ?? {});final a=row['alternatives'] as Map? ?? {};final urls={...l.values,...a.values.expand((v)=>List<String>.from(v as List))};final i=ordered.indexWhere((h)=>urls.contains(h.url));return i<0?ordered.length:i;}
        final tracks=merged['tracks']!;final indexed=tracks.asMap().entries.toList()..sort((a,b){final c=order(a.value).compareTo(order(b.value));return c!=0?c:a.key.compareTo(b.key);});merged['tracks']=indexed.map((e)=>e.value).toList();
      }
      return MusicDetails(MusicItem(kind:item.kind,name:item.name,artists:item.artists,links:links,matchStatus:item.matchStatus,source:item.source),{...sources},merged,{for(final e in status.entries)e.key:{...e.value}},{for(final e in unresolved.entries)e.key:[...e.value]},watch.elapsedMilliseconds,stage:stage,options:options,mergeMs:mergeWatch.elapsedMilliseconds,supplementalTracks:List.unmodifiable(supplemental.values));
    }
    void emit([String stage='provider']){if(cancellation?.isCancelled!=true)onUpdate?.call(snapshot(stage));}
    // An expanded prefix can change order or fail partially. Retain older
    // resources from the SAME profile, never union two distinct artist IDs.
    SourceDetail retain(SourceDetail d){
      final old=previous?.sources[d.root.platform];
      if(old==null||old.root.id!=d.root.id)return d;
      final combined=<String,Hit>{for(final h in old.children)'${h.kind}:${h.id}':h};
      for(final h in d.children){final key='${h.kind}:${h.id}';final prior=combined[key];combined[key]=prior==null?h:retainHit(prior,h);}
      final metadata={...old.metadata,...d.metadata};
      final before=old.metadata['catalog'],after=d.metadata['catalog'];
      if(before is Map&&after is Map&&after.containsKey('expanded_release_ids')){
        final ids=<String>{...List<String>.from(before['expanded_release_ids'] as List? ?? []),...List<String>.from(after['expanded_release_ids'] as List? ?? [])};
        metadata['catalog']={...after,'expanded_release_ids':ids.toList(),'expanded_releases':ids.length,if(after['releases_found'] is int)'unexpanded_releases':((after['releases_found'] as int)-ids.length).clamp(0,99999)};
      }
      return SourceDetail(d.root,children:combined.values.toList(),metadata:metadata,warnings:d.warnings,catalogState:d.catalogState);
    }
    if(previous!=null)emit('retained');
    Future<void> known(SearchProvider p)async{final url=links[p.platform];if(url==null)return;if(p is! DetailProvider){status[p.platform]={'status':'unsupported'};return;}final timer=Stopwatch()..start();try{final prior=previous?.sources[p.platform];final d=prior!=null&&p is IncrementalDetailProvider&&item.kind==MusicKind.artist&&prior.root.url==url?await p.extendDetail(item,url,options,prior).timeout(timeout):await _fetch(p,item,url,options);if(d.root.kind!=item.kind.plural||d.root.platform!=p.platform||(prior!=null&&d.root.id!=prior.root.id))throw StateError('Detail resource mismatch');if(cancellation?.isCancelled==true)return;sources[p.platform]=retain(d);status[p.platform]={'status':d.warnings.isEmpty?'ok':'partial','hits':sources[p.platform]!.children.length,if(d.warnings.isNotEmpty)'warnings':d.warnings};links[p.platform]=d.root.url;}catch(e){status[p.platform]={'status':sources.containsKey(p.platform)?'partial':'error','error':safeError(e),if(sources.containsKey(p.platform))'retained_hits':sources[p.platform]!.children.length};}status[p.platform]={...status[p.platform]!, 'elapsed_ms':timer.elapsedMilliseconds};emit();}
    // Existing links are fetched in parallel. Uncertain alternatives are not
    // fetched implicitly; the caller may select any alternate explicitly.
    await Future.wait(providers.map(known));cancellation?.check();
    final ymRoot=sources['YM']?.root;
    if(options.resolveMissing&&ymRoot!=null&&!links.containsKey('Y')){
      final id=ymRoot.youtubeId;
      final path=switch(item.kind){MusicKind.artist when RegExp(r'^UC[\w-]{22}$').hasMatch(id)=>'channel/$id',MusicKind.album when id.startsWith('OLAK5uy_')=>'playlist?list=$id',MusicKind.track when RegExp(r'^[\w-]{11}$').hasMatch(id)=>'watch?v=$id',_=>null};
      if(path!=null&&providers.any((p)=>p.platform=='Y')){links['Y']='https://www.youtube.com/$path';await Future.wait(providers.where((p)=>p.platform=='Y').map(known));}
    }
    cancellation?.check();final anchors=sources.values.toList();
    Future<void> missing(SearchProvider p)async{
      if(links.containsKey(p.platform))return;
      if(!options.resolveMissing){status[p.platform]={'status':'not_requested'};return;}
      if(p is! DetailProvider){status[p.platform]={'status':'unsupported'};return;}
      try{
        final q=item.kind==MusicKind.artist?item.name:'${item.artists.join(' ')} ${item.name}'.trim();
        final r=await searchProvider(p,q,options.searchLimit);if(cancellation?.isCancelled==true)return;
        final candidates=r.hits.where((h)=>_sameSelected(item,h)).toList()..sort((a,b)=>a.rank.compareTo(b.rank));
        final found=<SourceDetail>[];final possible=<MusicItem>[];final seen=<String>{};
        for(final h in candidates.where((h)=>seen.add(h.id)).take(3)){
          if(cancellation?.isCancelled==true)return;final seed=MusicItem(kind:item.kind,name:h.title,artists:h.artists,links:{p.platform:h.url});
          try{final d=await _fetch(p,seed,h.url,options);if(anchors.any((a)=>_proven(item,a,d)))found.add(d);else possible.add(seed);}catch(_){possible.add(seed);}
        }
        if(cancellation?.isCancelled==true)return;
        if(found.length==1){final d=found.single;sources[p.platform]=d;links[p.platform]=d.root.url;status[p.platform]={'status':d.warnings.isEmpty?'ok':'partial','resolved':true,'hits':d.children.length,if(d.warnings.isNotEmpty)'warnings':d.warnings};}
        else{for(final d in found){possible.add(MusicItem(kind:item.kind,name:d.root.title,artists:d.root.artists,links:{p.platform:d.root.url}));}status[p.platform]={'status':possible.isEmpty?(r.warnings.isEmpty?'not_found':'partial'):'unresolved','candidates':possible.length,if(r.warnings.isNotEmpty)'warnings':r.warnings};}
        if(possible.isNotEmpty)unresolved[p.platform]=possible;
      }catch(e){status[p.platform]={'status':'error','error':safeError(e)};}emit();
    }
    await Future.wait(providers.map(missing));cancellation?.check();
    // Distinguish actual channel/playlist hits from search recovery and aliases.
    final y=sources['Y'];final ym=sources['YM'];
    if(y!=null&&item.kind!=MusicKind.track){
      final recoveredIds=List<String>.from(y.metadata['search_recovery_ids'] as List? ?? []).toSet();
      final directCount=y.metadata['direct_videos'] is int?y.metadata['direct_videos'] as int:y.children.where((h)=>!recoveredIds.contains(h.id)).length;
      final aliasCount=ym==null?0:aliases(ym.children).where((h)=>h.platform=='Y').length;
      if(directCount==0){status['Y']={...?status['Y'],'status':'partial','direct_hits':0,'alias_hits':aliasCount,if(recoveredIds.isNotEmpty)'recovery_hits':recoveredIds.length,
        'warnings':{...y.warnings,'direct_catalog':'No direct catalog items returned; shared-ID aliases are not independent fetches'}};}
    }
    emit('core');
    if(options.recoverYoutubeCatalog&&item.kind==MusicKind.artist&&y!=null&&status['Y']?['direct_hits']==0){
      final candidatesProvider=providers.where((p)=>p.platform=='Y').first;
      final timer=Stopwatch()..start();
      try{
        // Three bounded track-only queries; pool evidence before checking channels.
        final queries=[item.name,'${item.name} official track','${item.name} official music video'];
        final batches=await Future.wait(queries.map((q)async{
          final sw=Stopwatch()..start();
          try{
            final result=await (candidatesProvider is TrackSearchProvider?(candidatesProvider as TrackSearchProvider).searchTracks(q,limit:options.searchLimit):searchProvider(candidatesProvider,q,options.searchLimit)).timeout(const Duration(seconds:5));
            return (q,result,sw.elapsedMilliseconds,null as String?);
          }catch(e){return (q,null as ProviderResult?,sw.elapsedMilliseconds,safeError(e));}
        }));
        cancellation?.check();
        final candidates=<String,Hit>{};final queryReports=<Json>[];final warnings=<String,String>{};
        for(final (q,result,ms,error) in batches){
          final tracks=result?.hits.where((h)=>h.platform=='Y'&&h.kind=='tracks').toList()??<Hit>[];
          queryReports.add({'query':q,'elapsed_ms':ms,'hits':tracks.length,'ids':tracks.map((h)=>h.id).toList(),if(error!=null)'error':error,if(result!=null&&result.warnings.isNotEmpty)'warnings':result.warnings});
          if(error!=null)warnings[q]=error;
          if(result!=null){for(final entry in result.warnings.entries){warnings['$q:${entry.key}']=entry.value;}}
          for(final h in tracks){final old=candidates[h.id];if(old==null||(old.channelId.isEmpty&&h.channelId.isNotEmpty))candidates[h.id]=h;}
        }
        final existing={for(final h in y.children)h.id:h};
        final priorIds=sources.values.expand((s)=>s.children).where((h)=>h.kind=='tracks'&&h.youtubeId.isNotEmpty).map((h)=>h.youtubeId).toSet();
        final diagnostics=<Json>[];
        final recovered=recoverYoutubeTracks(item.name,y.root.id,candidates.values.toList(),ym?.children??const <Hit>[],limit:options.trackLimit,diagnostics:diagnostics);
        for(final h in recovered){if(existing.length>=options.trackLimit)break;existing.putIfAbsent(h.id,()=>h);}
        final ids={...List<String>.from(y.metadata['search_recovery_ids'] as List? ?? []),...recovered.where((h)=>existing.containsKey(h.id)).map((h)=>h.id)};
        final newIds=ids.where((id)=>!priorIds.contains(id)).toList();
        final meta={...y.metadata,'search_recovery_ids':ids.toList(),'search_recovery_hits':ids.length};
        sources['Y']=SourceDetail(y.root,children:existing.values.toList(),metadata:meta,warnings:y.warnings,catalogState:y.catalogState);
        status['Y']={...status['Y']!,'hits':existing.length,'recovery_hits':ids.length,'recovery_new_video_ids':newIds,'recovery_ms':timer.elapsedMilliseconds,'recovery_status':batches.every((b)=>b.$2==null)?'error':warnings.isEmpty?'partial_catalog':'partial_search','recovery_warnings':warnings,'recovery_queries':queryReports,'recovery_candidates':diagnostics};
      }on SearchCancelled{rethrow;}catch(e){status['Y']={...status['Y']!,'recovery_status':'error','recovery_error':safeError(e),'recovery_ms':timer.elapsedMilliseconds};}
      emit('catalog_recovery');
    }
    // Optional, bounded follow-up searches for the recovered recordings only.
    // Keep search-derived hits separate from directly fetched artist catalogs.
    if(options.recoverYoutubeCatalog&&options.resolveMissing&&options.recoveryLinkBudget>0&&item.kind==MusicKind.artist&&sources['Y']!=null){
      final timer=Stopwatch()..start();
      final recoveredIds=List<String>.from(sources['Y']!.metadata['search_recovery_ids'] as List? ?? []).toSet();
      final newIds=List<String>.from(status['Y']?['recovery_new_video_ids'] as List? ?? []).toSet();
      final rows=snapshot().results['tracks']!;
      final targets=<(Hit,Set<String>)>[];
      for(final anchor in sources['Y']!.children){
        if(anchor.kind!='tracks'||anchor.tentative||!recoveredIds.contains(anchor.id))continue;
        final related=rows.where((r){final primary=Map<String,String>.from(r['links'] as Map? ?? {});final alternatives=Map<String,dynamic>.from(r['alternatives'] as Map? ?? {});return primary['Y']==anchor.url||List<String>.from(alternatives['Y'] as List? ?? []).contains(anchor.url);}).toList();
        if(related.length!=1)continue;
        final links=Map<String,String>.from(related.single['links'] as Map? ?? {});
        final missing=providers.where((p)=>p.platform!='Y'&&!links.containsKey(p.platform)).map((p)=>p.platform).toSet();
        if(missing.isNotEmpty)targets.add((anchor,missing));
      }
      // Prefer newly discovered tracks with the fewest links; stable tie order.
      targets.sort((a,b){final fresh=(newIds.contains(b.$1.id)?1:0).compareTo(newIds.contains(a.$1.id)?1:0);if(fresh!=0)return fresh;final n=b.$2.length.compareTo(a.$2.length);return n!=0?n:a.$1.rank.compareTo(b.$1.rank);});
      final jobs=<(Hit,SearchProvider)>[];
      for(final (anchor,missing) in targets){for(final p in providers){if(missing.contains(p.platform)&&jobs.length<options.recoveryLinkBudget)jobs.add((anchor,p));}}
      final reports=<Json>[];var added=0;
      for(var offset=0;offset<jobs.length;offset+=3){
        cancellation?.check();
        final batch=await Future.wait(jobs.skip(offset).take(3).map((job)async{
          final (anchor,p)=job;final sw=Stopwatch()..start();final query='${anchor.artists.join(' ')} ${anchor.title}'.trim();
          try{
            final r=await (p is TrackSearchProvider?(p as TrackSearchProvider).searchTracks(query,limit:options.searchLimit):searchProvider(p,query,options.searchLimit)).timeout(const Duration(seconds:5));
            final matched=<String,Hit>{};
            for(final h in r.hits){
              if(h.kind!='tracks'||h.platform!=p.platform||!compatible(anchor,h))continue;
              // A YM search hit with the identical video ID is actual lookup
              // evidence. SC uploads can be tentative; keep that distinction.
              if(h.tentative&&h.platform!='SC'&&!sameResource(anchor,h))continue;
              matched[h.id]=sameResource(anchor,h)?h.copyWith(tentative:false):h;
            }
            return (matched.values.toList(),<String,dynamic>{'video_id':anchor.id,'query':query,'platform':p.platform,'elapsed_ms':sw.elapsedMilliseconds,'status':matched.isEmpty?(r.warnings.isEmpty?'not_found':'partial'):'matched','matched_ids':matched.keys.toList(),if(r.warnings.isNotEmpty)'warnings':r.warnings});
          }catch(e){return (<Hit>[],<String,dynamic>{'video_id':anchor.id,'query':query,'platform':p.platform,'elapsed_ms':sw.elapsedMilliseconds,'status':'error','error':safeError(e)});}
        }));
        cancellation?.check();
        for(final (hits,report) in batch){reports.add(report);for(final h in hits){final key='${h.platform}:${h.id}';if(!supplemental.containsKey(key)){supplemental[key]=h;added++;}}}
      }
      status['Y']={...?status['Y'],'recovery_link_jobs':reports,'recovery_link_hits':added,'recovery_link_ms':timer.elapsedMilliseconds};
      emit('catalog_links');
    }
    // Resolve only a bounded number of credited artists on a clicked album or
    // track. Nested artist requests cannot recursively resolve related items.
    if(options.resolveMissing&&options.resolveRelatedArtists&&item.kind!=MusicKind.artist){
      final rows=snapshot().results['artists']!;
      final expected=credits(item.artists);
      final pending=rows.where((r)=>r['candidate']!=true&&expected.contains(norm(r['name'] as String))&&providers.any((p)=>!(r['links'] as Map).containsKey(p.platform))).take(3).toList();
      for(final row in pending){
        cancellation?.check();
        final seed=MusicItem.fromRow(MusicKind.artist,row);
        try{
          final d=await fetch(seed,options:DetailOptions(albumLimit:20,trackLimit:50,searchLimit:options.searchLimit,expandAlbums:2,resolveMissing:true,resolveRelatedArtists:false),cancellation:cancellation);
          relatedRows[relatedKey(row)]={...row,'links':d.item.links,'detail_resolution':d.providers,if(d.unresolved.isNotEmpty)'unresolved':{for(final e in d.unresolved.entries)e.key:e.value.map((x)=>x.toJson()).toList()}};
        }on SearchCancelled{rethrow;}catch(e){relatedRows[relatedKey(row)]={...row,'detail_resolution_error':safeError(e)};}
        emit('related');
      }
    }
    cancellation?.check();return snapshot('complete');
  }
}
