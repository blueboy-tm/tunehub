import 'dart:convert';
import '../../domain/model.dart';
import '../../domain/matching.dart';
import '../../domain/video_metadata.dart';
export '../../domain/video_metadata.dart' show hasVideoMetadata;

/// Public playlist links emitted by YouTube's playlist search, including
/// user-curated PL lists and release OLAK lists.
bool validYouTubePlaylistId(String id) => RegExp(r'^[\w-]{10,128}$').hasMatch(id);

// Extract the JSON once without depending on the library's channel request.
Map<String,dynamic>? _initialData(String html){
  final start=RegExp(r'(?:\bytInitialData|\["ytInitialData"\])\s*=\s*').firstMatch(html);
  if(start==null)return null;
  final i=html.indexOf('{',start.end);if(i<0)return null;
  return _jsonObject(html,i);
}

Map<String,dynamic>? _jsonObject(String text,int i){
  if(i<0||i>=text.length||text[i]!='{')return null;
  var depth=0,quoted=false,escaped=false,end=-1;
  for(var j=i;j<text.length;j++){
    final c=text[j];if(quoted){if(escaped){escaped=false;}else if(c=='\\'){escaped=true;}else if(c=='"'){quoted=false;}continue;}
    if(c=='"'){quoted=true;}else if(c=='{'){depth++;}else if(c=='}'&&--depth==0){end=j+1;break;}
  }
  if(end<0)return null;
  try{final raw=jsonDecode(text.substring(i,end));return raw is Map<String,dynamic>?raw:null;}catch(_){return null;}
}

Map _m(dynamic x)=>x is Map?x:{};
List _l(dynamic x)=>x is List?x:[];

/// Public page bootstrap; never expose client configuration or tokens in JSON.
class YoutubeWebBootstrap {
  final Map<String,dynamic> context;
  final String key;
  YoutubeWebBootstrap(this.context,this.key);
}
YoutubeWebBootstrap? youtubeWebBootstrap(String html){
  final config=<String,dynamic>{};
  for(final match in RegExp(r'ytcfg\.set\(\s*\{').allMatches(html)){
    final value=_jsonObject(html,match.end-1);if(value!=null)config.addAll(value);
  }
  final context=config['INNERTUBE_CONTEXT'];
  if(context is! Map||_m(context['client'])['clientName']==null||_m(context['client'])['clientVersion']==null)return null;
  // Only send the public client context, not visitor account/user state.
  final client=Map<String,dynamic>.from(_m(context['client']));
  final key=config['INNERTUBE_API_KEY'];
  return YoutubeWebBootstrap({'client':client},key is String?key:'');
}

/// Only accept a name from an actual matching channel page.
String? youtubeChannelPageName(String html,String channelId){
  final data=_initialData(html);final metadata=data?['metadata'];
  if(metadata is! Map)return null;
  final header=metadata['channelMetadataRenderer'];
  if(header is! Map||header['externalId']!=channelId)return null;
  final name=header['title'];
  return name is String&&name.trim().isNotEmpty?name.replaceFirst(RegExp(r'\s+-\s+Topic$',caseSensitive:false),''):null;
}

/// Parse only the selected Videos tab's immediate video cards, not shelves,
/// recommendations, Shorts or arbitrary IDs elsewhere in the page.
/// Diagnostics describe the page structure, not arbitrary HTML contents.
List<Hit> parseYoutubeChannelVideos(String html,String channelId,String artist,{int limit=30,Map<String,dynamic>? diagnostics,void Function(String?)? onContinuation}){
  final decoded=_initialData(html);
  if(decoded==null){if(diagnostics!=null)diagnostics['reason']='initial_data_missing';return [];}
  Map m(dynamic x)=>_m(x);
  List l(dynamic x)=>_l(x);
  final data=m(decoded);
  final header=m(m(data['metadata'])['channelMetadataRenderer']);
  if(header['externalId']!=channelId){if(diagnostics!=null)diagnostics['reason']='channel_header_mismatch';return [];}
  final tabs=l(m(m(data['contents'])['twoColumnBrowseResultsRenderer'])['tabs']);
  final allCards=<dynamic>[];
  var selectedVideos=false;
  for(final tab in tabs){final r=m(m(tab)['tabRenderer']);if(r['selected']!=true)continue;
    final endpoint=m(r['endpoint']);final path=m(m(endpoint['commandMetadata'])['webCommandMetadata'])['url'];
    if(path is! String||!(Uri.tryParse(path)?.path.endsWith('/videos')??false))continue;
    selectedVideos=true;
    final content=m(r['content']);
    final cards=<dynamic>[...l(m(content['richGridRenderer'])['contents'])];
    for(final section in l(m(content['sectionListRenderer'])['contents'])){
      for(final block in l(m(m(section)['itemSectionRenderer'])['contents'])){
        cards.addAll(l(m(m(block)['gridRenderer'])['items']));
      }
    }
    allCards.addAll(cards);
  }
  if(!selectedVideos){if(diagnostics!=null)diagnostics['reason']='videos_tab_missing';return [];}
  return _parseCards(allCards,channelId,artist,limit:limit,diagnostics:diagnostics,onContinuation:onContinuation);
}

