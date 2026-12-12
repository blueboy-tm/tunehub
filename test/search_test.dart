import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_core/src/domain/matching.dart' show norm, compatible, crossScript, cleanTrackTitle;
import 'package:tunehub_core/src/infrastructure/providers/providers.dart' show millis, parseYtMusicHit;

class FakeProvider implements SearchProvider {
  @override final String platform;
  final List<Hit> hits; final bool fail;
  FakeProvider(this.platform,this.hits,{this.fail=false});
  @override Future<ProviderResult> search(String q,{int limit=10})async {
    if(fail)throw StateError('mock failure');return ProviderResult(hits);
  }
  @override void close(){}
}
Set<String> urls(List<Json> rows)=>rows.expand((r){final primary=Map<String,String>.from(r['links'] as Map);final alternates=(r['alternatives'] as Map? ?? {});return [...primary.values,...alternates.values.expand((x)=>List<String>.from(x as List))];}).toSet();
void main(){
  final fixture=jsonDecode(File('fixtures/v06_recordings.json').readAsStringSync()) as Map;
  List<Hit> load(String name)=>(fixture[name] as List).map((x)=>Hit.fromJson(Map<String,dynamic>.from(x as Map))).toList();
  test('Numb: strict rows remain distinct, grouped output retains all ten links',(){
    final hits=load('Numb');final strict=mergeHits(hits,'Linkin Park Numb',strictRecordings:true)['tracks']!;
    final rows=mergeHits(hits,'Linkin Park Numb')['tracks']!;
    expect(strict.length,7);expect(rows.length,1);expect(rows.single['match_status'],'possible_editions');
    expect(rows.single['conflicting_isrc'],true);expect((rows.single['links'] as Map).length,4);
    expect(urls(rows),hits.map((h)=>h.url).toSet());expect(urls(rows).length,10);
  });
  test('Superman: featuring credits can match across catalogs, all URLs retained',(){
    final hits=load('Superman');final rows=mergeHits(hits,'Eminem Superman')['tracks']!;
    expect(rows.length,1);expect((rows.single['links'] as Map).length,4);
    // The YM-only video acquires its equivalent Y URL from the same video ID.
    expect(urls(rows).containsAll(hits.map((h)=>h.url)),true);
    expect(rows.single['conflicting_isrc'],false);
  });
  test('Numb / Encore remains a different result from Numb',(){
    final rows=mergeHits([...load('Numb'),...load('Numb / Encore')],'Linkin Park Numb')['tracks']!;
    expect(rows.length,2);expect(rows.map((r)=>r['name']),containsAll(['Numb','Numb / Encore']));
  });
  test('Remix and cover not grouped with original',(){
    final hits=load('Numb');final remix=Hit(kind:'tracks',platform:'SC',id:'r',title:'Numb (Remix)',url:'https://soundcloud.com/test/remix',artists:['Linkin Park'],durationMs:187559);
    final cover=Hit(kind:'tracks',platform:'Spotify',id:'c',title:'Numb',url:'https://open.spotify.com/track/c',artists:['Other Band'],durationMs:187559);
    expect(mergeHits([...hits,remix,cover],'Linkin Park Numb')['tracks']!.length,3);
  });
  test('Equal durations preserve clean, acoustic, and remastered versions', () {
    final seed = Hit(kind: 'tracks', platform: 'SC', id: 'original',
        title: 'Song', url: 'https://example.test/original',
        artists: const ['Artist'], durationMs: 180000);
    for (final suffix in ['Clean', 'Acoustic', '2024 Remaster']) {
      final variant = seed.copyWith(platform: 'Spotify', id: suffix,
          title: 'Song ($suffix)', url: 'https://example.test/variant');
      expect(compatible(seed, variant), false);
      expect(mergeHits([seed, variant], 'Song')['tracks'], hasLength(2));
    }
  });

  test('Feature credits reconcile comma and ampersand lists', () {
    final first = Hit(kind: 'tracks', platform: 'SC', id: 'a',
        title: 'Song (feat. Guest One, Guest Two & Guest Three)',
        url: 'https://example.test/a', artists: const ['Artist'], durationMs: 180000);
    final second = Hit(kind: 'tracks', platform: 'Spotify', id: 'b', title: 'Song',
        url: 'https://example.test/b',
        artists: const ['Artist', 'Guest One', 'Guest Two', 'Guest Three'], durationMs: 180200);
    expect(compatible(first, second), true);
    expect(mergeHits([first, second], 'Song')['tracks'], hasLength(1));
  });

  test('Different ISRC prevents strict recording matching',(){final h=load('Numb').where((x)=>x.platform=='SC').toList();expect(compatible(h[0],h[1]),false);});
  test('Persian normalization and phonetic candidate retrieval',(){expect(norm('رضا پيشرو'),norm('رضا پیشرو'));expect(norm('JAŸ-Z'),'jay z');expect(crossScript('رضا پیشرو','Reza Pishro'),true);});
  test('Duration parser',(){expect(millis('7:14'),434000);expect(millis('1:02:03'),3723000);expect(millis('bad'),null);});
  test('A provider error does not prevent stream completion',()async{
    final hits=load('Numb').where((h)=>h.platform=='SC').toList();
    final engine=UnifiedMusicSearch(providers:[FakeProvider('SC',hits),FakeProvider('Spotify',[],fail:true)]);
    try{final events=await engine.searchStream('Numb').toList();expect(events.length,3);expect(events.last.stage,'complete');expect(events.last.errors['Spotify'],'mock failure');expect(events.last.results['tracks'],isNotEmpty);}finally{engine.close();}
  });
  test('Zeus: raw video + SoundCloud replay, three platforms and alternate retained',(){
    final fixture=jsonDecode(File('fixtures/zeus_v08.json').readAsStringSync()) as List;
    final hits=fixture.map((x)=>Hit.fromJson(Map<String,dynamic>.from(x as Map))).toList();
    final rows=mergeHits(hits,'Reza Pishro Zeus')['tracks']!;
    expect(rows.length,1);expect(rows.single['name'],'Zeus');
    expect((rows.single['links'] as Map).keys,containsAll(['YM','Y','SC']));
    expect(urls(rows),contains('https://soundcloud.com/hosseins/pishro-zeus'));
    final candidates=mergeHits(hits,'Reza Pishro Zeus',includeCandidates:true)['tracks']!;
    expect(candidates.any((r)=>r['name'].toString().contains('Freestyle')&&r['candidate']==true),true);
  });
  test('YM video parser accepts OMV and marks UGC tentative',(){
    final raw=<String,dynamic>{'resultType':'video','videoId':'LQEPEEQWRWc','title':'Reza Pishro - Zeus | OFFICIAL TRACK ( رضا پیشرو - زئوس )','artists':[{'name':'Reza Pishro'}],'duration_seconds':263,'videoType':'MUSIC_VIDEO_TYPE_OMV'};
    final hit=parseYtMusicHit(raw,'videos',0)!;
    expect(hit.title,'Zeus');expect(hit.durationMs,263000);expect(hit.tentative,false);
    expect(parseYtMusicHit({...raw,'videoType':'MUSIC_VIDEO_TYPE_UGC'},'videos',0)!.tentative,true);
  });
  test('Cleaning preserves versions and handles bilingual promotional suffix',(){
    expect(cleanTrackTitle('Reza Pishro - Zeus | OFFICIAL TRACK ( رضا پیشرو - زئوس )',['Reza Pishro']),'Zeus');
    expect(cleanTrackTitle('pishro-Zeus',['Reza Pishro']),'Zeus');
    expect(cleanTrackTitle('Reza Pishro - Batel Shod | OFFICIAL VIDEO  رضا پیشرو - باطل شد',['Reza Pishro']),'Batel Shod');
    expect(cleanTrackTitle('Reza Pishro - Zeus Freestyle',['Reza Pishro']),'Zeus Freestyle');
    expect(cleanTrackTitle('Reza Pishro - Zeus (Remix)',['Reza Pishro']),'Zeus (Remix)');
  });
  test('Reconstructed v0.2.1 output: Reza profile rows become one possible profile group',(){
    final fixture=jsonDecode(File('fixtures/v021_artist_output_replay.json').readAsStringSync()) as Map;
    for(final entry in fixture.entries){
      final hits=(entry.value as List).map((x)=>Hit.fromJson(Map<String,dynamic>.from(x as Map))).toList();
      final rows=mergeHits(hits,entry.key as String)['artists']!;
      expect(rows.length,1);
      expect((rows.single['links'] as Map).keys,containsAll(platforms));
      expect(urls(rows),hits.where((h)=>h.kind=='artists').map((h)=>h.url).toSet());
      if(entry.key=='Reza Pishro'){
        expect(rows.single['match_status'],'possible_profiles');
        expect((rows.single['alternatives'] as Map)['Spotify'],hasLength(1));
        expect(rows.single['profiles'],isNotEmpty);
      }
    }
  });
  Hit artist(String p,String id,{bool tentative=false,String name='Same Name',int rank=0})=>Hit(kind:'artists',platform:p,id:id,title:name,url:'https://example.test/$p/$id',tentative:tentative,rank:rank);
  Hit work(String p,String id,String name,String owner)=>Hit(kind:'albums',platform:p,id:id,title:name,url:'https://example.test/$p/$id',artists:['Same Name'],artistIds:{'Same Name':owner});
  test('Shared works select the right Spotify profile even when another ranks first',(){
    final hits=[artist('YM','ym'),artist('Spotify','wrong'),artist('Spotify','right',rank:1),
      work('YM','a','First','ym'),work('Spotify','b','First','right'),
      work('YM','c','Second','ym'),work('Spotify','d','Second','right')];
    final rows=mergeHits(hits,'Same Name')['artists']!;
    expect(rows.length,1);
    expect((rows.single['links'] as Map)['Spotify'],'https://example.test/Spotify/right');
    expect((rows.single['alternatives'] as Map)['Spotify'],['https://example.test/Spotify/wrong']);
    expect(rows.single['match_status'],'possible_profiles');
    expect((rows.single['profiles'] as List).any((r)=>(r['links'] as Map).length==2),true);
    expect(mergeHits(hits.reversed.toList(),'Same Name')['artists'],rows);
  });
  test('Same-name artists without shared works are not collapsed',(){
    final rows=mergeHits([artist('YM','ym'),artist('Spotify','one'),artist('Spotify','two')],'Same Name')['artists']!;
    expect(rows.length,3);
    expect(rows.every((r)=>!r.containsKey('match_status')),true);
  });
  test('Tentative homonyms do not block matching trusted profiles',(){
    final hits=[artist('YM','ym'),artist('Spotify','sp'),artist('SC','real'),artist('SC','fan',tentative:true)];
    final rows=mergeHits(hits,'Same Name')['artists']!;
    expect(rows.length,1);expect((rows.single['links'] as Map).length,3);
    final debug=mergeHits(hits,'Same Name',includeCandidates:true)['artists']!;
    expect(debug.length,2);expect(debug.any((r)=>r['candidate']==true),true);
  });
  test('Repeated releases of one title are not two independent works',(){
    final hits=[artist('YM','ym'),artist('Spotify','one'),artist('Spotify','two'),
      work('YM','a','First','ym'),work('Spotify','b','First','one'),
      work('YM','c','First','ym'),work('Spotify','d','First','one')];
    expect(mergeHits(hits,'Same Name')['artists']!.length,3);
  });

}
