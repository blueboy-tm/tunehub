import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:dio/dio.dart';
import 'package:dio_http2_adapter/dio_http2_adapter.dart';
import 'package:http/http.dart' as http;
import 'package:ytmusicapi_dart/ytmusicapi_dart.dart' as ym;
import 'package:ytmusicapi_dart/enums.dart' as ym_enums;
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as yt;
import '../../domain/model.dart';
import '../../application/keyless_recommendations.dart';
import '../../domain/artwork.dart';
import '../../domain/catalog_paging.dart';
import '../../domain/matching.dart';
import 'youtube_page.dart';
import '../network/request_telemetry.dart';
import '../../common/provider_errors.dart';
export '../../common/provider_errors.dart' show safeError;
part 'provider_details.dart';
part 'ym_discography.dart';
part 'ym_radio.dart';

Json map(dynamic x)=>x is Map?Map<String,dynamic>.from(x):{};
List<dynamic> list(dynamic x)=>x is List?x:[];
String str(dynamic x)=>x is String?x:x is num?x.toString():'';

final _videoIdPattern = RegExp(r'^[\w-]{11}$');

/// The SDK's watch row can declare a song/video switcher target. Keep the
/// declaration scoped to that exact row and separate from resource identity.
Json? parseYtMusicWatchCounterpart(String videoId, Json track) {
  if (!_videoIdPattern.hasMatch(videoId) || track['videoId'] != videoId) return null;
  final counterpart = map(track['counterpart']);
  final target = counterpart['videoId'];
  if (target is! String || !_videoIdPattern.hasMatch(target) || target == videoId) {
    return null;
  }
  String? mediaKind(Object? type) => switch (type) {
    'MUSIC_VIDEO_TYPE_ATV' => 'audio',
    'MUSIC_VIDEO_TYPE_OMV' || 'MUSIC_VIDEO_TYPE_UGC' => 'video',
    _ => null,
  };
  final sourceKind = mediaKind(track['videoType']);
  final targetKind = mediaKind(counterpart['videoType']);
  if (sourceKind != null && sourceKind == targetKind) return null;
  return {
    'provider': 'YM',
    'source_id': videoId,
    'id': target,
    'relationship': 'audio_video_counterpart',
    'provenance': 'exact_watch_track',
    if (counterpart['videoType'] case final String type when type.isNotEmpty)
      'video_type': type,
  };
}

String firstText(Iterable<dynamic> values)=>values.map(str).firstWhere((x)=>x.isNotEmpty,orElse:()=> '');
int? positive(dynamic x)=>x is num&&x>0?x.round():null;
int? millis(dynamic x){if(x is Duration)return x.inMilliseconds;if(x is num)return x>0?(x*1000).round():null;if(x is! String)return null;
  var total=0;for(final s in x.split(':')){final n=int.tryParse(s);if(n==null||n<0)return null;total=total*60+n;}return total>0?total*1000:null;}
List<String> musicNames(dynamic x)=>list(x).map((a)=>str(map(a)['name'])).where((s)=>s.isNotEmpty).toList();
List<Json> _artwork(Iterable<dynamic> values) {
  final out = <String, Json>{};
  void add(dynamic value, {int? width, int? height}) {
    if (value is List) {
      for (final child in value) {
        add(child);
      }
    } else if (value is Map) {
      add(value['url'], width: positive(value['width']), height: positive(value['height']));
      for (final field in ['sources', 'thumbnails', 'items', 'avatarImage']) {
        add(value[field]);
      }
    } else if (value is String) {
      final uri = Uri.tryParse(value);
      if (uri?.scheme == 'https' && uri!.host.isNotEmpty && uri.userInfo.isEmpty) {
        out[value] = {...?out[value], 'url': value, if (width != null) 'width': width, if (height != null) 'height': height};
      }
    }
  }
  for (final value in values) {
    add(value);
  }
  return out.values.toList();
}