/// Parse a response only to a continuation obtained from the verified Videos
/// tab. Do not recursively traverse recommended cards or unrelated shelves.
List<Hit> parseYoutubeChannelContinuation(dynamic response,String channelId,String artist,{int limit=30,Map<String,dynamic>? diagnostics,void Function(String?)? onContinuation}){
  final data=_m(response);final cards=<dynamic>[];var found=false;
  for(final entry in [..._l(data['onResponseReceivedActions']),..._l(data['onResponseReceivedEndpoints'])]){
    final append=_m(_m(entry)['appendContinuationItemsAction']);
    if(append['continuationItems'] is List){found=true;cards.addAll(_l(append['continuationItems']));}
  }
  if(!found){if(diagnostics!=null)diagnostics['reason']='continuation_items_missing';return [];}
  return _parseCards(cards,channelId,artist,limit:limit,diagnostics:diagnostics,onContinuation:onContinuation);
}

List<Hit> _parseCards(List<dynamic> cards,String channelId,String artist,{required int limit,Map<String,dynamic>? diagnostics,void Function(String?)? onContinuation}){
  Map m(dynamic x)=>x is Map?x:{};
  List l(dynamic x)=>x is List?x:[];
  String t(dynamic x){if(x is String)return x;final o=m(x);if(o['simpleText'] is String)return o['simpleText'] as String;if(o['content'] is String)return o['content'] as String;return l(o['runs']).map((r)=>m(r)['text']??'').join();}
  int? durationMs(String value){
    final text=value.trim();if(!RegExp(r'^\d+(?::[0-5]\d){1,2}$').hasMatch(text))return null;
    var seconds=0;for(final part in text.split(':')){seconds=seconds*60+int.parse(part);}
    return seconds>0?seconds*1000:null;
  }
  final out=<Hit>[],seen=<String>{};final renderers=<String,int>{};
  var truncated=false;
  String? next;
  for(final card in cards){
    final renderer=m(m(card)['continuationItemRenderer']);
    final token=m(m(renderer['continuationEndpoint'])['continuationCommand'])['token'];
    if(token is String&&token.isNotEmpty&&token.length<=32768)next=token;
  }
  onContinuation?.call(next);
    for(final card in cards){
      final c=m(card),rich=m(m(c['richItemRenderer'])['content']);
      final node=rich.isNotEmpty?rich:c;
      for(final key in node.keys){if(key is String)renderers.update(key,(n)=>n+1,ifAbsent:()=>1);}
      final v=m(node['videoRenderer']??node['gridVideoRenderer']);
      final lock=m(node['lockupViewModel']);
      dynamic id;String raw='';int? duration;List<dynamic> images=const [];
      if(v.isNotEmpty){
        images=l(m(v['thumbnail'])['thumbnails']);
        id=v['videoId'];raw=t(v['title']);duration=durationMs(t(v['lengthText']));
        for(final overlay in l(v['thumbnailOverlays'])){
          final status=m(m(overlay)['thumbnailOverlayTimeStatusRenderer']);
          duration??=durationMs(t(status['text']));
        }
      }else if(lock['contentType']=='LOCKUP_CONTENT_TYPE_VIDEO'){
        id=lock['contentId'];raw=t(m(m(lock['metadata'])['lockupMetadataViewModel'])['title']);
        final thumbnail=m(m(lock['contentImage'])['thumbnailViewModel']);
        images=l(m(thumbnail['image'])['sources']);
        for(final overlay in l(thumbnail['overlays'])){
          final o=m(overlay);
          final badges=<dynamic>[
            ...l(m(o['thumbnailBottomOverlayViewModel'])['badges']),
            ...l(m(o['thumbnailOverlayBadgeViewModel'])['thumbnailBadges'])
          ];
          for(final badge in badges){duration??=durationMs(t(m(m(badge)['thumbnailBadgeViewModel'])['text']));}
        }
      }else{continue;}
      if(id is! String||!RegExp(r'^[\w-]{11}$').hasMatch(id)||raw.trim().isEmpty||!seen.add(id))continue;
      final title=cleanTrackTitle(raw,[artist]);if(title.isEmpty)continue;
      if(out.length>=limit){truncated=true;continue;}
      out.add(Hit(kind:'tracks',platform:'Y',id:id,title:title,url:'https://www.youtube.com/watch?v=$id',artists:[artist],youtubeId:id,channelId:channelId,rawTitle:raw,rank:out.length,durationMs:duration,artwork:[
        for(final image in images.map(m))
          if(image['url'] is String && Uri.tryParse(image['url'] as String)?.scheme=='https')
            {for(final field in ['url','width','height']) if(image[field]!=null)field:image[field]},
      ],tentative:!isExplicitMusicUpload(raw)));
    }
  diagnostics?.addAll({'reason':out.isEmpty?'no_supported_cards':'parsed','cards':cards.length,'has_continuation':next!=null,'truncated':truncated,'renderers':renderers,'parsed_rows':out.length,'usable_rows':out.where(hasVideoMetadata).length});
  return out;
}

