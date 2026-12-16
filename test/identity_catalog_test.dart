import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';

class PageMock implements DetailProvider,IdentitySearchProvider {
  @override final String platform;
  final Map<String,SourceDetail> pages;
  final List<Hit> candidates;
  final List<MusicKind> queries=[];
  final List<String> queryTexts=[];
  final Map<String,List<Hit>> byQuery;
  final List<String> fetched=[];
  int broadSearches=0;
  PageMock(this.platform,this.pages,{this.candidates=const [],this.byQuery=const {}});
  @override Future<ProviderResult> search(String q,{int limit=10})async{broadSearches++;throw StateError('Unexpected broad search');}
  @override Future<ProviderResult> searchIdentity(MusicKind kind,String query,{int limit=10})async{queries.add(kind);queryTexts.add(query);return ProviderResult(byQuery[query]??candidates);}
  @override Future<SourceDetail> fetchDetail(MusicItem item,String url,DetailOptions options)async{fetched.add(url);final x=pages[url];if(x==null)throw StateError('Missing page');return x;}
  @override void close(){}
}
class EnrichedPageMock extends PageMock implements IncrementalDetailProvider {
  final SourceDetail expanded;
  EnrichedPageMock(SourceDetail preview, this.expanded)
      : super('YM', {preview.root.url: preview});

  @override
  Future<SourceDetail> extendDetail(MusicItem item, String url,
      DetailOptions options, SourceDetail previous) async => expanded;
}
class DirectEvidenceMock extends PageMock implements ArtistEvidenceProvider {
  final SourceDetail evidence;
  final List<String> probes = [];
  DirectEvidenceMock(Map<String, SourceDetail> previews, this.evidence, List<Hit> candidates)
      : super('YM', previews, candidates: candidates);

  @override
  Future<SourceDetail> fetchArtistEvidence(MusicItem item, String url, DetailOptions options) async {
    probes.add(url);
    expect(options.trackLimit, 40);
    if (url == evidence.root.url) return evidence;
    return pages[url]!;
  }
}