/// Artist gallery items contain one source list per photograph.
List<Json> parseSpotifyArtwork(Json x) {
  final visuals = map(x['visuals']);
  List<Json> renditions(dynamic group, {ArtworkRole? role}) {
    final images = _artwork([group]);
    final bySize = [...images]..sort((a,b) {
      final byWidth = (b['width'] as int? ?? 0).compareTo(a['width'] as int? ?? 0);
      return byWidth != 0 ? byWidth : (a['url'] as String).compareTo(b['url'] as String);
    });
    return [
      for (final image in images)
        {
          ...image,
          'family': artworkFamily(bySize.first),
          if (role != null) 'role': role.name,
        },
    ];
  }

  return mergeArtwork([
    ...renditions(x['coverArt']),
    ...renditions(x['images']),
    ...renditions(visuals['avatarImage'], role: ArtworkRole.artistProfile),
    ...renditions(visuals['headerImage'], role: ArtworkRole.artistBanner),
    for (final photo in list(map(visuals['gallery'])['items']))
      ...renditions(photo, role: ArtworkRole.artistPortrait),
    ...renditions(map(x['albumOfTrack'])['coverArt'], role: ArtworkRole.inheritedCover),
  ]);
}

const _headers={'User-Agent':'Mozilla/5.0','Accept':'application/json, text/html, */*'};
class _ProviderHttpError extends StateError {
  final int status;
  _ProviderHttpError(this.status, String host) : super('HTTP $status ($host)');
}

Future<http.Response> checkedGet(http.Client c,Uri url,{Map<String,String>? headers})async{
  RequestTelemetry.request();
  final r=await c.get(url,headers:headers??_headers).timeout(const Duration(seconds:12));
  if(r.statusCode!=200)throw _ProviderHttpError(r.statusCode, url.host);return r;
}
Future<ProviderResult> sections(Future<List<Hit>> Function(String) search,{List<String> selected=kinds})async{
  final warnings=<String,String>{};final results=await Future.wait(selected.map((k)async{try{return await search(k);}catch(e){warnings[k]=safeError(e);return <Hit>[];}}));
  if(warnings.length==selected.length)throw StateError(warnings.entries.map((e)=>'${e.key}: ${e.value}').join('; '));
  return ProviderResult(results.expand((x)=>x).toList(),warnings);
}

/// Convert the raw search response, keeping video classification separate
/// from the display title and preserving the actual YouTube resource ID.
Hit? parseYtMusicHit(Json x,String category,int rank){
  final k=switch(category){'artists'=>'artists','albums'=>'albums','songs'||'videos'=>'tracks',_=>''};
  if(k.isEmpty)return null;
  final id=str(k=='tracks'?x['videoId']:x['browseId']);
  final raw=firstText([x['title'],x['artist']]);
  if(id.isEmpty||raw.isEmpty)return null;
  if(k=='artists'&&!RegExp(r'^UC[\w-]{22}$').hasMatch(id))return null;
  if(k=='tracks'&&!RegExp(r'^[\w-]{11}$').hasMatch(id))return null;
  final artists=musicNames(x['artists']);final videoType=str(x['videoType']);
  final path=k=='artists'?'channel/$id':k=='albums'?'browse/$id':'watch?v=$id';
  return Hit(kind:k,platform:'YM',id:id,title:k=='tracks'?cleanTrackTitle(raw,artists):raw,
    url:'https://music.youtube.com/$path',artists:artists,durationMs:millis(x['duration_seconds']??x['duration']),
    year:str(x['year']),youtubeId:k=='albums'?'':id,rank:rank,rawTitle:raw,videoType:videoType,channelId:str(x['channelId']),
    rawReleaseType:k=='albums'?firstText([x['type'],x['albumType']]):'',
    artwork:googleArtworkVariants(_artwork([x['thumbnails'], x['thumbnail']])),
    artistIds:{for(final a in list(x['artists']).map(map))if(str(a['name']).isNotEmpty&&str(a['id']).isNotEmpty)str(a['name']):str(a['id'])},
    tentative:category=='videos'&&!['MUSIC_VIDEO_TYPE_OMV','MUSIC_VIDEO_TYPE_ATV'].contains(videoType)&&!(videoType=='MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC'&&artists.isNotEmpty&&RegExp(r'\bfreestyle\b',caseSensitive:false).hasMatch(raw)));
}