bool isExcludedMusicUpload(String raw)=>RegExp(r'\b(live|cover|reaction|interview|teaser|preview|snippet|trailer|behind the scenes|karaoke|tutorial|vlog)\b',caseSensitive:false).hasMatch(raw);
bool isExplicitMusicUpload(String raw)=>officialLabel.hasMatch(raw)&&!isExcludedMusicUpload(raw);

/// Modern public playlist tabs use video lockups. Only immediate playlist
/// slots whose navigation endpoint names this exact list are eligible.
({String title, List<Hit> slots, String? next})? youtubePlaylistPage(String html,String playlistId) {
  final data=_initialData(html);
  if(data==null) return null;
  final metadata=_m(_m(data['metadata'])['playlistMetadataRenderer']);
  final title=metadata['title'];
  if(title is! String || title.trim().isEmpty) return null;
  final cards=<dynamic>[];
  for(final tab in _l(_m(_m(data['contents'])['twoColumnBrowseResultsRenderer'])['tabs'])) {
    final renderer=_m(_m(tab)['tabRenderer']);
    if(renderer['selected']!=true) continue;
    for(final section in _l(_m(_m(renderer['content'])['sectionListRenderer'])['contents'])) {
      cards.addAll(_l(_m(_m(section)['itemSectionRenderer'])['contents']));
      if(_m(section).containsKey('continuationItemRenderer')) cards.add(section);
    }
  }
  final page=_playlistSlots(cards,playlistId);
  return page.slots.isEmpty?null:(title:title,slots:page.slots,next:page.next);
}

({List<Hit> slots,String? next}) youtubePlaylistContinuation(dynamic response,String playlistId) {
  final data=_m(response);
  return _playlistSlots([
    for(final action in [..._l(data['onResponseReceivedActions']),..._l(data['onResponseReceivedEndpoints'])])
      ..._l(_m(_m(action)['appendContinuationItemsAction'])['continuationItems']),
  ],playlistId);
}

({List<Hit> slots,String? next}) _playlistSlots(List cards,String playlistId) {
  final slots=<Hit>[];
  String? next;
  for(final card in cards) {
    final renderer=_m(_m(card)['continuationItemRenderer']);
    final token=_m(_m(renderer['continuationEndpoint'])['continuationCommand'])['token'];
    if(token is String && token.isNotEmpty && token.length<=32768) next=token;
    final lock=_m(_m(card)['lockupViewModel']);
    final cmd=_m(_m(_m(_m(lock['rendererContext'])['commandContext'])['onTap'])['innertubeCommand']);
    final watch=_m(cmd['watchEndpoint']);
    if(watch['playlistId']!=playlistId || watch['videoId']!=lock['contentId']) continue;
    final meta=_m(_m(lock['metadata'])['lockupMetadataViewModel']);
    final rows=_l(_m(_m(meta['metadata'])['contentMetadataViewModel'])['metadataRows']);
    var owner='',name='';
    for(final row in rows) {
      for(final part in _l(_m(row)['metadataParts'])) {
        final text=_m(_m(part)['text']);
        for(final run in _l(text['commandRuns'])) {
          final endpoint=_m(_m(_m(_m(run)['onTap'])['innertubeCommand'])['browseEndpoint']);
          final id=endpoint['browseId'];
          if(id is String && RegExp(r'^UC[\w-]{22}$').hasMatch(id) && text['content'] is String) {
            owner=id;name=(text['content'] as String).replaceFirst(RegExp(r'\s+-\s+Topic$'),'');
            break;
          }
        }
        if(owner.isNotEmpty) break;
      }
      if(owner.isNotEmpty) break;
    }
    final hit=_parseCards([card],owner,name,limit:1).firstOrNull;
    if(hit!=null) slots.add(hit.copyWith(artists:name.isEmpty?[]:[name],tentative:false,rank:slots.length));
  }
  return (slots:slots,next:next);
}
