import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_core/src/domain/matching.dart' show scriptCandidate;

Hit hit(String kind,String p,String id,String name,{List<String> artists=const [],int? duration,String year='',bool tentative=false,String youtubeId=''})=>Hit(kind:kind,platform:p,id:id,title:name,url:'https://example.invalid/$p/$id',artists:artists,durationMs:duration,year:year,tentative:tentative,youtubeId:youtubeId);
class MockDetail implements DetailProvider {
  @override final String platform;
  final List<Hit> found;
  final Map<String,SourceDetail> details;
  int searches=0,fetches=0;
  MockDetail(this.platform,this.found,this.details);
  @override Future<ProviderResult> search(String query,{int limit=10})async{searches++;return ProviderResult(found);}
  @override Future<SourceDetail> fetchDetail(MusicItem item,String url,DetailOptions options)async{fetches++;final d=details[url];if(d==null)throw StateError('missing fixture');return d;}
  @override void close(){}
}
class MockRecovery extends MockDetail implements TrackSearchProvider {
  final Map<String,List<Hit>> byQuery;
  final queries=<String>[];
  MockRecovery(this.byQuery,Map<String,SourceDetail> details):super('Y',[],details);
  @override Future<ProviderResult> searchTracks(String query,{int limit=10})async{
    queries.add(query);
    return ProviderResult((byQuery[query]??const <Hit>[]).take(limit).toList());
  }
}
void main(){
  test('Optional Y search recovery is distinct from direct catalog and rejects unrelated uploads',()async{
    const primary='UCaaaaaaaaaaaaaaaaaaaaaa',alternate='UCbbbbbbbbbbbbbbbbbbbbbb',other='UCcccccccccccccccccccccc';
    final a=hit('artists','YM',primary,'Artist',youtubeId:primary),b=hit('artists','Y',primary,'Artist',youtubeId:primary);
    Hit song(String id,String title)=>hit('tracks','YM',id,title,artists:['Artist'],duration:180000,youtubeId:id);
    Hit video(String id,String title,String channel)=>Hit(kind:'tracks',platform:'Y',id:id,title:title,rawTitle:'Artist - $title | OFFICIAL TRACK',url:'https://www.youtube.com/watch?v=$id',artists:['Artist'],durationMs:180000,youtubeId:id,channelId:channel,tentative:true);
    final first=song('abcdefghijk','First'),second=song('abcdefghijl','Second');
    final ys=MockDetail('Y',[video(first.id,'First',alternate),video(second.id,'Second',alternate),video('abcdefghijm','New',alternate),video('abcdefghijn','False',other),video('abcdefghijo','New (Remix)',alternate)],{b.url:SourceDetail(b)});
    final yms=MockDetail('YM',[],{a.url:SourceDetail(a,children:[first,second])});
    final e=UnifiedMusicSearch(providers:[yms,ys]);try{
      final item=MusicItem(kind:MusicKind.artist,name:'Artist',links:{'YM':a.url,'Y':b.url});
      final normal=await e.fetchArtist(item);expect(ys.searches,0);expect(normal.providers['Y']!['direct_hits'],0);
      final updates=<MusicDetails>[];
      final d=await e.fetchArtist(item,options:const DetailOptions(recoverYoutubeCatalog:true),onUpdate:updates.add);
      expect(d.providers['Y']!['direct_hits'],0);expect(d.providers['Y']!['recovery_hits'],3);expect(d.providers['Y']!['status'],'partial');
      expect(d.item.links['Y'],b.url);expect(d.items(MusicKind.track).map((x)=>x.name).toSet(),{'First','Second','New'});
      expect(updates.indexWhere((x)=>x.stage=='core'),lessThan(updates.indexWhere((x)=>x.stage=='catalog_recovery')));
    }finally{e.close();}
  });

  test('Recovery pools channel proof across narrow queries and reports rejected candidates',()async{
    const primary='UCaaaaaaaaaaaaaaaaaaaaaa',alternate='UCbbbbbbbbbbbbbbbbbbbbbb',other='UCcccccccccccccccccccccc';
    final a=hit('artists','YM',primary,'Artist',youtubeId:primary),b=hit('artists','Y',primary,'Artist',youtubeId:primary);
    Hit song(String id,String title)=>hit('tracks','YM',id,title,artists:['Artist'],duration:180000,youtubeId:id);
    Hit video(String id,String title,String channel)=>Hit(kind:'tracks',platform:'Y',id:id,title:title,rawTitle:'Artist - $title | OFFICIAL TRACK',url:'https://www.youtube.com/watch?v=$id',artists:['Artist'],durationMs:180000,youtubeId:id,channelId:channel,tentative:true);
    final first=song('abcdefghijk','First'),second=song('abcdefghijl','Second');
    final ys=MockRecovery({'Artist':[video(first.id,'First',alternate)],'Artist official track':[video('abcdefghijm','Rare Song',alternate),video('abcdefghijn','False',other)],'Artist official music video':[video(second.id,'Second',alternate),video('abcdefghijo','Rare Song (Remix)',alternate)]},{b.url:SourceDetail(b)});
    final yms=MockDetail('YM',[],{a.url:SourceDetail(a,children:[first,second])});
    final e=UnifiedMusicSearch(providers:[yms,ys]);try{
      final d=await e.fetchArtist(MusicItem(kind:MusicKind.artist,name:'Artist',links:{'YM':a.url,'Y':b.url}),options:const DetailOptions(recoverYoutubeCatalog:true));
      expect(ys.queries.toSet(),{'Artist','Artist official track','Artist official music video'});expect(ys.searches,0);
      final status=d.providers['Y']!;
      expect(status['recovery_hits'],3);expect(status['recovery_new_video_ids'],['abcdefghijm']);
      expect(status['direct_hits'],0);expect(status['recovery_queries'],hasLength(3));
      final candidates=List<Map<String,dynamic>>.from(status['recovery_candidates'] as List);
      expect(candidates.singleWhere((x)=>x['id']=='abcdefghijm')['reason'],'corroborated_official_video');
      expect(candidates.singleWhere((x)=>x['id']=='abcdefghijn')['reason'],'unverified_channel');
      expect(candidates.singleWhere((x)=>x['id']=='abcdefghijo')['reason'],'version_marker');
      expect(d.items(MusicKind.track).map((x)=>x.name).toSet(),{'First','Second','Rare Song'});
    }finally{e.close();}
  });
  test('Artist click fetches existing profiles, resolves missing profile by two works, merges catalog',()async{
    final a=hit('artists','YM','a','Example Artist'),b=hit('artists','Spotify','b','Example Artist'),bad=hit('artists','Spotify','c','Example Artist');
    final ta=hit('tracks','YM','t1','First',artists:[a.title],duration:180000),ua=hit('tracks','YM','t2','Second',artists:[a.title],duration:200000);
    final tb=hit('tracks','Spotify','t3','First',artists:[b.title],duration:180100),ub=hit('tracks','Spotify','t4','Second',artists:[b.title],duration:200100);
    final aa=hit('albums','YM','al1','Release',artists:[a.title],year:'2020'),ab=hit('albums','Spotify','al2','Release',artists:[b.title],year:'2020');
    final ym=MockDetail('YM',[a],{a.url:SourceDetail(a,children:[ta,ua,aa])});final sp=MockDetail('Spotify',[b,bad],{b.url:SourceDetail(b,children:[tb,ub,ab]),bad.url:SourceDetail(bad,children:[hit('tracks','Spotify','other','Unrelated',artists:[bad.title],duration:100000)])});
    final engine=UnifiedMusicSearch(providers:[ym,sp]);try{final item=MusicItem(kind:MusicKind.artist,name:a.title,links:{'YM':a.url});final details=await engine.fetchArtist(item);
      expect(details.item.links['Spotify'],b.url);expect(details.unresolved['Spotify']!.single.links['Spotify'],bad.url);expect(details.items(MusicKind.track).length,2);expect(details.items(MusicKind.album).length,1);expect(ym.searches,0);expect(sp.searches,1);
      await engine.fetchArtist(item);expect(ym.fetches,1);expect(sp.fetches,2);expect(sp.searches,1);
    }finally{engine.close();}
  });
  test('Same-name unrelated artist remains unresolved',()async{
    final a=hit('artists','YM','a','Example Artist'),b=hit('artists','Spotify','b','Example Artist');final ym=MockDetail('YM',[a],{a.url:SourceDetail(a)}),sp=MockDetail('Spotify',[b],{b.url:SourceDetail(b)});final e=UnifiedMusicSearch(providers:[ym,sp]);try{final d=await e.fetchArtist(MusicItem(kind:MusicKind.artist,name:a.title,links:{'YM':a.url}));expect(d.item.links.containsKey('Spotify'),false);expect(d.providers['Spotify']!['status'],'unresolved');}finally{e.close();}
  });
  test('Album click preserves track order and does not include unrelated search results',()async{
    final a=hit('albums','YM','a','Album',artists:['Artist']),b=hit('albums','SC','b','Album',artists:['Artist']);
    final x=hit('tracks','YM','x','Zeta',artists:['Artist'],duration:100000),y=hit('tracks','YM','y','Alpha',artists:['Artist'],duration:120000);
    final u=hit('tracks','SC','u','Zeta',artists:['Artist'],duration:100500),v=hit('tracks','SC','v','Alpha',artists:['Artist'],duration:120500);
    final ym=MockDetail('YM',[],{a.url:SourceDetail(a,children:[x,y])}),sc=MockDetail('SC',[b],{b.url:SourceDetail(b,children:[u,v])});final e=UnifiedMusicSearch(providers:[ym,sc]);try{final d=await e.fetchAlbum(MusicItem(kind:MusicKind.album,name:'Album',artists:['Artist'],links:{'YM':a.url}));expect(d.item.links['SC'],b.url);expect(d.items(MusicKind.track).map((x)=>x.name),['Zeta','Alpha']);expect(d.items(MusicKind.track).every((x)=>x.links.length==2),true);}finally{e.close();}
  });
  test('Track click discovers exact recording, not a remix',()async{
    final a=hit('tracks','YM','a','Song',artists:['Artist'],duration:180000),b=hit('tracks','SC','b','Song',artists:['Artist'],duration:180100),remix=hit('tracks','SC','r','Song (Remix)',artists:['Artist'],duration:180100);
    final ym=MockDetail('YM',[],{a.url:SourceDetail(a)}),sc=MockDetail('SC',[remix,b],{b.url:SourceDetail(b),remix.url:SourceDetail(remix)});final e=UnifiedMusicSearch(providers:[ym,sc]);try{final d=await e.fetchTrack(MusicItem(kind:MusicKind.track,name:'Song',artists:['Artist'],links:{'YM':a.url}));expect(d.item.links['SC'],b.url);expect(sc.fetches,1);}finally{e.close();}
  });
  test('Album grouping preserves same-title alternatives, different years remain separate',(){
    final a=hit('albums','Spotify','a','Release',artists:['Artist'],year:'2021'),b=hit('albums','SC','b','Release',artists:['Artist']),c=hit('albums','SC','c','Release',artists:['Artist']);
    final rows=mergeHits([a,b,c],'Release')['albums']!;expect(rows.length,1);expect(rows.single['match_status'],'possible_releases');expect((rows.single['alternatives'] as Map)['SC'],hasLength(1));
    final later=hit('albums','YM','d','Release',artists:['Artist'],year:'2023');expect(mergeHits([a,later],'Release')['albums']!.length,2);
  });
  test('Script candidate for Yas needs catalog evidence before merging',(){
    expect(scriptCandidate('یاس','Yas'),true);
    final a=hit('artists','YM','a','یاس'),b=hit('artists','Spotify','b','Yas');expect(mergeHits([a,b],'Yas')['artists']!.length,2);
    final works=[for(final title in ['First','Second'])...[
      hit('tracks','YM','y$title',title,artists:['یاس'],duration:200000),hit('tracks','Spotify','s$title',title,artists:['Yas'],duration:200100)]];
    expect(mergeHits([a,b,...works],'Yas')['artists']!.length,1);expect(mergeHits([a,b,...works],'Yas')['tracks']!.length,2);
  });
  test('Pre-cancelled search and detail make no requests',()async{
    final p=MockDetail('YM',[],{});final e=UnifiedMusicSearch(providers:[p]);final token=CancellationToken()..cancel();try{await expectLater(e.search('Artist',cancellation:token),throwsA(isA<SearchCancelled>()));await expectLater(e.fetchArtist(MusicItem(kind:MusicKind.artist,name:'Artist'),cancellation:token),throwsA(isA<SearchCancelled>()));expect(p.searches,0);expect(p.fetches,0);}finally{e.close();}
  });
  test('Search cache reuses result and clearCache invalidates it',()async{final p=MockDetail('YM',[],{});final e=UnifiedMusicSearch(providers:[p]);try{await e.search('Artist');await e.search('Artist');expect(p.searches,1);e.clearCache();await e.search('Artist');expect(p.searches,2);}finally{e.close();}});
  test('Real Parvaz tracklist: fifteen rows, all four link types, no lost links',(){
    final fixture=jsonDecode(File('fixtures/v040_parvaz_tracks.json').readAsStringSync()) as List;
    final hits=fixture.map((x)=>Hit.fromJson(Map<String,dynamic>.from(x as Map))).toList();
    final rows=mergeHits(hits,'Parvaz')['tracks']!;
    expect(rows.length,15);
    expect(rows.every((r)=>(r['links'] as Map).length==4),true);
    expect(rows.expand((r)=>(r['links'] as Map).values).toSet().containsAll(hits.map((h)=>h.url)),true);
  });
  test('Featuring separator does not split an actual structured band name',(){
    final a=hit('tracks','YM','a','Song',artists:['Band & Partner'],duration:180000);
    final b=hit('tracks','Spotify','b','Song',artists:['Band','Partner'],duration:180000);
    expect(mergeHits([a,b],'Song')['tracks']!.length,2);
  });
  test('Track detail resolves a credited artist with two shared works, not uploader',()async{
    final t=hit('tracks','YM','t','Song',artists:['Artist'],duration:180000);
    final a=hit('artists','YM','a','Artist'),b=hit('artists','Spotify','b','Artist');
    final uploader=hit('artists','YM','u','Uploader',tentative:true);
    final works=[for(final title in ['First','Second'])hit('tracks','YM','y$title',title,artists:['Artist'],duration:180000)];
    final other=[for(final title in ['First','Second'])hit('tracks','Spotify','s$title',title,artists:['Artist'],duration:180100)];
    final ym=MockDetail('YM',[],{t.url:SourceDetail(t,children:[a,uploader]),a.url:SourceDetail(a,children:works)});
    final sp=MockDetail('Spotify',[b],{b.url:SourceDetail(b,children:other)});
    final e=UnifiedMusicSearch(providers:[ym,sp]);try{
      final d=await e.fetchTrack(MusicItem(kind:MusicKind.track,name:'Song',artists:['Artist'],links:{'YM':t.url}));
      expect(d.items(MusicKind.artist),hasLength(1));expect(d.items(MusicKind.artist).single.links['Spotify'],b.url);
      expect(d.item.links.containsKey('Spotify'),false);
      final disabled=await e.fetchTrack(MusicItem(kind:MusicKind.track,name:'Song',artists:['Artist'],links:{'YM':t.url}),options:const DetailOptions(resolveRelatedArtists:false));
      expect(disabled.items(MusicKind.artist).single.links.containsKey('Spotify'),false);
    }finally{e.close();}
  });
  test('Empty direct YouTube playlist is partial, not an independent success',()async{
    final a=hit('albums','YM','a','Album',artists:['Artist']),b=hit('albums','Y','b','Album',artists:['Artist']);
    final t=hit('tracks','YM','abcdefghijk','Song',artists:['Artist'],duration:180000,youtubeId:'abcdefghijk');
    final ym=MockDetail('YM',[],{a.url:SourceDetail(a,children:[t])});final y=MockDetail('Y',[],{b.url:SourceDetail(b)});
    final e=UnifiedMusicSearch(providers:[ym,y]);try{
      final d=await e.fetchAlbum(MusicItem(kind:MusicKind.album,name:'Album',artists:['Artist'],links:{'YM':a.url,'Y':b.url}));
      expect(d.providers['Y']!['status'],'partial');expect(d.providers['Y']!['direct_hits'],0);expect(d.providers['Y']!['alias_hits'],1);
      expect(d.items(MusicKind.track).single.links['Y'],isNotNull);
    }finally{e.close();}
  });
  test('Detail stream emits core before related resolution and complete last',()async{
    final t=hit('tracks','YM','t','Song',artists:['Artist'],duration:180000);
    final a=hit('artists','YM','a','Artist'),b=hit('artists','Spotify','b','Artist');
    final works=[for(final title in ['First','Second'])hit('tracks','YM','y$title',title,artists:['Artist'],duration:180000)];
    final other=[for(final title in ['First','Second'])hit('tracks','Spotify','s$title',title,artists:['Artist'],duration:180100)];
    final ym=MockDetail('YM',[],{t.url:SourceDetail(t,children:[a]),a.url:SourceDetail(a,children:works)});
    final sp=MockDetail('Spotify',[b],{b.url:SourceDetail(b,children:other)});
    final e=UnifiedMusicSearch(providers:[ym,sp]);try{
      final events=await e.fetchDetailsStream(MusicItem(kind:MusicKind.track,name:'Song',artists:['Artist'],links:{'YM':t.url})).toList();
      final core=events.singleWhere((s)=>s.stage=='core');
      expect(core.items(MusicKind.artist).single.links.containsKey('Spotify'),false);
      expect(events.last.stage,'complete');expect(events.last.items(MusicKind.artist).single.links['Spotify'],b.url);
      expect(events.indexWhere((s)=>s.stage=='related'),greaterThan(events.indexOf(core)));
    }finally{e.close();}
  });
  test('Catalog expansion preserves previous same-root resources and rejects shrinking',()async{
    final a=hit('artists','YM','a','Artist');
    final x=hit('tracks','YM','x','First',artists:['Artist'],duration:180000);
    final y=hit('tracks','YM','y','Second',artists:['Artist'],duration:190000);
    final fixtures={a.url:SourceDetail(a,children:[x])};
    final p=MockDetail('YM',[],fixtures);final e=UnifiedMusicSearch(providers:[p]);try{
      final first=await e.fetchArtist(MusicItem(kind:MusicKind.artist,name:'Artist',links:{'YM':a.url}));
      fixtures[a.url]=SourceDetail(a,children:[y]);
      final events=<MusicDetails>[];
      final expanded=await e.loadMoreArtist(first,options:const DetailOptions(trackLimit:200),onUpdate:events.add);
      expect(events.first.stage,'retained');expect(expanded.items(MusicKind.track).map((x)=>x.name),containsAll(['First','Second']));
      expect(expanded.options.trackLimit,200);expect(p.searches,0);
      expect(()=>e.loadMoreArtist(expanded,options:const DetailOptions(trackLimit:100)),throwsArgumentError);
      fixtures.clear();
      final retry=await e.loadMoreArtist(expanded,options:const DetailOptions(trackLimit:300));
      expect(retry.items(MusicKind.track),hasLength(2));expect(retry.providers['YM']!['status'],'partial');
    }finally{e.close();}
  });
  test('Release with different credit completeness requires matching actual tracklists',(){
    final x=hit('tracks','YM','t1','Single (feat. Guest)',artists:['Artist'],duration:180000);
    final y=hit('tracks','Spotify','t2','Single',artists:['Artist','Guest'],duration:180500);
    final a=hit('albums','YM','a','Single',artists:['Artist'],year:'2024');
    final b=hit('albums','Spotify','b','Single',artists:['Artist','Guest'],year:'2024');
    expect(mergeHits([a,b],'Artist')['albums'],hasLength(2));
    final rows=mergeHits([a.copyWith(releaseTracks:[x]),b.copyWith(releaseTracks:[y])],'Artist')['albums']!;
    expect(rows,hasLength(1));expect(rows.single['artists'],containsAll(['Artist','Guest']));
    final wrong=hit('tracks','Spotify','t3','Single',artists:['Artist','Guest'],duration:210000);
    expect(mergeHits([a.copyWith(releaseTracks:[x]),b.copyWith(releaseTracks:[wrong])],'Artist')['albums'],hasLength(2));
  });
  test('Refresh with sparse album metadata preserves previous playlist link and full credits',(){
    final x=hit('albums','YM','a','Album',artists:['Artist','Guest'],year:'2021',youtubeId:'OLAK5uy_test');
    final y=hit('albums','YM','a','Album',artists:['Artist']);
    final rows=mergeHits([x,y],'Artist')['albums']!;
    expect(rows,hasLength(1));expect(rows.single['artists'],containsAll(['Artist','Guest']));expect((rows.single['links'] as Map)['Y'],isNotNull);
  });
  test('Recovered track link budget validates bounds',(){
    expect(()=>const DetailOptions(recoveryLinkBudget:-1).validate(),throwsArgumentError);
    expect(()=>const DetailOptions(recoveryLinkBudget:19).validate(),throwsArgumentError);
    expect(()=>const DetailOptions(recoveryLinkBudget:9).validate(),returnsNormally);
  });
  test('Recovery link search preserves catalog counts and rejects wrong recordings',()async{
    const channel='UCaaaaaaaaaaaaaaaaaaaaaa',other='UCbbbbbbbbbbbbbbbbbbbbbb';
    final ymRoot=hit('artists','YM',channel,'Artist',youtubeId:channel);
    final yRoot=hit('artists','Y',channel,'Artist',youtubeId:channel);
    final scRoot=hit('artists','SC','artist','Artist');
    final first=hit('tracks','YM','abcdefghijk','First',artists:['Artist'],duration:180000,youtubeId:'abcdefghijk');
    final second=hit('tracks','YM','abcdefghijl','Second',artists:['Artist'],duration:180000,youtubeId:'abcdefghijl');
    final newSong=hit('tracks','YM','abcdefghijm','New',artists:['Artist'],duration:180000,youtubeId:'abcdefghijm');
    Hit video(Hit h)=>Hit(kind:'tracks',platform:'Y',id:h.id,title:h.title,url:'https://www.youtube.com/watch?v=${h.id}',artists:h.artists,durationMs:180000,youtubeId:h.id,channelId:other,tentative:true,rawTitle:'Artist - ${h.title} | OFFICIAL TRACK');
    final good=hit('tracks','SC','good','New',artists:['Artist'],duration:180400);
    final bad=hit('tracks','SC','bad','New',artists:['Artist'],duration:200000);
    final wrong=hit('tracks','SC','wrong','New',artists:['Other'],duration:180400);
    final ym=MockDetail('YM',[newSong],{ymRoot.url:SourceDetail(ymRoot,children:[first,second])});
    final y=MockRecovery({'Artist':[video(first),video(second),video(newSong)]},{yRoot.url:SourceDetail(yRoot)});
    final sc=MockDetail('SC',[good,bad,wrong],{scRoot.url:SourceDetail(scRoot)});
    final engine=UnifiedMusicSearch(providers:[ym,y,sc]);
    try{
      final item=MusicItem(kind:MusicKind.artist,name:'Artist',links:{'YM':ymRoot.url,'Y':yRoot.url,'SC':scRoot.url});
      final normal=await engine.fetchArtist(item,options:const DetailOptions(recoverYoutubeCatalog:true));
      expect(normal.items(MusicKind.track).singleWhere((t)=>t.name=='New').links.keys,['Y']);
      expect(sc.searches,0);expect(ym.searches,0);
      final events=<MusicDetails>[];
      final d=await engine.fetchArtist(item,options:const DetailOptions(recoverYoutubeCatalog:true,recoveryLinkBudget:2),onUpdate:events.add);
      final row=d.items(MusicKind.track).singleWhere((t)=>t.name=='New');
      expect(row.links.keys.toSet(),{'YM','Y','SC'});expect(row.links['SC'],good.url);
      expect(d.supplementalTracks.map((h)=>h.id).toSet(),{newSong.id,good.id});
      expect(d.sources['SC']!.children,isEmpty);expect(d.sources['YM']!.children,hasLength(2));
      expect(d.providers['Y']!['recovery_link_jobs'],hasLength(2));
      expect(events.indexWhere((s)=>s.stage=='catalog_links'),greaterThan(events.indexWhere((s)=>s.stage=='catalog_recovery')));
    }finally{engine.close();}
  });

}