Future<ym.YTMusic> _youtubeMusicClient() async {
  final session = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 30),
    receiveTimeout: const Duration(seconds: 30),
    validateStatus: (status) =>
        status != null && ((status >= 200 && status < 300) || status == 302),
  ));
  session.httpClientAdapter = Http2Adapter(
    ConnectionManager(idleTimeout: const Duration(seconds: 30)),
  );
  session.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
    try {
      RequestTelemetry.sdkRequest();
      handler.next(options);
    } on StateError catch (error) {
      handler.reject(DioException(requestOptions: options, type: DioExceptionType.cancel, error: error));
    }
  }));
  try {
    return await ym.YTMusic.create(requestsSession: session);
  } catch (_) {
    session.close(force: true);
    rethrow;
  }
}

/// Anonymous YouTube Music: separate quotas for Songs and Videos.
class YouTubeMusicProvider implements IncrementalDetailProvider, TrackSearchProvider,
    IdentitySearchProvider, ArtistEvidenceProvider {
  YouTubeMusicProvider({Future<ym.YTMusic> Function()? clientFactory})
      : _clientFactory = clientFactory ?? _youtubeMusicClient;

  final Future<ym.YTMusic> Function() _clientFactory;
  bool _radioBusy = false;
  DateTime? _radioBlockedUntil;
  Future<List<RelatedRecording>> relatedRadio(
    MusicItem seed, {
    required bool Function() cancelled,
  }) async {
    var finished = false;
    try {
      return await ProviderRequestPolicy.run(
        () => !finished && !cancelled(),
        () => _ymRadio(this, seed, cancelled),
        maxRequests: 6,
      );
    } on StateError {
      return [];
    } finally {
      finished = true;
    }
  }


  @override
  Future<SourceDetail> fetchArtistEvidence(MusicItem item, String url, DetailOptions options) =>
      _ymDetail(this, item, url, options, retainVideoPreviews: true);
  @override Future<SourceDetail> extendDetail(MusicItem item,String url,DetailOptions options,SourceDetail previous)=>_ymDetail(this,item,url,options,previous:previous);
  @override Future<SourceDetail> fetchDetail(MusicItem item,String url,DetailOptions options)=>_ymDetail(this,item,url,options);
  @override String get platform=>'YM';
  @override Future<ProviderResult> search(String query,{int limit=10})=>_search(query,limit,false);
  @override Future<ProviderResult> searchTracks(String query,{int limit=10})=>_search(query,limit,true);
  @override Future<ProviderResult> searchIdentity(MusicKind kind,String query,{int limit=10})=>_search(query,limit,kind==MusicKind.track,only:kind);
  Future<ProviderResult> _search(String query,int limit,bool tracksOnly,{MusicKind? only})async{
    final filters={if(only==MusicKind.artist||only==null&&!tracksOnly)'artists':ym_enums.SearchFilterType.artists,if(only==MusicKind.album||only==null&&!tracksOnly)'albums':ym_enums.SearchFilterType.albums,
      if(only==null||only==MusicKind.track)'songs':ym_enums.SearchFilterType.songs,if(only==null||only==MusicKind.track)'videos':ym_enums.SearchFilterType.videos};
    final warnings=<String,String>{};
    final batches=await Future.wait(filters.entries.map((entry)async{
      try{
        final client=await _clientFactory();
        try{
          final results=await client.search(query,filter:entry.value,limit:limit);
          final out=<Hit>[];
          for(final raw in results.take(limit)){
            final parsed = parseYtMusicHit(map(raw), entry.key, out.length);
            if (parsed == null) continue;
            Hit hit = parsed;
            if(only==null&&entry.key=='albums'&&out.length<3){try{
              final a=map(await client.getAlbum(hit.id).timeout(const Duration(seconds:8)));
              final shared=str(a['audioPlaylistId']);
              hit = hit.copyWith(
                youtubeId: shared.isEmpty ? null : shared,
                rawReleaseType: str(a['type']).isEmpty ? null : str(a['type']),
                artwork: [...hit.artwork, ..._artwork([a['thumbnails']])],
              );
            }catch(e){warnings['album:${hit.id}']=safeError(e);}}
            out.add(hit);
          }return out;
        }finally{client.close();}
      }catch(e){warnings[entry.key]=safeError(e);return <Hit>[];}
    }));
    if(filters.keys.every(warnings.containsKey))throw StateError(warnings.entries.map((e)=>'${e.key}: ${e.value}').join('; '));
    final dedup=<String,Hit>{};for(final batch in batches){for(final h in batch){dedup.putIfAbsent('${h.kind}:${h.id}',()=>h);}}
    return ProviderResult(dedup.values.toList(),warnings);
  }
  @override void close(){}
}