class OwnerMock extends PageMock implements VideoOwnerProvider {
  final Map<String,Hit> videos;
  final List<String> lookups=[];
  OwnerMock(Map<String,SourceDetail> pages,this.videos,{List<Hit> candidates=const []}):super('Y',pages,candidates:candidates);
  @override Future<Hit> lookupVideo(String videoId)async{lookups.add(videoId);return videos[videoId]!;}
}
Hit root(String platform,String kind,String id,{String title='Artist',List<String> artists=const [],String shared=''})=>Hit(kind:kind,platform:platform,id:id,title:title,url:'https://example.invalid/$platform/$id',artists:artists,youtubeId:shared);
Hit track(String platform,String id,String title,{String shared='',String channel='',int duration=180000})=>Hit(kind:'tracks',platform:platform,id:id,title:title,url:'https://example.invalid/$platform/$id',artists:const ['Artist'],durationMs:duration,youtubeId:shared,channelId:channel);
MusicItem selected(Hit h)=>MusicItem(kind:MusicKind.values.firstWhere((k)=>k.plural==h.kind),name:h.title,artists:h.artists,links:{h.platform:h.url});
void main(){
  test('A release-only SoundCloud profile can prove other enabled catalogs', () async {
    const profileUrl = 'https://soundcloud.com/artist';
    const releaseUrl = '$profileUrl/release';
    const profile = {'id': 101, 'kind': 'user', 'username': 'Artist',
      'permalink_url': profileUrl, 'track_count': 0};
    const release = {'id': 201, 'kind': 'playlist', 'title': 'Release',
      'permalink_url': releaseUrl, 'is_album': true, 'user': profile};
    var releaseReads = 0;
    final sc = SoundCloudProvider(client: MockClient((request) async {
      final uri = request.url;
      if (uri.host == 'soundcloud.com') {
        return http.Response('<script src="https://a-v2.sndcdn.com/fixture.js"></script>', 200);
      }
      if (uri.host == 'a-v2.sndcdn.com') {
        return http.Response('client_id:"00000000000000000000000000000000"', 200);
      }
      expect(uri.host, 'api-v2.soundcloud.com');
      final Object response;
      switch ((uri.path, uri.queryParameters['url'])) {
        case ('/resolve', profileUrl):
          response = profile;
        case ('/users/101/tracks', _):
          response = {'collection': []};
        case ('/users/101/playlists', _):
          response = {'collection': [release]};
        case ('/resolve', releaseUrl):
          releaseReads++;
          response = {...release, 'track_count': 2, 'tracks': [
            for (final (id, title) in [(301, 'First'), (302, 'Second')])
              {'id': id, 'kind': 'track', 'title': title, 'user': profile,
                'permalink_url': '$profileUrl/$id', 'duration': 180000,
                'publisher_metadata': {'artist': 'Artist'}},
          ]};
        default:
          fail('Unexpected SoundCloud endpoint ${uri.path}');
      }
      return http.Response(jsonEncode(response), 200);
    }));
    final sp = root('Spotify', 'artists', 'official');
    final spotify = PageMock('Spotify', {sp.url: SourceDetail(sp, children: [
      track('Spotify', 'sp-1', 'First'), track('Spotify', 'sp-2', 'Second'),
      track('Spotify', 'sp-3', 'Other release track'),
    ])});
    final engine = UnifiedMusicSearch(providers: [sc, spotify]);
    addTearDown(engine.close);
    final artist = MusicItem(kind: MusicKind.artist, name: 'Artist',
        links: {'SC': profileUrl, 'Spotify': sp.url},
        source: {'profile_selection': 'search_group'});
    final identity = await engine.resolveIdentity(artist, searchKnownProviders: false);
    expect(identity.links, artist.links);
    expect(identity.pages.singleWhere((p) => p.root.platform == 'Spotify').sharedWorks,
        ['first', 'second']);
    expect(releaseReads, 1);
    final catalog = await engine.fetchArtistCatalog(identity);
    expect(catalog.tracks.any((row) => row.links.containsKey('SC')), isTrue);
    expect(catalog.tracks.any((row) => row.name == 'Other release track'), isTrue);
    expect(releaseReads, lessThanOrEqualTo(2));
  });
  test('Search grouping cannot confirm an unrelated same-name page', () async {
    final ym = root('YM', 'artists', 'first');
    final sp = root('Spotify', 'artists', 'homonym');
    final searchRow = MusicItem.fromRow(MusicKind.artist, {
      'name': 'Artist',
      'profile_selection': 'search_group',
      'links': {'YM': ym.url, 'Spotify': sp.url},
    });
    final resolver = IdentityResolver([
      PageMock('YM', {ym.url: SourceDetail(ym)}),
      PageMock('Spotify', {sp.url: SourceDetail(sp)}),
    ]);
    final result = await resolver.resolve(searchRow);
    expect(result.links, {'YM': ym.url});
    expect(result.unresolved['Spotify']!.single['reason'],
        'insufficient_page_evidence');
  });
  test('Artist proof keeps original owner IDs during section enrichment', () async {
    const topicId = 'UCedvOgsKFzcK3hA5taf3KoQ';
    const channelId = 'UC20vb-R_px4CguHzzBPhoyQ';
    final ym = root('YM', 'artists', topicId, shared: topicId);
    final sp = root('Spotify', 'artists', 'spotify');
    final channel = root('Y', 'artists', channelId, title: 'ArtistVEVO', shared: channelId);
    final videos = [
      track('YM', 'eJO5HU_7_1w', 'First', shared: 'eJO5HU_7_1w'),
      track('YM', 'D4hAVemuQXY', 'Second', shared: 'D4hAVemuQXY'),
    ];
    final music = [track('YM', 'audio-one', 'First'), track('YM', 'audio-two', 'Second')];
    final spotify = [track('Spotify', 'sp-one', 'First'), track('Spotify', 'sp-two', 'Second')];
    final yt = OwnerMock({
      'https://www.youtube.com/channel/$channelId': SourceDetail(channel),
    }, {
      for (final video in videos)
        video.id: track('Y', video.id, video.title, shared: video.id, channel: channelId)
            .copyWith(artists: ['ArtistVEVO']),
    });
    final resolver = IdentityResolver([
      EnrichedPageMock(SourceDetail(ym, children: videos),
          SourceDetail(ym, children: music)),
      PageMock('Spotify', {sp.url: SourceDetail(sp, children: spotify)}),
      yt,
    ]);
    final result = await resolver.resolve(MusicItem.fromRow(MusicKind.artist, {
      'name': 'Artist', 'profile_selection': 'search_group',
      'links': {'YM': ym.url, 'Spotify': sp.url},
    }));
    expect(result.links, {'YM': ym.url, 'Spotify': sp.url, 'Y': channel.url});
    expect(yt.lookups, unorderedEquals(videos.map((video) => video.id)));
  });
  test('VEVO channel requires distinct exact YM video owner IDs; raw publishing name is retained',()async{
    const topic='UCaaaaaaaaaaaaaaaaaaaaaa',vevo='UCbbbbbbbbbbbbbbbbbbbbbb';
    final a=root('YM','artists',topic,shared:topic),b=root('Y','artists',vevo,title:'ArtistVEVO',shared:vevo);
    final first=track('YM','abcdefghijk','First',shared:'abcdefghijk'),second=track('YM','abcdefghijl','Second',shared:'abcdefghijl');
    Hit owner(Hit h)=>track('Y',h.id,h.title,shared:h.id,channel:vevo).copyWith(artists:['ArtistVEVO']);
    final rare=track('Y','abcdefghijm','ArtistVEVO - Rare',shared:'abcdefghijm',channel:vevo).copyWith(artists:['ArtistVEVO']);
    final ym=PageMock('YM',{a.url:SourceDetail(a,children:[first,second])});
    final url='https://www.youtube.com/channel/$vevo';
    final yt=OwnerMock({url:SourceDetail(b,children:[owner(first),owner(second),rare])},{first.id:owner(first),second.id:owner(second)});
    final e=UnifiedMusicSearch(providers:[ym,yt]);try{
      final i=await e.resolveIdentity(selected(a));
      final page=i.pages.singleWhere((p)=>p.root.id==vevo);
      expect(page.root.title,'ArtistVEVO');expect(page.sharedWorks.toSet(),{first.id,second.id});
      final d=await e.fetchArtistCatalog(i);final row=d.tracks.singleWhere((t)=>t.name=='Rare');
      expect(row.artists,['Artist']);expect(d.sources['Y:$vevo']!.children.last.artists,['ArtistVEVO']);
      expect(yt.queries,[MusicKind.artist]);expect(yt.broadSearches,0);
      // An identical-looking publishing name alone, or one observed owner,
      // must not be promoted to a channel identity.
      final weak=OwnerMock({url:SourceDetail(b)}, {first.id:owner(first)},candidates:[b]);
      final resolver=IdentityResolver([ym,weak]);
      final rejected=await resolver.resolve(selected(a));
      expect(rejected.pages.any((p)=>p.root.id==vevo),false);weak.close();
    }finally{e.close();}
  });
  test('Missing artist profile retries observed alternate script only; verifies actual shared tracks',()async{
    final a=root('YM','artists','a',title:'یاس'),b=root('Spotify','artists','b',title:'Yas'),bad=root('Spotify','artists','bad',title:'Yas');
    final ym=PageMock('YM',{a.url:SourceDetail(a,children:[track('YM','1','First').copyWith(artists:['یاس']),track('YM','2','Second').copyWith(artists:['یاس'])])});
    final sp=PageMock('Spotify',{b.url:SourceDetail(b,children:[track('Spotify','3','First').copyWith(artists:['Yas']),track('Spotify','4','Second').copyWith(artists:['Yas'])]),bad.url:SourceDetail(bad,children:[track('Spotify','5','Other').copyWith(artists:['Yas'])])},byQuery:{'Yas':[],'یاس':[bad,b]});
    final e=UnifiedMusicSearch(providers:[ym,sp]);try{
      final i=await e.resolveIdentity(MusicItem(kind:MusicKind.artist,name:'Yas',links:{'YM':a.url}));
      expect(sp.queryTexts,['Yas','یاس']);expect(i.links['Spotify'],b.url);expect(i.unresolved['Spotify']!.single['url'],bad.url);
      final reports=i.providers['Spotify']!['identity_queries'] as List;expect(reports.length,2);expect(reports.first['eligible_hits'],0);expect(reports.last['eligible_hits'],2);
      await e.fetchArtistCatalog(i);expect(sp.queryTexts.length,2);expect(sp.broadSearches,0);
    }finally{e.close();}
  });
  test('Proven channel spelling triggers one bounded artist retry', () async {
    const topic = 'UCRyLZKf3KdF8AZ6TTxSiB3Q';
    const channel = 'UC5gx0Pyl3UZ9YztuoZ-jFAQ';
    final ymRoot = root('YM', 'artists', topic, title: 'یاس', shared: topic);
    final yRoot = root('Y', 'artists', channel, title: 'YAS', shared: channel);
    final scRoot = root('SC', 'artists', '2040725', title: 'YAS');
    final homonym = root('SC', 'artists', 'homonym', title: 'یاس');
    final ymTracks = [
      track('YM', 'sUCzMwOhL10', 'First', shared: 'sUCzMwOhL10'),
      track('YM', 'XYmM78MGh60', 'Second', shared: 'XYmM78MGh60'),
    ].map((hit) => hit.copyWith(artists: ['یاس'])).toList();
    final owners = {
      for (final hit in ymTracks)
        hit.id: track('Y', hit.id, hit.title, shared: hit.id, channel: channel)
            .copyWith(artists: ['YAS']),
    };
    final yt = OwnerMock({
      'https://www.youtube.com/channel/$channel': SourceDetail(yRoot),
    }, owners);
    final ym = PageMock('YM', {ymRoot.url: SourceDetail(ymRoot, children: ymTracks)});
    final sc = PageMock('SC', {
      homonym.url: SourceDetail(homonym),
      scRoot.url: SourceDetail(scRoot, children: [
        track('SC', 'one', 'First').copyWith(artists: ['YAS']),
        track('SC', 'two', 'Second').copyWith(artists: ['YAS']),
      ]),
    }, byQuery: {'یاس': [homonym], 'YAS': [scRoot]});

    final result = await IdentityResolver([ym, yt, sc]).resolve(selected(ymRoot));
    expect(sc.queryTexts, ['یاس', 'YAS']);
    expect(result.links['SC'], scRoot.url);
    expect(result.providers['SC']!['identity_queries'], hasLength(2));
    expect(sc.broadSearches, 0);
  });
  test('Identity-first retains Topic and independently proven channel; catalog makes no search',()async{
    const topic='UCaaaaaaaaaaaaaaaaaaaaaa',official='UCbbbbbbbbbbbbbbbbbbbbbb',fan='UCcccccccccccccccccccccc';
    final a=root('YM','artists',topic,shared:topic),alias=root('Y','artists',topic,shared:topic),b=root('Y','artists',official,shared:official),bad=root('Y','artists',fan,shared:fan);
    final first=track('YM','abcdefghijk','First',shared:'abcdefghijk'),second=track('YM','abcdefghijl','Second',shared:'abcdefghijl');
    final x=track('Y',first.id,'First',shared:first.id,channel:official),y=track('Y',second.id,'Second',shared:second.id,channel:official),rare=track('Y','abcdefghijm','Rare',shared:'abcdefghijm',channel:official);
    final fake1=track('Y','abcdefghijn','First',shared:'abcdefghijn',channel:fan),fake2=track('Y','abcdefghijo','Second',shared:'abcdefghijo',channel:fan);
    final ym=PageMock('YM',{a.url:SourceDetail(a,children:[first,second])});
    final yt=PageMock('Y',{alias.url:SourceDetail(alias),b.url:SourceDetail(b,children:[x,y,rare]),bad.url:SourceDetail(bad,children:[fake1,fake2])},candidates:[b,bad]);
    final engine=UnifiedMusicSearch(providers:[ym,yt]);try{
      final identity=await engine.resolveIdentity(MusicItem(kind:MusicKind.artist,name:'Artist',links:{'YM':a.url,'Y':alias.url}));
      expect(identity.pages.length,3);expect(identity.links['Y'],b.url);expect(identity.pages.where((p)=>p.root.platform=='Y').length,2);expect(identity.unresolved['Y']!.single['url'],bad.url);expect(yt.queries,[MusicKind.artist]);
      final result=await engine.fetchArtistCatalog(identity);expect(result.tracks.map((t)=>t.name).toSet(),{'First','Second','Rare'});expect(result.sources.length,3);expect(result.providers['Y']!['direct_hits'],3);expect(yt.queries,[MusicKind.artist]);expect(ym.broadSearches+yt.broadSearches,0);
    }finally{engine.close();}
  });
  test('Load More leaves an empty shared-ID alias unfetched', () async {
    const topic = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    final primary = root('YM', 'artists', topic, shared: topic);
    final alias = root('Y', 'artists', topic, shared: topic);
    final ym = PageMock('YM', {primary.url: SourceDetail(primary)});
    final yt = PageMock('Y', {alias.url: SourceDetail(alias)});
    final engine = UnifiedMusicSearch(providers: [ym, yt]);
    addTearDown(engine.close);
    final identity = await engine.resolveIdentity(MusicItem(
      kind: MusicKind.artist,
      name: 'Artist',
      links: {'YM': primary.url, 'Y': alias.url},
    ), resolveMissing: false);
    expect(identity.pages.singleWhere((page) => page.root.platform == 'Y').evidence,
        'shared_youtube_resource');
    final before = await engine.fetchArtistCatalog(identity);
    final calls = yt.fetched.length;
    final after = await engine.loadMoreCatalog(before,
        options: const DetailOptions(trackLimit: 200));
    expect(yt.fetched, hasLength(calls));
    expect(after.providers['Y']!['status'], 'partial');
  });
  test('Known video ownership resolves channel even when upload fetch fails; no invented tracks',()async{
    const topic='UCaaaaaaaaaaaaaaaaaaaaaa',official='UCbbbbbbbbbbbbbbbbbbbbbb';
    final a=root('YM','artists',topic,shared:topic),b=root('Y','artists',official,shared:official);
    final first=track('YM','abcdefghijk','First',shared:'abcdefghijk'),second=track('YM','abcdefghijl','Second',shared:'abcdefghijl');
    final ym=PageMock('YM',{a.url:SourceDetail(a,children:[first,second])});
    final yt=OwnerMock({'https://www.youtube.com/channel/$official':SourceDetail(b,warnings:{'uploads':'failed'})},{first.id:track('Y',first.id,'First',shared:first.id,channel:official),second.id:track('Y',second.id,'Second',shared:second.id,channel:official)});
    final engine=UnifiedMusicSearch(providers:[ym,yt]);try{
      final i=await engine.resolveIdentity(selected(a));expect(i.links['Y'],b.url);expect(i.pages.singleWhere((x)=>x.root.platform=='Y').evidence,'shared_channel_videos');expect(yt.lookups.length,2);
      final d=await engine.fetchArtistCatalog(i);expect(d.providers['Y']!['direct_hits'],0);expect(d.providers['Y']!['status'],'partial');expect(d.tracks.every((t)=>((t.source['link_provenance'] as Map)['Y'])=='shared_id_alias'),true);
    }finally{engine.close();}
  });
  test('Empty independently proven channel is retried directly on first catalog fetch',()async{
    const topic='UCaaaaaaaaaaaaaaaaaaaaaa',official='UCbbbbbbbbbbbbbbbbbbbbbb';
    final a=root('YM','artists',topic,shared:topic),b=root('Y','artists',official,shared:official);
    final one=track('YM','abcdefghijk','First',shared:'abcdefghijk'),two=track('YM','abcdefghijl','Second',shared:'abcdefghijl');
    final rare=track('Y','abcdefghijm','Rare',shared:'abcdefghijm',channel:official);
    final url='https://www.youtube.com/channel/$official';
    final ym=PageMock('YM',{a.url:SourceDetail(a,children:[one,two])});
    final yt=OwnerMock({url:SourceDetail(b,warnings:{'channel_page':'TransientFailureException'})},{one.id:track('Y',one.id,'First',shared:one.id,channel:official),two.id:track('Y',two.id,'Second',shared:two.id,channel:official)});
    final e=UnifiedMusicSearch(providers:[ym,yt]);try{
      final i=await e.resolveIdentity(selected(a));
      final page=i.pages.singleWhere((p)=>p.root.id==official);
      expect(page.evidence,'shared_channel_videos');expect(page.hasCatalog,false);
      final before=yt.fetched.length;
      // Identity holds an empty snapshot, but the exact channel recovers.
      yt.pages[url]=SourceDetail(b,children:[rare]);
      yt.pages[b.url]=SourceDetail(b,children:[rare]);
      final d=await e.fetchArtistCatalog(i,options:const DetailOptions(trackLimit:200));
      expect(yt.fetched.length,before+1);
      expect(d.providers['Y']!['direct_hits'],1);
      expect((d.providers['Y']!['pages'] as Map)[official]['reused_sample'],false);
      expect(d.tracks.any((t)=>t.name=='Rare'),true);
      expect(yt.queries,[MusicKind.artist]);expect(yt.broadSearches,0);
    }finally{e.close();}
  });
  test('Artist-page tentative video IDs prove channel ownership, not title-only copies',()async{
    const topic='UCaaaaaaaaaaaaaaaaaaaaaa',official='UCbbbbbbbbbbbbbbbbbbbbbb',fan='UCcccccccccccccccccccccc';
    final a=root('YM','artists',topic,shared:topic),alias=root('Y','artists',topic,shared:topic),b=root('Y','artists',official,shared:official),bad=root('Y','artists',fan,shared:fan);
    final one=track('YM','abcdefghijk','First',shared:'abcdefghijk').copyWith(tentative:true),two=track('YM','abcdefghijl','Second',shared:'abcdefghijl').copyWith(tentative:true);
    final x=track('Y',one.id,'First',shared:one.id,channel:official),y=track('Y',two.id,'Second',shared:two.id,channel:official),rare=track('Y','abcdefghijm','Rare',shared:'abcdefghijm',channel:official);
    final wrongOwner=track('Y',one.id,'First',shared:one.id,channel:official),copy=track('Y','abcdefghijn','Second',shared:'abcdefghijn',channel:fan);
    final ym=PageMock('YM',{a.url:SourceDetail(a,children:[one,two])});
    final yt=PageMock('Y',{alias.url:SourceDetail(alias),b.url:SourceDetail(b,children:[x,y,rare]),bad.url:SourceDetail(bad,children:[wrongOwner,copy])},candidates:[bad,b]);
    final e=UnifiedMusicSearch(providers:[ym,yt]);try{
      final i=await e.resolveIdentity(MusicItem(kind:MusicKind.artist,name:'Artist',links:{'YM':a.url,'Y':alias.url}));
      expect(i.links['Y'],b.url);expect(i.pages.singleWhere((p)=>p.root.id==official).sharedWorks.toSet(),{one.id,two.id});expect(i.unresolved['Y']!.single['url'],bad.url);
      final evidence=i.providers['Y']!['channel_evidence'] as List;expect(evidence.where((x)=>x['channel_id']==fan).single['distinct_evidence_ids'],0);
      final d=await e.fetchArtistCatalog(i);expect(d.tracks.any((t)=>t.name=='Rare'),true);expect(yt.queries,[MusicKind.artist]);expect(yt.broadSearches,0);
    }finally{e.close();}
  });
  test('Owner probes prioritize tentative artist-page video rows over audio rows',()async{
    const topic='UCaaaaaaaaaaaaaaaaaaaaaa',official='UCbbbbbbbbbbbbbbbbbbbbbb';
    final a=root('YM','artists',topic,shared:topic),b=root('Y','artists',official,shared:official);
    final audio=[for(var n=0;n<4;n++)track('YM','abcdefghij$n','Audio $n',shared:'abcdefghij$n')];
    final one=track('YM','abcdefghijk','First',shared:'abcdefghijk').copyWith(tentative:true),two=track('YM','abcdefghijl','Second',shared:'abcdefghijl').copyWith(tentative:true);
    final ym=PageMock('YM',{a.url:SourceDetail(a,children:[...audio,one,two])});
    final yt=OwnerMock({'https://www.youtube.com/channel/$official':SourceDetail(b,warnings:{'uploads':'failed'})},{for(final h in audio)h.id:track('Y',h.id,h.title,shared:h.id,channel:topic),one.id:track('Y',one.id,one.title,shared:one.id,channel:official),two.id:track('Y',two.id,two.title,shared:two.id,channel:official)});
    final e=UnifiedMusicSearch(providers:[ym,yt]);try{
      final i=await e.resolveIdentity(selected(a));expect(yt.lookups.take(2).toSet(),{one.id,two.id});expect(i.links['Y'],b.url);expect(i.pages.singleWhere((p)=>p.root.id==official).sharedWorks.toSet(),{one.id,two.id});
    }finally{e.close();}
  });
  test('a SoundCloud-only selection corroborates YM using its bounded direct Songs probe', () async {
    final sc = root('SC', 'artists', 'selected');
    final ym = root('YM', 'artists', 'candidate');
    final unrelated = root('YM', 'artists', 'homonym');
    final preview = [
      for (final (index, title) in ['First', 'Second'].indexed)
        Hit(kind: 'tracks', platform: 'YM', id: 'ym-$index', title: title,
            url: 'https://example.invalid/YM/$index', artists: ['Artist']),
    ];
    final songs = preview.map((hit) => hit.copyWith(durationMs: 180000)).toList();
    final shortPage = SourceDetail(ym, children: preview);
    final provider = DirectEvidenceMock({
      ym.url: shortPage,
      unrelated.url: SourceDetail(unrelated, children: [
        track('YM', 'different', 'First', duration: 240000),
        track('YM', 'other', 'Second', duration: 240000),
      ]),
    }, SourceDetail(ym, children: songs), [unrelated, ym]);
    final soundCloud = PageMock('SC', {sc.url: SourceDetail(sc, children: [
      track('SC', '1', 'First'), track('SC', '2', 'Second'),
    ])});
    final engine = UnifiedMusicSearch(providers: [provider, soundCloud]);
    addTearDown(engine.close);
    final item = MusicItem(kind: MusicKind.artist, name: 'Artist',
        links: {'SC': sc.url}, source: {'profile_selection': 'search_group'});
    final resolved = await engine.resolveIdentity(item, searchKnownProviders: false);
    expect(resolved.links, {'YM': ym.url, 'SC': sc.url});
    expect(provider.probes, containsAll([ym.url, unrelated.url]));
    expect(resolved.pages.first.sharedWorks, ['first', 'second']);
    expect(resolved.unresolved['YM']!.single['url'], unrelated.url);
    expect(provider.broadSearches, 0);
    expect(soundCloud.queries, isEmpty);
  });
  test('Missing profile search accepts shared works, rejects a same-name profile',()async{
    final a=root('YM','artists','a'),b=root('Spotify','artists','b'),bad=root('Spotify','artists','bad');
    final ym=PageMock('YM',{a.url:SourceDetail(a,children:[track('YM','1','First'),track('YM','2','Second')])});
    final sp=PageMock('Spotify',{b.url:SourceDetail(b,children:[track('Spotify','3','First'),track('Spotify','4','Second')]),bad.url:SourceDetail(bad,children:[track('Spotify','5','Other')])},candidates:[bad,b]);
    final e=UnifiedMusicSearch(providers:[ym,sp]);try{final i=await e.resolveIdentity(selected(a));expect(i.links['Spotify'],b.url);expect(i.unresolved['Spotify']!.single['url'],bad.url);expect(sp.queries,[MusicKind.artist]);final d=await e.fetchArtistCatalog(i);expect(d.tracks.length,2);expect(sp.queries.length,1);}finally{e.close();}
  });
  test('Album identity resolves matching tracklist, preserves order and reuses sample',()async{
    final a=root('YM','albums','a',title:'Release',artists:['Artist']),b=root('SC','albums','b',title:'Release',artists:['Artist']);
    final ym=PageMock('YM',{a.url:SourceDetail(a,children:[track('YM','1','Zeta'),track('YM','2','Alpha')])});
    final sc=PageMock('SC',{b.url:SourceDetail(b,children:[track('SC','3','Zeta'),track('SC','4','Alpha')])},candidates:[b]);
    final e=UnifiedMusicSearch(providers:[ym,sc]);try{final i=await e.resolveIdentity(selected(a));expect(i.links['SC'],b.url);expect(sc.queries,[MusicKind.album]);final d=await e.fetchAlbumTracks(i);expect(d.tracks.map((t)=>t.name),['Zeta','Alpha']);expect(d.tracks.every((t)=>t.links.length==2),true);expect(ym.fetched.length,1);expect(sc.fetched.length,1);expect(sc.queries.length,1);}finally{e.close();}
  });
  test('Parvaz restores omitted guest credits only on an aligned release', () async {
    final fixture = (jsonDecode(File('fixtures/v040_parvaz_tracks.json').readAsStringSync()) as List)
        .map((value) => Hit.fromJson(Json.from(value as Map))).toList();
    final pages = <ResolvedPage>[];
    for (final platform in ['YM', 'Spotify', 'SC']) {
      final original = fixture.where((hit) => hit.platform == platform);
      final tracks = original.map((hit) => platform == 'SC'
          ? hit.copyWith(title: hit.title.split(' (feat.').first)
          : hit).toList();
      final album = root(platform, 'albums', 'parvaz', title: 'Parvaz', artists: ['Reza Pishro']);
      pages.add(ResolvedPage(SourceDetail(album, children: tracks), 'selected_page'));
    }
    final selection = selected(pages.first.root);
    final fetcher = CatalogFetcher([]);
    final preview = await fetcher.fetch(
      ResolvedIdentity(selection, pages, {}, {}, 0),
      previewOnly: true,
    );
    expect(preview.tracks, hasLength(15));
    expect(preview.tracks.every((track) => track.links.keys.toSet().containsAll(platforms)), isTrue);
    expect(preview.tracks[2].name, startsWith('Khakestari'));
    expect(preview.tracks[13].name, startsWith('Avaz Shode'));
    expect(preview.results['alternate_tracks'], isNull);
    expect(preview.sources['SC:parvaz']!.children[2].title, 'Khakestari');

    final sc = pages.removeLast();
    final modified = [...sc.sample.children];
    modified[2] = modified[2].copyWith(durationMs: 123000);
    pages.add(ResolvedPage(SourceDetail(sc.root, children: modified), 'selected_page'));
    final alternate = await fetcher.fetch(
      ResolvedIdentity(selection, pages, {}, {}, 0), previewOnly: true,
    );
    expect(alternate.tracks, hasLength(15));
    expect(alternate.results['alternate_tracks']!.expand((row) => (row['links'] as Map).values),
        contains(modified[2].url));
    expect(alternate.tracks[2].links.containsKey('SC'), isFalse);
  });
  test('An album retains repeated positions for the same recording', () async {
    final album = root('Spotify', 'albums', 'a', title: 'Release', artists: ['Artist']);
    final first = track('Spotify', 'one', 'First');
    final second = track('Spotify', 'two', 'Second');
    final provider = PageMock('Spotify', {
      album.url: SourceDetail(album, children: [first, second, first]),
    });
    final engine = UnifiedMusicSearch(providers: [provider]);
    addTearDown(engine.close);

    final identity = await engine.resolveIdentity(selected(album));
    final details = await engine.fetchAlbumTracks(identity);
    expect(details.tracks.map((row) => row.name), ['First', 'Second', 'First']);
    expect(details.tracks.first.links, details.tracks.last.links);
  });
  test('Known album detail caps snapshots and expands repeated slots without another fetch', () async {
    final album = root('Spotify', 'albums', 'a', title: 'Release', artists: ['Artist']);
    final first = track('Spotify', 'one', 'First');
    final second = track('Spotify', 'two', 'Second');
    final sample = SourceDetail(album.copyWith(releaseTracks: [first, second, first]));
    final provider = PageMock('Spotify', {});
    final engine = UnifiedMusicSearch(providers: [provider]);
    addTearDown(engine.close);
    final identity = await engine.resolveIdentity(selected(album),
        knownAlbumDetails: {album.url: sample});
    final counts = <int>[];
    final initial = await engine.fetchAlbumTracks(identity,
        options: const DetailOptions(trackLimit: 1),
        onUpdate: (snapshot) => counts.add(snapshot.tracks.length));
    expect(counts, everyElement(1));
    final more = await engine.loadMoreCatalog(initial, options: const DetailOptions(trackLimit: 3));
    expect(more.tracks.map((row) => row.name), ['First', 'Second', 'First']);
    expect(provider.fetched, isEmpty);
    expect(provider.queries, isEmpty);
  });
  test('Track identity rejects same name with different duration',()async{
    final a=track('YM','a','Song'),b=track('Spotify','b','Song',duration:180500),bad=track('Spotify','bad','Song',duration:240000);
    final ym=PageMock('YM',{a.url:SourceDetail(a)}),sp=PageMock('Spotify',{b.url:SourceDetail(b),bad.url:SourceDetail(bad)},candidates:[b,bad]);
    final e=UnifiedMusicSearch(providers:[ym,sp]);try{final i=await e.resolveIdentity(selected(a));expect(i.links['Spotify'],b.url);expect(i.unresolved['Spotify']!.single['url'],bad.url);final d=await e.fetchTrackDetails(i);expect(d.sources.length,2);expect(sp.queries,[MusicKind.track]);expect(sp.fetched.length,2);}finally{e.close();}
  });
  test('A newly resolved track enables an exact shared YouTube page fetch', () async {
    const video = 'hj8CMtSSqgk';
    const youtubeUrl = 'https://www.youtube.com/watch?v=$video';
    final seed = track('Spotify', 'seed', 'Song');
    final music = track('YM', video, 'Song', shared: video);
    final youtube = track('Y', video, 'Song', shared: video).copyWith(url: youtubeUrl);
    final sp = PageMock('Spotify', {seed.url: SourceDetail(seed)});
    final ym = PageMock('YM', {music.url: SourceDetail(music)}, candidates: [music]);
    final yt = PageMock('Y', {youtubeUrl: SourceDetail(youtube)});
    final engine = UnifiedMusicSearch(providers: [sp, ym, yt]);
    addTearDown(engine.close);

    final identity = await engine.resolveIdentity(selected(seed));
    expect(identity.links['Y'], youtubeUrl);
    expect(identity.pages.singleWhere((page) => page.root.platform == 'Y').evidence,
        'shared_youtube_resource');
    expect(yt.fetched, [youtubeUrl]);
    expect(yt.broadSearches, 0);
    await engine.fetchTrackDetails(identity);
    expect(yt.fetched, [youtubeUrl]);
  });
  test('Track selection prefers one proven ISRC over ambiguous metadata', () async {
    const isrc = 'USWB10300474';
    final seed = track('SC', 'seed', 'Numb').copyWith(isrc: isrc);
    final exact = track('Spotify', 'exact', 'Numb').copyWith(isrc: isrc);
    final ambiguous = track('Spotify', 'ambiguous', 'Numb');
    final sc = PageMock('SC', {seed.url: SourceDetail(seed)});
    final provider = PageMock('Spotify', {
      exact.url: SourceDetail(exact), ambiguous.url: SourceDetail(ambiguous),
    }, candidates: [ambiguous, exact]);
    final result = await IdentityResolver([sc, provider]).resolve(selected(seed));
    expect(result.links['Spotify'], exact.url);
    expect(result.pages.singleWhere((page) => page.root.id == exact.id).evidence,
        'recording_isrc');
  });

  test('Track selection keeps multiple YouTube metadata matches unresolved', () async {
    final seed = track('SC', 'seed', 'Numb');
    final first = track('Y', 'first', 'Numb');
    final second = track('Y', 'second', 'Numb');
    final sc = PageMock('SC', {seed.url: SourceDetail(seed)});
    final provider = PageMock('Y', {
      first.url: SourceDetail(first), second.url: SourceDetail(second),
    }, candidates: [first, second]);
    final result = await IdentityResolver([sc, provider]).resolve(selected(seed));
    expect(result.links.containsKey('Y'), false);
    expect(result.unresolved['Y'], hasLength(2));
  });
  test('Load More uses same identity, does not re-search or lose previous resources',()async{
    final a=root('YM','artists','a'),one=track('YM','1','First'),two=track('YM','2','Second');
    final mock=PageMock('YM',{a.url:SourceDetail(a,children:[one,two])});final e=UnifiedMusicSearch(providers:[mock]);try{final i=await e.resolveIdentity(selected(a));final before=await e.fetchArtistCatalog(i);mock.pages[a.url]=SourceDetail(a,children:[one]);final after=await e.loadMoreCatalog(before,options:const DetailOptions(trackLimit:200));expect(after.tracks.map((t)=>t.name).toSet(),{'First','Second'});expect(mock.queries,isEmpty);expect(identical(before.identity,after.identity),true);}finally{e.close();}
  });
  test('ID-only channel rows do not become independent named tracks; provenance is explicit',()async{
    const topic='UCaaaaaaaaaaaaaaaaaaaaaa',official='UCbbbbbbbbbbbbbbbbbbbbbb';
    final a=root('YM','artists',topic,shared:topic),b=root('Y','artists',official,shared:official);
    final one=track('YM','abcdefghijk','First',shared:'abcdefghijk'),two=track('YM','abcdefghijl','Second',shared:'abcdefghijl');
    Hit stub(String id)=>Hit(kind:'tracks',platform:'Y',id:id,title:'',url:'https://www.youtube.com/watch?v=$id',artists:['Artist'],youtubeId:id,channelId:official,tentative:true);
    final ym=PageMock('YM',{a.url:SourceDetail(a,children:[one,two])});
    final yt=PageMock('Y',{b.url:SourceDetail(b,children:[stub(one.id),stub(two.id),stub('abcdefghijm')])},candidates:[b]);
    final e=UnifiedMusicSearch(providers:[ym,yt]);try{
      final identity=await e.resolveIdentity(selected(a));final result=await e.fetchArtistCatalog(identity);
      expect(result.tracks.map((t)=>t.name).toSet(),{'First','Second'});
      expect(result.providers['Y']!['usable_video_metadata'],0);expect(result.providers['Y']!['incomplete_video_metadata'],3);
      expect(result.tracks.every((t)=>(t.source['link_provenance'] as Map)['Y']=='direct_id_only'),true);
    }finally{e.close();}
  });
  test('Cancelled identity does not access network',()async{
    final a=root('YM','artists','a');final p=PageMock('YM',{});final e=UnifiedMusicSearch(providers:[p]);try{await expectLater(e.resolveIdentity(selected(a),cancellation:CancellationToken()..cancel()),throwsA(isA<SearchCancelled>()));expect(p.fetched,isEmpty);}finally{e.close();}
  });
}
