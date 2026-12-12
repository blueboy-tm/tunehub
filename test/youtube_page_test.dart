import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_core/src/infrastructure/providers/youtube_page.dart';

const channel='UCaaaaaaaaaaaaaaaaaaaaaa';
Map<String,dynamic> card(String id,String title,String duration)=>{'richItemRenderer':{'content':{'videoRenderer':{'videoId':id,'title':{'runs':[{'text':title}]},'lengthText':{'simpleText':duration}}}}};
String page(List<dynamic> cards,{String owner=channel,String tab='/channel/$channel/videos'}){
  final data={'metadata':{'channelMetadataRenderer':{'externalId':owner,'title':'Artist'}},'contents':{'twoColumnBrowseResultsRenderer':{'tabs':[{'tabRenderer':{'selected':true,'endpoint':{'commandMetadata':{'webCommandMetadata':{'url':tab}}},'content':{'richGridRenderer':{'contents':cards}}}}]}}};
  return '<script>var ytInitialData = ${jsonEncode(data)};</script>';
}
// Synthetic fixtures based on current channel renderer shapes, not live HTML.
Map<String,dynamic> lockup(String id,String title,String duration,{String type='LOCKUP_CONTENT_TYPE_VIDEO',bool alternate=false})=>{
  'richItemRenderer':{'content':{'lockupViewModel':{
    'contentType':type,'contentId':id,
    'metadata':{'lockupMetadataViewModel':{'title':{'content':title}}},
    'contentImage':{'thumbnailViewModel':{'overlays':[
      if(alternate) {'thumbnailOverlayBadgeViewModel':{'thumbnailBadges':[{'thumbnailBadgeViewModel':{'text':duration}}]}}
      else {'thumbnailBottomOverlayViewModel':{'badges':[{'thumbnailBadgeViewModel':{'text':duration}}]}}
    ]}}
  }}}
};
void main(){
  test('Load More consumes buffered cards and then resumes its Videos cursor', () async {
    final methods = <String>[];
    var shouldThrottle = true;
    final provider = YouTubeProvider(webClientFactory: () => MockClient((request) async {
      methods.add(request.method);
      if (request.method == 'GET') {
        expect(request.url.path, '/channel/$channel/videos');
        final cursor = {'continuationItemRenderer': {'continuationEndpoint': {
          'continuationCommand': {'token': 'fixture-next'}
        }}};
        return http.Response(
          page([card('abcdefghijk', 'First', '3:00'),
                card('abcdefghijl', 'Second', '3:01'), cursor]) +
          '<script>ytcfg.set({"INNERTUBE_CONTEXT":{"client":{"clientName":"WEB",'
          '"clientVersion":"2.0"}}});</script>', 200);
      }
      expect(request.url.path, '/youtubei/v1/browse');
      expect(jsonDecode(request.body)['continuation'], 'fixture-next');
      if (shouldThrottle) return http.Response('', 429);
      return http.Response(jsonEncode({'onResponseReceivedActions': [
        {'appendContinuationItemsAction': {'continuationItems': [
          card('abcdefghijm', 'Third', '3:02')
        ]}}
      ]}), 200);
    }));
    addTearDown(provider.close);
    const url = 'https://www.youtube.com/channel/$channel';
    const root = Hit(kind: 'artists', platform: 'Y', id: channel, title: 'Artist', url: url);
    final item = MusicItem(kind: MusicKind.artist, name: 'Artist');
    final initial = await provider.extendDetail(item, url,
        const DetailOptions(trackLimit: 1), const SourceDetail(root));
    expect(initial.children.map((hit) => hit.id), ['abcdefghijk']);
    expect(jsonEncode(initial.toJson()), isNot(contains('fixture-next')));
    final buffered = await provider.extendDetail(item, url,
        const DetailOptions(trackLimit: 2), initial);
    expect(buffered.children.map((hit) => hit.id), ['abcdefghijk', 'abcdefghijl']);
    expect(methods, ['GET']);
    final limited = await provider.extendDetail(item, url,
        const DetailOptions(trackLimit: 3), buffered);
    expect(limited.children, hasLength(2));
    expect(limited.warnings['web_continuation'], 'HTTP 429');
    expect(methods, ['GET', 'POST']);
    shouldThrottle = false;
    final continued = await provider.extendDetail(item, url,
        const DetailOptions(trackLimit: 3), limited);
    expect(continued.children.map((hit) => hit.id), ['abcdefghijk', 'abcdefghijl', 'abcdefghijm']);
    expect(methods, ['GET', 'POST', 'POST']);
    final exhausted = await provider.extendDetail(item, url,
        const DetailOptions(trackLimit: 4), continued);
    expect(exhausted.children, hasLength(3));
    expect(exhausted.metadata['direct_web_exhausted'], true);
    expect(methods, ['GET', 'POST', 'POST']);
  });
  test('verified initial page exposes continuation, wrong tab does not',(){
    final cursor={'continuationItemRenderer':{'continuationEndpoint':{'continuationCommand':{'token':'next-page'}}}};
    String? next;
    final rows=parseYoutubeChannelVideos(page([lockup('abcdefghijk','Song','3:00'),cursor]),channel,'Artist',onContinuation:(v)=>next=v);
    expect(rows.single.id,'abcdefghijk');expect(next,'next-page');
    next=null;
    expect(parseYoutubeChannelVideos(page([cursor],tab:'/channel/$channel/shorts'),channel,'Artist',onContinuation:(v)=>next=v),isEmpty);expect(next,isNull);
  });
  test('continuation parses only direct appended cards and next token',(){
    final cursor={'continuationItemRenderer':{'continuationEndpoint':{'continuationCommand':{'token':'page-3'}}}};
    final response={'onResponseReceivedActions':[{'appendContinuationItemsAction':{'continuationItems':[
      lockup('abcdefghijk','Song','3:00'),card('abcdefghijl','Other','4:05'),
      {'richSectionRenderer':{'content':card('abcdefghijm','Unrelated','3:00')}},cursor
    ]}}]};
    String? next;final diagnostics=<String,dynamic>{};
    final rows=parseYoutubeChannelContinuation(response,channel,'Artist',diagnostics:diagnostics,onContinuation:(v)=>next=v);
    expect(rows.map((h)=>h.id),['abcdefghijk','abcdefghijl']);expect(rows.last.durationMs,245000);expect(next,'page-3');expect(diagnostics['usable_rows'],2);
    expect(parseYoutubeChannelContinuation({'recommendations':response},channel,'Artist'),isEmpty);
  });
  test('anonymous bootstrap requires actual page client context',(){
    final html='<script>ytcfg.set(${jsonEncode({'INNERTUBE_CONTEXT':{'client':{'clientName':'WEB','clientVersion':'2.0'},'user':{'secret':'ignore'}},'INNERTUBE_API_KEY':'public-example'})});</script>';
    final config=youtubeWebBootstrap(html)!;
    expect(config.context,{'client':{'clientName':'WEB','clientVersion':'2.0'}});expect(config.key,'public-example');expect(youtubeWebBootstrap('<html></html>'),isNull);
  });

  test('independent channel header requires actual matching ID',(){
    expect(youtubeChannelPageName(page([]),channel),'Artist');
    expect(youtubeChannelPageName(page([],owner:'UCbbbbbbbbbbbbbbbbbbbbbb'),channel),isNull);
    expect(youtubeChannelPageName('<html>unavailable</html>',channel),isNull);
  });
  test('direct Videos tab extracts title and duration; no search',(){
    final rows=parseYoutubeChannelVideos(page([card('abcdefghijk','Artist - Song | OFFICIAL TRACK','4:22'),card('abcdefghijl','Interview {"quoted"}','12:01')]),channel,'Artist');
    expect(rows.length,2);expect(rows.first.title,'Song');expect(rows.first.durationMs,262000);expect(rows.first.channelId,channel);expect(rows.first.tentative,false);expect(rows.last.tentative,true);expect(rows.every(hasVideoMetadata),true);
  });
  test('reject wrong owner and wrong tab',(){
    final cards=[card('abcdefghijk','Song','3:00')];expect(parseYoutubeChannelVideos(page(cards,owner:'UCbbbbbbbbbbbbbbbbbbbbbb'),channel,'Artist'),isEmpty);expect(parseYoutubeChannelVideos(page(cards,tab:'/channel/$channel/shorts'),channel,'Artist'),isEmpty);
  });
  test('deduplicate and exclude shelves or blank metadata',(){
    final rows=parseYoutubeChannelVideos(page([card('abcdefghijk','Song','3:00'),card('abcdefghijk','Duplicate','3:00'),card('abcdefghijl','','0:00'),{'richSectionRenderer':{'content':card('abcdefghijm','Unrelated','3:00')}}]),channel,'Artist');expect(rows.length,1);expect(rows.single.id,'abcdefghijk');expect(rows.single.tentative,true);
  });
  test('official live recording remains a candidate, missing duration is not usable',(){
    final rows=parseYoutubeChannelVideos(page([card('abcdefghijk','Artist - Song | Official Music Video Live','4:22'),card('abcdefghijl','Artist - Song | Official Track','')]),channel,'Artist');expect(rows.first.tentative,true);expect(hasVideoMetadata(rows.last),false);
  });
  test('modern lockup video cards with both duration badge shapes',(){
    final diagnostics=<String,dynamic>{};
    final rows=parseYoutubeChannelVideos(page([
      lockup('abcdefghijk','Artist - Song | OFFICIAL TRACK','4:22'),
      lockup('abcdefghijl','Artist - Other | OFFICIAL VIDEO','1:02:03',alternate:true),
      lockup('abcdefghijm','Playlist','12:00',type:'LOCKUP_CONTENT_TYPE_PLAYLIST'),
      lockup('abcdefghijn','Live now','LIVE'),
      card('abcdefghijo','Old card','3:15'),
    ]),channel,'Artist',diagnostics:diagnostics);
    expect(rows.map((h)=>h.id),['abcdefghijk','abcdefghijl','abcdefghijn','abcdefghijo']);
    expect(rows.first.title,'Song');expect(rows.first.durationMs,262000);
    expect(rows[1].durationMs,3723000);expect(rows[2].durationMs,isNull);
    expect(diagnostics['renderers'],{'lockupViewModel':4,'videoRenderer':1});
    expect(diagnostics['usable_rows'],3);
  });
  test('old renderer duration can be in thumbnail overlay',(){
    final old={'richItemRenderer':{'content':{'videoRenderer':{'videoId':'abcdefghijk','title':{'simpleText':'Song'},'thumbnailOverlays':[{'thumbnailOverlayTimeStatusRenderer':{'text':{'simpleText':'4:05'}}}]}}}};
    expect(parseYoutubeChannelVideos(page([old]),channel,'Artist').single.durationMs,245000);
  });
  test('diagnose missing JSON and refuse wrong channel or tab even for modern cards',(){
    final d=<String,dynamic>{};final cards=[lockup('abcdefghijk','Song','3:00')];
    expect(parseYoutubeChannelVideos('<html></html>',channel,'Artist',diagnostics:d),isEmpty);expect(d['reason'],'initial_data_missing');
    expect(parseYoutubeChannelVideos(page(cards,owner:'UCbbbbbbbbbbbbbbbbbbbbbb'),channel,'Artist',diagnostics:d),isEmpty);expect(d['reason'],'channel_header_mismatch');
    expect(parseYoutubeChannelVideos(page(cards,tab:'/channel/$channel/shorts'),channel,'Artist',diagnostics:d),isEmpty);expect(d['reason'],'videos_tab_missing');
  });
  test('live and interview markers are excluded from automatic music trust',(){
    expect(isExcludedMusicUpload('Pre-Concert Live | Rap Game'),true);
    expect(isExplicitMusicUpload('Artist - Song | Official Track'),true);
    expect(isExplicitMusicUpload('Artist - Song | Official Video Live'),false);
  });
}