class _MeteredYouTubeTransport extends http.BaseClient {
  final http.Client _client = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    RequestTelemetry.sdkRequest();
    return _client.send(request);
  }

  @override
  void close() => _client.close();
}

yt.YoutubeExplode _youtubeClient() =>
    yt.YoutubeExplode(httpClient: yt.YoutubeHttpClient(_MeteredYouTubeTransport()));

/// YouTube search results without downloading or retrieving stream manifests.
class YouTubeProvider implements IncrementalDetailProvider, TrackSearchProvider, IdentitySearchProvider, VideoOwnerProvider {
  final http.Client Function() _webClientFactory;

  YouTubeProvider({http.Client Function()? webClientFactory})
      : _webClientFactory = webClientFactory ?? http.Client.new;

  @override Future<Hit> lookupVideo(String videoId)async{
    if(!RegExp(r'^[\w-]{11}$').hasMatch(videoId))throw ArgumentError('Invalid video ID');
    final client=_youtubeClient();try{return _ytVideo(await client.videos.get(videoId),0,tentative:false).copyWith(artists:const []);}finally{client.close();}
  }
  @override Future<SourceDetail> fetchDetail(MusicItem item,String url,DetailOptions options)=>_ytDetail(this,item,url,options);
  @override Future<SourceDetail> extendDetail(MusicItem item,String url,DetailOptions options,SourceDetail previous)=>_ytDetail(this,item,url,options,previous:previous);
  @override String get platform=>'Y';
  @override Future<ProviderResult> search(String query,{int limit=10})async{
    final client=_youtubeClient();
    try{return await sections((k)=>_searchKind(client,k,query,limit));}finally{client.close();}
  }
  @override Future<ProviderResult> searchTracks(String query,{int limit=10})async{
    final client=_youtubeClient();
    try{return ProviderResult(await _searchKind(client,'tracks',query,limit));}finally{client.close();}
  }
  @override Future<ProviderResult> searchIdentity(MusicKind kind,String query,{int limit=10})async{
    final client=_youtubeClient();try{return ProviderResult(await _searchKind(client,kind.plural,query,limit));}finally{client.close();}
  }
  Future<List<Hit>> _searchKind(yt.YoutubeExplode client,String k,String query,int limit)async{
      final filter={'artists':yt.TypeFilters.channel,'albums':yt.TypeFilters.playlist,'tracks':yt.TypeFilters.video}[k]!;
      final results=await client.search.searchContent(query,filter:filter);final out=<Hit>[];
      for(final dynamic x in results){if(out.length>=limit)break;
        String id='';String title='';String author='';String channelId='';int? duration;
        // Different result types expose different fields. The ID format is
        // verified before a hit is accepted; optional fields are defensive.
        try{id=x.id.toString();}catch(_){continue;}
        try{title=str(x.title);}catch(_){}
        if(title.isEmpty){try{title=str(x.name);}catch(_){}}
        try{author=str(x.author);}catch(_){}
        try{duration=millis(x.duration);}catch(_){}
        try{channelId=x.channelId.toString();}catch(_){}
        if(title.isEmpty)continue;
        final topic=RegExp(r'\s+-\s+Topic$',caseSensitive:false);final isTopic=topic.hasMatch(author)||topic.hasMatch(title);
        final artist=author.replaceFirst(topic,'');final rawTitle=title;var path='';
        if(k=='artists'&&RegExp(r'^UC[\w-]{22}$').hasMatch(id)){path='channel/$id';title=title.replaceFirst(topic,'');}
        if(k=='tracks'&&RegExp(r'^[\w-]{11}$').hasMatch(id)){path='watch?v=$id';title=cleanTrackTitle(title,const []);}
        if(k=='albums'&&validYouTubePlaylistId(id)){path='playlist?list=$id';}
        if(path.isEmpty)continue;
        out.add(Hit(kind:k,platform:platform,id:id,title:title,url:'https://www.youtube.com/$path',artists:k=='albums'&&artist.isNotEmpty?[artist]:[],durationMs:duration,youtubeId:id,rank:out.length,tentative:k=='tracks'||(!isTopic&&k!='albums'),rawTitle:rawTitle,channelId:channelId,profileName:k=='tracks'?author:'',
          rawReleaseType:k=='albums'&&!id.startsWith('OLAK5uy_')?'playlist':'',
          artwork:[if(k=='tracks')...youtubeVideoArtwork(id),...googleArtworkVariants(_artwork([for(final thumbnail in (x as yt.SearchResult).thumbnails)
            {'url':thumbnail.url.toString(),'width':thumbnail.width,'height':thumbnail.height}]))]));
      }return out;
  }
  @override void close(){}
}

class SoundCloudProvider implements IncrementalDetailProvider, TrackSearchProvider, IdentitySearchProvider {
  @override Future<SourceDetail> extendDetail(MusicItem item,String url,DetailOptions options,SourceDetail previous)=>_scDetail(this,item,url,options,previous:previous);
  @override Future<SourceDetail> fetchDetail(MusicItem item,String url,DetailOptions options)=>_scDetail(this,item,url,options);
  final http.Client _client;String? _clientId;Future<String>? _bootstrap;
  SoundCloudProvider({http.Client? client}):_client=client??http.Client();
  @override String get platform=>'SC';
  Future<String> _id() async {
    if(_clientId!=null)return _clientId!;
    final f=_bootstrap??=_discover();try{return _clientId=await f;}finally{if(identical(_bootstrap,f))_bootstrap=null;}
  }
  Future<String> _discover()async{
    final base=Uri.parse('https://soundcloud.com/');final page=await checkedGet(_client,base);
    final scripts=RegExp(r'''<script\b[^>]*\bsrc\s*=\s*["']([^"']+)["']''',caseSensitive:false).allMatches(page.body).map((m)=>base.resolve(m.group(1)!)).where((u)=>u.scheme=='https'&&u.host=='a-v2.sndcdn.com').toSet().toList();
    final re=RegExp(r'''["']?client_id["']?\s*:\s*["']([A-Za-z0-9]{32})["']''');
    for(final url in scripts.reversed){try{final js=await checkedGet(_client,url);final m=re.firstMatch(js.body);if(m!=null)return m.group(1)!;}catch(_){} }
    throw StateError('SoundCloud public web client ID not found');
  }
  @override Future<ProviderResult> search(String query,{int limit=10})=>_search(query,limit,false);
  @override Future<ProviderResult> searchTracks(String query,{int limit=10})=>_search(query,limit,true);
  @override Future<ProviderResult> searchIdentity(MusicKind kind,String query,{int limit=10})=>_search(query,limit,kind==MusicKind.track,only:kind);
  Future<ProviderResult> _search(String query,int limit,bool tracksOnly,{MusicKind? only})async{
    final clientId=await _id();
    final warnings = <String, String>{};
    final result = await sections((k)async{
      final endpoint={'artists':'users','albums':'playlists','tracks':'tracks'}[k]!;
      final out = <Hit>[];
      final ids = <String>{};
      final artistScores = <String, (int, int, int)>{};
      final aliasNames = <String, String>{};
      final isPersian = RegExp(r'[\u0600-\u06ff]').hasMatch(query);
      final pageSize = math.min(50, k == 'artists' ? math.max(30, limit) : limit);
      final path = '/search/$endpoint';
      Future<Uri?> readPage(String text, Map<String, String> params) async {
        final uri = Uri.https('api-v2.soundcloud.com', path, {
          ...params, 'q': text, 'client_id': clientId,
        });
        final r = await checkedGet(_client, uri);
        final json = jsonDecode(r.body);
        final rows = json is List ? json : list(map(json)['collection']);
        for (final raw in rows) {
          final x = map(raw);
          final hit = _scHit(x, k, out.length);
          if (hit == null || !ids.add(hit.id)) continue;
          if (k == 'artists') {
            final names = [hit.title, str(x['full_name']), str(x['permalink'])];
            var score = 0;
            for (final name in names) {
              final key = norm(name).replaceAll(' ', '');
              final exact = key.isNotEmpty && key == norm(text).replaceAll(' ', '');
              final scriptHint = isPersian && !RegExp(r'[\u0600-\u06ff]').hasMatch(name) &&
                  phonetic(query).replaceAll(' ', '').length >= 3 &&
                  phonetic(query).replaceAll(' ', '') == phonetic(name).replaceAll(' ', '');
              if (scriptHint) aliasNames.putIfAbsent(key, () => name);
              score = math.max(score, exact || scriptHint
                  ? 6 : relevance(hit.copyWith(title: name), text));
            }
            artistScores[hit.id] = (score, x['verified'] == true ? 1 : 0,
                positive(x['followers_count']) ?? 0);
            if (score == 0) continue;
          }
          out.add(k == 'artists' ? hit.copyWith(tentative: true) : hit);
        }
        final next = Uri.tryParse(str(map(json)['next_href']));
        return next?.scheme == 'https' && next!.host == 'api-v2.soundcloud.com' &&
            next.path == path && !next.hasPort && next.userInfo.isEmpty ? next : null;
      }
      final initial = {'limit': '$pageSize', 'linked_partitioning': '1'};
      final continuation = await readPage(query, initial);
      if (k == 'artists' && continuation != null &&
          !out.any((h) => artistScores[h.id]!.$1 >= 5 && artistScores[h.id]!.$2 == 1)) {
        try {
          await readPage(query, continuation.queryParameters);
        } catch (error) {
          warnings['artist_continuation'] = safeError(error);
        }
      }
      if (k == 'artists' && isPersian && aliasNames.length == 1) {
        try {
          await readPage(aliasNames.values.single, initial);
        } catch (error) {
          warnings['artist_alias_query'] = safeError(error);
        }
      }
      if (k == 'artists') {
        out.sort((a, b) {
          final x = artistScores[a.id]!;
          final y = artistScores[b.id]!;
          final verified = y.$2.compareTo(x.$2);
          if (verified != 0) return verified;
          // Search relevance remains the gate. Public following helps rank
          // useful profiles among many identical display names.
          final followers = y.$3.compareTo(x.$3);
          if (followers != 0) return followers;
          final score = y.$1.compareTo(x.$1);
          return score != 0 ? score : a.rank.compareTo(b.rank);
        });
      }
      return out.take(limit).indexed.map((entry)=>entry.$2.copyWith(rank:entry.$1)).toList();
    },selected:only!=null?[only.plural]:tracksOnly?const ['tracks']:kinds);
    return ProviderResult(result.hits, {...result.warnings, ...warnings});
  }
  @override void close(){_client.close();}
}

/// Experimental anonymous Spotify web metadata adapter. Public embed session
/// only: no user accounts, app registration, personal API key or audio access.
class SpotifyProvider implements IncrementalDetailProvider, TrackSearchProvider, IdentitySearchProvider {
  @override Future<SourceDetail> extendDetail(MusicItem item,String url,DetailOptions options,SourceDetail previous)=>_spDetail(this,item,url,options,previous:previous);
  @override Future<SourceDetail> fetchDetail(MusicItem item,String url,DetailOptions options)=>_spDetail(this,item,url,options);
  static const defaultSearchHash='eff59fa0a3d026b88b56fddbcf4bdfa16a186b8175a5c1a358c072e053c2e5b0';
  static const albumHash='b9bfabef66ed756e5e13f68a942deb60bd4125ec1f1be8cc42769dc0259b4b10';
  final http.Client _client;final String searchHash;final Map<String,String> detailHashes;String? _token;int _expires=0;Future<String>? _bootstrap;
  SpotifyProvider({http.Client? client,this.searchHash=defaultSearchHash,this.detailHashes=const {}}):_client=client??http.Client();
  @override String get platform=>'Spotify';
  Future<String> _auth()async{
    if(_token!=null&&DateTime.now().millisecondsSinceEpoch<_expires-60000)return _token!;
    final f=_bootstrap??=_discover();try{return await f;}finally{if(identical(_bootstrap,f))_bootstrap=null;}
  }
  Future<String> _discover()async{
    // Any public track embed can seed a visitor session. This is not a result.
    final r=await checkedGet(_client,Uri.parse('https://open.spotify.com/embed/track/4uLU6hMCjMI75M1A2tKUQC'));
    final match=RegExp(r'''<script\b[^>]*\bid=["']__NEXT_DATA__["'][^>]*>([\s\S]*?)</script>''').firstMatch(r.body);
    if(match==null)throw StateError('Spotify anonymous embed session not found');
    final root=map(jsonDecode(match.group(1)!));final session=map(map(map(map(map(root['props'])['pageProps'])['state'])['settings'])['session']);
    final token=str(session['accessToken']);final expires=positive(session['accessTokenExpirationTimestampMs']);
    if(token.isEmpty||expires==null||session['isAnonymous']!=true)throw StateError('Spotify anonymous session missing or not anonymous');
    _token=token;_expires=expires;return token;
  }
  Future<Json> _gql(String op,String hash,Json vars,{bool retry=false})async{
    final url=Uri.https('api-partner.spotify.com','/pathfinder/v1/query',{'operationName':op,'variables':jsonEncode(vars),'extensions':jsonEncode({'persistedQuery':{'version':1,'sha256Hash':hash}})});
    for(var attempt=0;attempt<2;attempt++){
      final token=await _auth();RequestTelemetry.request(retry:retry||attempt>0);final r=await _client.get(url,headers:{..._headers,'Authorization':'Bearer $token','app-platform':'WebPlayer','Accept':'application/json'}).timeout(const Duration(seconds:12));
      if(r.statusCode==401&&attempt==0){_token=null;_expires=0;continue;}
      if(r.statusCode!=200)throw _ProviderHttpError(r.statusCode, url.host);
      final body=map(jsonDecode(r.body));final data=map(body['data']);if(data.isEmpty)throw StateError('Spotify $op failed; web query or hash may have changed');return data;
    }throw StateError('Spotify anonymous session expired');
  }
  List<Json> _artistRows(dynamic raw)=>(raw is List?raw:list(map(raw)['items'])).map(map).map((a)=>map(a['data']).isNotEmpty?map(a['data']):a).toList();
  String _artistName(Json a)=>firstText([map(a['profile'])['name'],a['name']]);
  List<String> _artists(dynamic raw)=>_artistRows(raw).map(_artistName).where((s)=>s.isNotEmpty).toList();
  Map<String,String> _artistIds(dynamic raw){
    final out=<String,String>{};
    final ambiguous=<String>{};
    for(final a in _artistRows(raw)){
      final name=_artistName(a);final uri=str(a['uri']);
      final id=firstText([a['id'],uri.startsWith('spotify:artist:')?uri.split(':').last:'']);
      if(name.isEmpty||!RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(id))continue;
      if(out.containsKey(name)&&out[name]!=id)ambiguous.add(name);
      out[name]=id;
    }
    out.removeWhere((key,value)=>ambiguous.contains(key));return out;
  }
  @override Future<ProviderResult> search(String query,{int limit=10})=>_search(query,limit,false);
  @override Future<ProviderResult> searchTracks(String query,{int limit=10})=>_search(query,limit,true);
  @override Future<ProviderResult> searchIdentity(MusicKind kind,String query,{int limit=10})=>_search(query,limit,kind==MusicKind.track,only:kind);
  Future<ProviderResult> _search(String query,int limit,bool tracksOnly,{MusicKind? only})async{
    final data=await _gql('searchDesktop',searchHash,{'searchTerm':query,'offset':0,'limit':math.min(limit,50),'numberOfTopResults':5,'includeAudiobooks':true,'includePreReleases':true,'includeAlbumPreReleases':false,'includeAuthors':false,'includeEpisodeContentRatingsV2':false});
    final root=map(data['searchV2']);if(root.isEmpty)throw StateError('Spotify searchV2 missing');final warnings=<String,String>{};final out=<Hit>[];
    for(final k in (only!=null?[only.plural]:tracksOnly?const ['tracks']:kinds)){final section={'artists':'artists','albums':'albumsV2','tracks':'tracksV2'}[k]!;final rows=list(map(root[section])['items']);
      if(!root.containsKey(section)){warnings[k]='response section missing';continue;}
      final pending=<Future<Hit?>>[];
      for(final raw in rows.take(limit)){final wrapper=map(raw);final x=map(k=='tracks'?map(wrapper['item'])['data']:wrapper['data']);final type=k.substring(0,k.length-1);final uri=str(x['uri']);final id=firstText([x['id'],uri.startsWith('spotify:$type:')?uri.split(':').last:'']);final title=firstText([x['name'],map(x['profile'])['name']]);if(!RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(id)||title.isEmpty)continue;
        final rank=pending.length;
        pending.add(()async{
          var artistData=x['artists'];var artists=_artists(artistData);var year=str(map(x['date'])['year']);
          if(only==null&&k=='albums'&&artists.isEmpty){try{final detail=map((await _gql('getAlbum',albumHash,{'uri':'spotify:album:$id','locale':'','offset':0,'limit':1}))['albumUnion']);artistData=detail['artists'];artists=_artists(artistData);year=str(map(detail['date'])['year']);}catch(e){warnings['album:$id']=safeError(e);}}
          return Hit(kind:k,platform:platform,releaseDate:firstText([map(x['date'])['isoString'],x['releaseDate']]),id:id,title:title,url:'https://open.spotify.com/$type/$id',artists:artists,durationMs:positive(map(x['duration'])['totalMilliseconds']),isrc:firstText([x['isrc'],map(x['externalIds'])['isrc']]),year:year,rank:rank,artistIds:_artistIds(artistData),
            rawReleaseType:k=='albums'?firstText([x['type'],x['albumType']]):'',
            artwork:parseSpotifyArtwork(x));
        }());
      }for(final h in await Future.wait(pending)){if(h!=null)out.add(h);}
    }return ProviderResult(out,warnings);
  }
  @override void close(){_client.close();}
}
