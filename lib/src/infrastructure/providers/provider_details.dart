part of 'providers.dart';

String _detailId(String url,String host,MusicKind kind){
  final u=Uri.parse(url);if(u.scheme!='https'||u.host!=host||u.userInfo.isNotEmpty)throw ArgumentError('Invalid $host URL');
  final parts=u.pathSegments;
  String id='';
  if(host=='open.spotify.com'){if(parts.length==2&&parts.first==kind.name)id=parts.last;if(!RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(id))throw ArgumentError('Invalid Spotify ID');return id;}
  if(kind==MusicKind.track){id=u.queryParameters['v']??'';if(!RegExp(r'^[\w-]{11}$').hasMatch(id))throw ArgumentError('Invalid video ID');}
  if(kind==MusicKind.artist){if(parts.length==2&&parts.first=='channel')id=parts.last;if(!RegExp(r'^UC[\w-]{22}$').hasMatch(id))throw ArgumentError('Invalid channel ID');}
  if(kind==MusicKind.album && host=='www.youtube.com'){
    final playlist=u.queryParameters['list'] ?? '';
    if(u.path!='/playlist' || !validYouTubePlaylistId(playlist)) throw ArgumentError('Invalid playlist URL');
    return playlist;
  }
  if(kind==MusicKind.album){if(host=='music.youtube.com'&&parts.length==2&&parts.first=='browse')id=parts.last;else id=u.queryParameters['list']??'';if(!RegExp(r'^(MPRE|OLAK5uy_)[\w-]+$').hasMatch(id))throw ArgumentError('Invalid album ID');}
  return id;
}
List<Hit> _uniqueChildren(List<Hit> input,DetailOptions o){
  final unique=<String,Hit>{};
  for(final h in input){final key='${h.kind}:${h.id}';final old=unique[key];
    unique[key]=old==null?h:retainHit(old,h);
  }
  final counts=<String,int>{};return [for(final h in unique.values)if(counts.update(h.kind,(n)=>n+1,ifAbsent:()=>1)<=(h.kind=='albums'?o.albumLimit:o.trackLimit))h];
}
Hit _root(MusicItem item,String p,String id,String url,{String? title,List<String>? artists,int? duration,String year='',String isrc='',String youtubeId=''})=>Hit(kind:item.kind.plural,platform:p,id:id,title:title??item.name,url:url,artists:artists??item.artists,durationMs:duration,year:year,isrc:isrc,youtubeId:youtubeId);
List<String> _namesOr(List<String> a,List<String> fallback)=>a.isEmpty?fallback:a;
Json _safeMeta(Json x,List<String> keys)=>{for(final k in keys)if(x[k]!=null)k:x[k]};
Hit? _ymChild(Json raw,String category,int rank,List<String> fallback){
  final x={...raw};if(musicNames(x['artists']).isEmpty)x['artists']=[for(final n in fallback){'name':n}];return parseYtMusicHit(x,category,rank);
}
class _YouTubeMusicSectionState extends CatalogPageState {
  final String playlistId;
  final int reportedTotal;
  final List<Hit> tracks;

  _YouTubeMusicSectionState(this.playlistId, this.reportedTotal, Iterable<Hit> tracks)
      : tracks = List.unmodifiable(tracks),
        super(const [], null, const {});
}

Future<SourceDetail> _ymDetail(YouTubeMusicProvider p,MusicItem item,String url,DetailOptions o,{SourceDetail? previous,bool retainVideoPreviews=false})async{
  final id=_detailId(url,'music.youtube.com',item.kind);final c=await p._clientFactory();final children=<Hit>[];final warnings=<String,String>{};
  try{
    if(item.kind==MusicKind.artist){
      final a=map(await c.getArtist(id));final name=firstText([a['name'],a['title']]);if(name.isEmpty)throw StateError('YM artist name missing');
      final sectionCoverage=<String,dynamic>{};
      final sectionStates = <String, CatalogPageState>{};
      final ownerPreviews = <Hit>[];
      final releaseSections = <List<Hit>>[];
      // Follow only the exact section endpoints exposed by this artist page.
      // Keep the small identity probe bounded; the actual Catalog call supplies
      // a previous sample, even after a persistent identity cache hit.
      final followTracks=previous!=null||o.trackLimit>30;
      final sectionWatch=Stopwatch()..start();
      for(final section in ['albums','singles','songs','videos']){
        final block=map(a[section]);final preview=list(block['results']);
        final isRelease=section=='albums'||section=='singles';
        final limit=isRelease?o.albumLimit:o.trackLimit;
        final browse=str(block['browseId']);final params=str(block['params']);
        final playlistId = !isRelease && followTracks ? artistSectionPlaylistId(browse) : null;
        final previousSection = previous?.root.id == id ? previous?.catalogState[section] : null;
        final reusable = playlistId != null && previousSection is _YouTubeMusicSectionState &&
            previousSection.playlistId == playlistId ? previousSection : null;
        var fetched=<dynamic>[];var followed=false;int? reportedTotal;
        String? failure;
        final standalone = isRelease && params.isEmpty &&
            _standaloneDiscographyId.hasMatch(browse);
        _YmDiscographyGrid? grid;
        try{
          final canFollowRelease=isRelease&&browse.isNotEmpty&&(params.isNotEmpty||standalone);
          if (reusable != null) {
            reportedTotal = reusable.reportedTotal;
          } else if((canFollowRelease||playlistId!=null)&&sectionWatch.elapsedMilliseconds>=8000){
            failure='Section time budget reached; preview retained';
          }else if(canFollowRelease){
            followed=true;
            if (standalone) {
              final response = await c.sendRequest('browse', {'browseId': browse})
                  .timeout(const Duration(seconds:5));
              grid = _parseStandaloneDiscography(response, limit);
              fetched = grid.rows;
              if (grid.skippedRows > 0) {
                failure = 'Some standalone discography rows could not be parsed; preview retained';
              }
            } else {
              fetched=await c.getArtistAlbums(browse,params,limit:limit).timeout(const Duration(seconds:5));
            }
          }else if(playlistId!=null){
            followed=true;
            final page=map(await c.getPlaylist(playlistId,limit:limit).timeout(const Duration(seconds:5)));
            if(page['tracks'] is! List)throw StateError('Artist section playlist tracks missing');
            fetched=list(page['tracks']);
            reportedTotal=positive(page['trackCount'])??int.tryParse(str(page['trackCount']));
          }
          if(followed&&fetched.isEmpty&&preview.isNotEmpty)failure='Section returned no items; preview retained';
        }catch(e){failure=safeError(e);}
        if(failure!=null)warnings[section]=failure;
        final category=isRelease?'albums':section;
        final byId=<String,Hit>{
          for (final track in reusable?.tracks ?? const <Hit>[]) track.id: track,
        };
        // Use the actual release-page order where available; keep preview
        // items as fallback. Songs/videos keep preview ranking.
        for(final raw in isRelease&&fetched.isNotEmpty?[...fetched,...preview]:[...preview,...fetched]){
          var h=_ymChild(map(raw),category,children.length+byId.length,[name]);
          if (section == 'albums' && h?.rawReleaseType == '') h = h!.copyWith(rawReleaseType: 'album');
          if(h==null)continue;
          final old=byId[h.id];byId[h.id]=old==null?h:retainHit(old,h);
        }
        final sectionRows = byId.values.take(limit).toList();
        children.addAll(sectionRows);
        if (isRelease) releaseSections.add(sectionRows);
        if (retainVideoPreviews && section == 'videos') {
          for (final raw in preview.take(15)) {
            final id = str(map(raw)['videoId']);
            final hit = byId[id];
            if (hit != null) ownerPreviews.add(hit);
          }
        }
        // The library exposes a bounded playlist snapshot, with no portable
        // continuation. Reuse only a complete, matching endpoint sample.
        if (reusable != null) {
          sectionStates[section] = reusable;
        } else if (playlistId != null && failure == null && reportedTotal != null &&
            reportedTotal > 0 && fetched.length == reportedTotal && byId.length == reportedTotal) {
          sectionStates[section] = _YouTubeMusicSectionState(playlistId, reportedTotal, byId.values);
        }
        sectionCoverage[section]={'preview_rows':preview.length,'endpoint_available':browse.isNotEmpty,'followed_endpoint':followed,'reused_section':reusable!=null,'fetched_rows':fetched.length,'unique_rows':byId.length,'returned':math.min(limit,byId.length),'limit':limit,if(reportedTotal!=null)'reported_total':reportedTotal,
          if (standalone) 'endpoint_mode': 'standalone_grid',
          if (grid != null) ...{
            'grid_continuation_available': grid.hasContinuation,
            'grid_rows_truncated': grid.truncated,
            'grid_skipped_rows': grid.skippedRows,
          },
          'coverage':failure!=null?'partial':reusable!=null?'reused_complete_section':!followed?'preview_only':grid!=null&&(grid.hasContinuation||grid.truncated)?'bounded_endpoint':reportedTotal!=null&&reportedTotal>0&&byId.length>=reportedTotal&&byId.length<=limit?'reported_total_reached':byId.length>=limit?'limit_reached':'bounded_endpoint',if(failure!=null)'warning':failure};
      }
      // The shared release cap must not silently exclude the Singles section.
      // Keep the small identity/owner probe's historical ordering unchanged.
      final discoveredReleaseCount = children.where((h) => h.kind == 'albums')
          .map((h) => h.id).toSet().length;
      if (!retainVideoPreviews) {
        final retained = _ymFairRows(releaseSections, o.albumLimit);
        children.removeWhere((h) => h.kind == 'albums');
        children.insertAll(0, retained);
      }
      // Album pages supply actual tracklists, not search results.
      final oldAlbums={for(final h in previous?.children??<Hit>[])if(h.kind=='albums')h.id:h};
      final oldCatalog=map(previous?.metadata['catalog']);final priorLimit=positive(oldCatalog['track_limit'])??0;
      final completed=list(oldCatalog['expanded_release_ids']).map(str).toSet();
      final expanded=<String>{};final expandWatch=Stopwatch()..start();var reused=0;
      final releases=children.where((h)=>h.kind=='albums').toList();
      for(final h in releases.take(o.expandAlbums)){
        final old=oldAlbums[h.id];
        if(old!=null&&completed.contains(h.id)&&old.releaseTracks.isNotEmpty&&old.releaseTracks.length<priorLimit){
          children[children.indexOf(h)]=retainHit(old,h);children.addAll(old.releaseTracks);expanded.add(h.id);reused++;continue;
        }
        if(expandWatch.elapsedMilliseconds>=10000){warnings['expansion_budget']='Stopped after bounded expansion time';break;}
        try{final a=map(await c.getAlbum(h.id).timeout(const Duration(seconds:4)));final shared=str(a['audioPlaylistId']);final tracks=<Hit>[];
          for(final row in list(a['tracks']).take(o.trackLimit)){final x=_ymChild(map(row),'songs',children.length+tracks.length,h.artists);if(x!=null)tracks.add(x);}
          final total=positive(a['trackCount']);final complete=tracks.isNotEmpty&&total!=null&&tracks.length==total&&tracks.length<o.trackLimit;
          children[children.indexOf(h)]=h.copyWith(youtubeId:shared.isEmpty?h.youtubeId:shared,releaseTracks:complete?tracks:const [],
              rawReleaseType:str(a['type']).isEmpty?null:str(a['type']),
              artwork:[...h.artwork,..._artwork([a['thumbnails']])],releaseMetadata:_safeMeta(a,['description','thumbnails','year','trackCount','type','duration']));children.addAll(tracks);if(complete)expanded.add(h.id);
        }catch(e){warnings['album:${h.id}']=safeError(e);}
      }
      final discoveredTrackCount = children.where((h) => h.kind == 'tracks')
          .map((h) => h.id).toSet().length;
      // Keep the historical Songs -> Videos -> release-track priority under
      // the shared track cap. Interleaving these sections can displace tracks
      // previously visible in a saturated catalog. Release tracklists remain
      // attached to their native releases even when the flat cap is reached.
      warnings['coverage']='Artist top songs/videos and bounded releases; not an exhaustive catalog';
      final boundedChildren = _uniqueChildren(children, o);
      // Preserve the provider's preview video IDs ahead of extra section
      // rows so owner probes keep the evidence from the artist landing page.
      final previewIds = ownerPreviews.map((hit) => hit.id).toSet();
      final evidenceChildren = [
        ...ownerPreviews,
        ...boundedChildren.where((hit) => hit.kind != 'tracks' || !previewIds.contains(hit.id)),
      ];
      return SourceDetail(_root(item,'YM',id,url,title:name,youtubeId:id).copyWith(artwork:googleArtworkVariants(_artwork([a['thumbnails']]))),children:evidenceChildren,metadata:{..._safeMeta(a,['description','thumbnails','subscribers','views']),'catalog':{'sections':sectionCoverage,'releases_found':discoveredReleaseCount,'releases_returned':boundedChildren.where((h)=>h.kind=='albums').length,'tracks_found':discoveredTrackCount,'tracks_returned':boundedChildren.where((h)=>h.kind=='tracks').length,'expanded_releases':expanded.length,'expanded_release_ids':expanded.toList(),'reused_releases':reused,'track_limit':o.trackLimit,'expansion_requested':o.expandAlbums}},warnings:warnings,catalogState:sectionStates);
    }
    if(item.kind==MusicKind.album){
      final browse=id.startsWith('OLAK')?await c.getAlbumBrowseId(id):id;if(browse==null||browse.isEmpty)throw StateError('YM album browseId missing');
      final a=map(await c.getAlbum(browse));final title=str(a['title']);if(title.isEmpty)throw StateError('YM album title missing');final names=musicNames(a['artists']);
      for(final raw in list(a['tracks']).take(o.trackLimit)){final h=_ymChild(map(raw),'songs',children.length,names);if(h!=null)children.add(h);}
      for(final row in list(a['artists']).map(map)){final aid=firstText([row['id'],row['browseId']]);final name=str(row['name']);if(RegExp(r'^UC[\w-]{22}$').hasMatch(aid)&&name.isNotEmpty)children.add(Hit(kind:'artists',platform:'YM',id:aid,title:name,url:'https://music.youtube.com/channel/$aid',youtubeId:aid));}
      if(positive(a['trackCount'])!=null&&positive(a['trackCount'])!>children.where((h)=>h.kind=='tracks').length)warnings['tracks']='Tracklist incomplete or limited';
      return SourceDetail(_root(item,'YM',browse,'https://music.youtube.com/browse/$browse',title:title,artists:names,year:str(a['year']),youtubeId:str(a['audioPlaylistId'])).copyWith(rawReleaseType:str(a['type']),artwork:googleArtworkVariants(_artwork([a['thumbnails']]))),children:children,metadata:_safeMeta(a,['description','thumbnails','year','trackCount','type','duration']),warnings:warnings);
    }
    final data=map(await c.getSong(id));final v=map(data['videoDetails']);final rawTitle=str(v['title']);if(str(v['videoId'])!=id||rawTitle.isEmpty)throw StateError('YM song metadata unavailable');
    var names = <String>[];
    var title = rawTitle;
    var videoType = '';
    Json? counterpart;
    int? duration=millis(v['lengthSeconds']);
    try{final watch=map(await c.getWatchPlaylist(videoId:id,limit:1));
      for(final raw in list(watch['tracks']).map(map).where((r)=>str(r['videoId'])==id).take(1)){
        videoType = str(raw['videoType']);
        counterpart = parseYtMusicWatchCounterpart(id, raw);
        final a=musicNames(raw['artists']);if(a.isNotEmpty)names=a;
        final trackTitle=str(raw['title']);if(trackTitle.isNotEmpty)title=trackTitle;
        duration=millis(raw['duration_seconds']??raw['duration'])??duration;
        for(final row in list(raw['artists']).map(map)){final aid=firstText([row['id'],row['browseId']]);final name=str(row['name']);if(RegExp(r'^UC[\w-]{22}$').hasMatch(aid)&&name.isNotEmpty)children.add(Hit(kind:'artists',platform:'YM',id:aid,title:name,url:'https://music.youtube.com/channel/$aid',youtubeId:aid));}
        final album=map(raw['album']);final albumId=firstText([album['id'],album['browseId']]);final albumName=str(album['name']);if(albumId.startsWith('MPRE')&&albumName.isNotEmpty)children.add(Hit(kind:'albums',platform:'YM',id:albumId,title:albumName,url:'https://music.youtube.com/browse/$albumId',artists:names));
      }
    }catch(e){warnings['watch_metadata']=safeError(e);}
    return SourceDetail(Hit(kind:'tracks',platform:'YM',id:id,url:url,
        title:cleanTrackTitle(title,names),rawTitle:rawTitle,artists:names,
        durationMs:duration,youtubeId:id,channelId:str(v['channelId']),videoType:videoType,
        profileName:str(v['author']),artwork:googleArtworkVariants(_artwork([v['thumbnail']]))),
        children:children,metadata:{
          ..._safeMeta(v,['thumbnail','lengthSeconds','viewCount','shortDescription']),
          if (counterpart != null) 'watch_counterpart':counterpart,
        },warnings:warnings);
  }finally{c.close();}
}
Hit _ytVideo(yt.Video v,int rank,{List<String>? names,bool tentative=true}){
  // The structured music panel may list music used in a video. Only use a
  // single entry that describes the video's own title, including its version.
  final music = v.musicData.singleOrNull;
  final artist = music?.artist?.trim() ?? '';
  final song = music?.song?.trim() ?? '';
  final credited = artist.isNotEmpty && song.isNotEmpty &&
      norm(cleanTrackTitle(v.title, [artist])) == norm(cleanTrackTitle(song, [artist]));
  final artists = credited ? [artist] : names ?? const <String>[];
  final id = v.id.toString();
  return Hit(kind:'tracks',platform:'Y',id:id,title:cleanTrackTitle(v.title,artists),
      url:'https://www.youtube.com/watch?v=$id',artists:artists,
      durationMs:positive(v.duration?.inMilliseconds),youtubeId:id,rank:rank,
      tentative:tentative,rawTitle:v.title,channelId:v.channelId.toString(),
      profileName:v.author,artwork:youtubeVideoArtwork(id));
}
class _YouTubeVideosState extends CatalogPageState {
  final List<Hit> videos;
  final YoutubeWebBootstrap? bootstrap;
  final int pages;

  _YouTubeVideosState(Iterable<Hit> videos, String? token,
      Set<String> visited, this.bootstrap, this.pages, {super.warning})
      : videos = List.unmodifiable(videos),
        super(const [], token == null ? null : {'token': token}, visited);
}

Future<SourceDetail?> _publicPlaylist(YouTubeProvider provider,MusicItem item,String url,String id,
    DetailOptions options,SourceDetail? previous) async {
  final web=provider._webClientFactory();
  final watch=Stopwatch()..start();
  final slots=<Hit>[];
  final visited=<String>{};
  final warnings=<String,String>{};
  var pages=0;
  String? next;
  late String title;
  YoutubeWebBootstrap? bootstrap;
  try {
    final cached=previous?.catalogState['playlist_slots'];
    if(cached is _YouTubeVideosState && previous!.root.id==id){
      slots.addAll(cached.videos);visited.addAll(cached.visited);
      bootstrap=cached.bootstrap;next=cached.next?['token'];pages=cached.pages;title=previous.root.title;
    } else {
      final response=await checkedGet(web,Uri.parse(url));
      final page=youtubePlaylistPage(response.body,id);
      if(page==null) return null;
      title=page.title;slots.addAll(page.slots);next=page.next;pages++;
      bootstrap=youtubeWebBootstrap(response.body);
    }
    final initialPages=pages;
    while(next!=null && slots.length<options.trackLimit && pages-initialPages<10 && watch.elapsed.inSeconds<10){
      final token=next;
      if(bootstrap==null || visited.contains(token)){
        warnings['tracks']='Missing client context or repeated playlist continuation';break;
      }
      try {
        RequestTelemetry.request();
        final response=await web.post(Uri.https('www.youtube.com','/youtubei/v1/browse',
          {if(bootstrap.key.isNotEmpty)'key':bootstrap.key}),
          headers:{..._headers,'Content-Type':'application/json'},
          body:jsonEncode({'context':bootstrap.context,'continuation':token})).timeout(const Duration(seconds:4));
        if(response.statusCode!=200) throw _ProviderHttpError(response.statusCode,'www.youtube.com');
        final page=youtubePlaylistContinuation(jsonDecode(response.body),id);
        if(page.slots.isEmpty){warnings['tracks']='No verified playlist slots on next page';break;}
        slots.addAll(page.slots);visited.add(token);next=page.next;pages++;
      }catch(error){warnings['tracks']=safeError(error);break;}
    }
    if(next!=null || slots.length>options.trackLimit) warnings.putIfAbsent('tracks',()=>'Additional playlist slots remain');
    return SourceDetail(_root(item,'Y',id,url,title:title.replaceFirst(RegExp(r'^Album - '),''),
          artists:item.artists,youtubeId:id).copyWith(rawReleaseType:id.startsWith('OLAK5uy_')?'':'playlist'),
      children:slots.take(options.trackLimit).toList(),warnings:warnings,
      metadata:{'catalog_method':'direct_playlist_tab','buffered_slots':slots.length,
        'continuation_remaining':next!=null},
      catalogState:{'playlist_slots':_YouTubeVideosState(slots,next,visited,bootstrap,pages)});
  }finally{web.close();}
}
Future<SourceDetail> _ytDetail(YouTubeProvider p,MusicItem item,String url,DetailOptions o,{SourceDetail? previous})async{
  final id=_detailId(url,'www.youtube.com',item.kind);final c=_youtubeClient();final children=<Hit>[];final warnings=<String,String>{};
  try{
    if(item.kind==MusicKind.artist){
      final seed=previous?.root;
      if(seed!=null&&(seed.id!=id||seed.platform!='Y'||seed.kind!='artists'))throw StateError('YouTube channel identity changed');
      final reusedRoot=seed!=null&&seed.title.trim().isNotEmpty;
      var name=seed?.title??'';
      var channelArtwork=seed?.artwork??const <Json>[];
      // The accepted Identity sample is sufficient to identify the page.
      // Do not make a second channel-header request a prerequisite.
      if(!reusedRoot){try{final a=await c.channels.get(id).timeout(const Duration(seconds:4));channelArtwork=[
        ...googleArtworkVariants(_artwork([a.logoUrl])),
        for(final image in _artwork([a.bannerUrl])) {...image,'role':ArtworkRole.artistBanner.name},
      ];
      name=a.title.replaceFirst(RegExp(r'\s+-\s+Topic$',caseSensitive:false),'');}catch(e){warnings['channel_header']=safeError(e);}}
      final positions=<String,int>{};
      void addHit(Hit h){
        if(h.channelId!=id||h.id.isEmpty)return;
        final at=positions[h.id];
        if(at!=null){final old=children[at];if((!hasVideoMetadata(old)&&hasVideoMetadata(h))||(hasVideoMetadata(old)==hasVideoMetadata(h)&&old.tentative&&!h.tentative))children[at]=h;return;}
        if(children.length<o.trackLimit){positions[h.id]=children.length;children.add(h);}
      }
      for(final h in previous?.children??const <Hit>[]){if(h.kind=='tracks')addHit(h);}
      final retained=children.length;
      final before=children.where(hasVideoMetadata).length;
      var webRows=0,hydrated=0,attempted=0,webPages=0;var webAttempted=false,webExhausted=false;
      final webPageDiagnostics=<Json>[];
      final webVideos = <String, Hit>{};
      final priorWeb = previous?.catalogState['videos'];
      _YouTubeVideosState? webState;
      var webRequests = 0;
      var webResumed = false;
      var webAccessLimited = false;
      bool accessLimited(int status) => status == 401 || status == 403 || status == 429;
      final metadataWatch=Stopwatch();final webDiagnostics=<String,dynamic>{};
      Future<void> readWeb()async{
        if(webAttempted)return;webAttempted=true;metadataWatch.start();
        final web=p._webClientFactory();
        try{
          String? next;
          YoutubeWebBootstrap? bootstrap;
          var truncated = false;
          final seenTokens = <String>{};
          void addWeb(List<Hit> batch) {
            for (final hit in batch) {
              webVideos.putIfAbsent(hit.id, () => hit);
              addHit(hit);
            }
            webRows = webVideos.length;
          }
          if (priorWeb is _YouTubeVideosState) {
            webResumed = true;
            webPages = priorWeb.pages;
            bootstrap = priorWeb.bootstrap;
            next = priorWeb.next?['token'];
            seenTokens.addAll(priorWeb.visited);
            addWeb(priorWeb.videos);
          } else {
            webRequests++;
            final r=await checkedGet(web,Uri.https('www.youtube.com','/channel/$id/videos',{'hl':'en','gl':'US'}),headers:const {'User-Agent':'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36','Accept':'text/html,application/xhtml+xml','Accept-Language':'en-US,en;q=0.9'}).timeout(const Duration(seconds:5));
            final actualName=youtubeChannelPageName(r.body,id);
            if(name.isEmpty&&actualName!=null)name=actualName;
            if(name.isEmpty){warnings['page_metadata']='Matching channel header not found';return;}
            final rows=parseYoutubeChannelVideos(r.body,id,name,limit:500,diagnostics:webDiagnostics,onContinuation:(token)=>next=token);
            if(rows.isEmpty){warnings['page_metadata']='No usable cards in selected Videos tab';return;}
            addWeb(rows);webPages=1;
            bootstrap=youtubeWebBootstrap(r.body);
            truncated=webDiagnostics['truncated']==true;
          }
          // Continue only the exact Videos tab response, not text search. All
          // requests use the anonymous public client bootstrap on this page.
          const webBudgetMs=8000;
          final startingPages = webPages;
          var restartNextTime = false;
          while(next!=null&&webRows<o.trackLimit&&webPages-startingPages<19&&metadataWatch.elapsedMilliseconds<webBudgetMs){
            final token=next!;
            if(seenTokens.contains(token)){warnings['web_continuation']='Repeated continuation';restartNextTime=true;break;}
            if(bootstrap==null){warnings['web_continuation']='Public page client context missing';break;}
            final d=<String,dynamic>{'page':webPages+1};webPageDiagnostics.add(d);
            try{
              final endpoint=Uri.https('www.youtube.com','/youtubei/v1/browse',{'prettyPrint':'false',if(bootstrap.key.isNotEmpty)'key':bootstrap.key});
              webRequests++;
              RequestTelemetry.request();
              final response=await web.post(endpoint,headers:const {'User-Agent':'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36','Content-Type':'application/json','Accept':'application/json','Accept-Language':'en-US,en;q=0.9','Origin':'https://www.youtube.com'},body:jsonEncode({'context':bootstrap.context,'continuation':token})).timeout(Duration(milliseconds:math.max(1,math.min(4000,webBudgetMs-metadataWatch.elapsedMilliseconds))));
              d['http_status']=response.statusCode;
              if(response.statusCode!=200){webAccessLimited=accessLimited(response.statusCode);warnings['web_continuation']='HTTP ${response.statusCode}';restartNextTime=response.statusCode==400||response.statusCode==404;break;}
              String? following;
              final batch=parseYoutubeChannelContinuation(jsonDecode(response.body),id,name,limit:500,diagnostics:d,onContinuation:(value)=>following=value);
              if(batch.isEmpty){warnings['web_continuation']='No supported video cards in continuation';break;}
              seenTokens.add(token);
              final prior=webRows;addWeb(batch);webPages++;next=following;truncated=truncated||d['truncated']==true;
              if(webRows==prior){warnings['web_continuation']='Continuation yielded no new video IDs';restartNextTime=true;break;}
            }catch(e){d['error']=safeError(e);warnings['web_continuation']='Continuation request failed';break;}
          }
          webExhausted=next==null&&!truncated&&!warnings.containsKey('web_continuation');
          if(next!=null&&webRows<o.trackLimit&&!warnings.containsKey('web_continuation'))warnings['web_continuation']='Stopped at web page/time budget';
          if (!truncated && !restartNextTime && (webExhausted || bootstrap != null)) {
            webState = _YouTubeVideosState(webVideos.values, next, seenTokens,
                bootstrap, webPages, warning: warnings['web_continuation']);
          }
          webDiagnostics['continuation_pages']=webPages-1;
          webDiagnostics['continuation_remaining']=next!=null;
          webDiagnostics['web_rows_retained']=children.where((h)=>webVideos.containsKey(h.id)).length;
          webDiagnostics['continuations']=webPageDiagnostics;
        } on _ProviderHttpError catch (error) {
          webAccessLimited = accessLimited(error.status);
          warnings['page_metadata'] = safeError(error);
        } catch(e){warnings['page_metadata']=safeError(e);}finally{web.close();metadataWatch.stop();}
      }
      // Direct HTML is independent of YoutubeExplode. Run it before expensive
      // library enumeration when the previous sample has incomplete metadata
      // or when the caller requests more rows than the validated sample holds.
      if(name.isEmpty||(o.youtubeMetadataBudget>0&&(priorWeb is _YouTubeVideosState||children.isEmpty||before<children.length||(previous!=null&&children.length<o.trackLimit))))await readWeb();
      if(name.isEmpty)throw StateError('YouTube channel header unavailable: ${warnings.values.join('; ')}');
      void add(yt.Video v){if(v.channelId.toString()!=id)return;final isMusic=v.title.trim().isNotEmpty&&!isExcludedMusicUpload(v.title)&&(isExplicitMusicUpload(v.title)||v.author.endsWith(' - Topic')||v.musicData.isNotEmpty);addHit(_ytVideo(v,children.length,names:[name],tentative:!isMusic));}
      var method=webRows>0?'direct_web':'uploads_playlist';var pages=0;
      final listingWatch=Stopwatch()..start();
      bool listingTimeLeft()=>listingWatch.elapsedMilliseconds<7000;
      Duration listingTimeout()=>Duration(milliseconds:math.max(1,math.min(4000,7000-listingWatch.elapsedMilliseconds)));
      if(!webAccessLimited&&children.length<o.trackLimit&&!webExhausted){
        try{await for(final v in c.channels.getUploads(id).take(o.trackLimit).timeout(listingTimeout())){add(v);if(!listingTimeLeft()||children.length>=o.trackLimit)break;}}catch(e){warnings['uploads']=safeError(e);}
      }
      if(!webAccessLimited&&children.length<o.trackLimit&&!webExhausted&&listingTimeLeft()){
        method=webRows>0?'direct_web+channel_videos_page':'channel_videos_page';
        try{
          yt.ChannelUploadsList? page=await c.channels.getUploadsFromPage(id).timeout(listingTimeout());
          final pageIds=<String>{};
          while(page!=null&&children.length<o.trackLimit&&pages<30&&listingTimeLeft()){
            pages++;var newIds=0;
            for(final v in page){if(pageIds.add(v.id.toString()))newIds++;add(v);if(children.length>=o.trackLimit)break;}
            if(children.length>=o.trackLimit||newIds==0||!listingTimeLeft())break;
            page=await page.nextPage().timeout(listingTimeout());
          }
        }catch(e){warnings['channel_page']=safeError(e);}
      }
      if(!webAccessLimited&&children.isEmpty&&listingTimeLeft()){
        method='uploads_playlist_direct';
        try{await for(final v in c.playlists.getVideos('UU${id.substring(2)}').take(o.trackLimit).timeout(listingTimeout())){add(v);if(!listingTimeLeft()||children.length>=o.trackLimit)break;}}catch(e){warnings['uploads_playlist_direct']=safeError(e);}
      }
      if(!listingTimeLeft())warnings['listing_budget']='Stopped at bounded channel listing time';
      if(!webAccessLimited&&o.youtubeMetadataBudget>0&&(children.isEmpty||children.any((h)=>!hasVideoMetadata(h)))){
        await readWeb();metadataWatch.start();
        final pending=children.where((h)=>!hasVideoMetadata(h)).take(webAccessLimited ? 0 : o.youtubeMetadataBudget).toList();
        for(var i=0;i<pending.length;i+=3){
          if(metadataWatch.elapsedMilliseconds>=9000){warnings['metadata_budget']='Stopped at metadata time budget';break;}
          final batch=pending.skip(i).take(3).toList();attempted+=batch.length;
          await Future.wait(batch.map((old)async{
            try{final v=await c.videos.get(old.id).timeout(Duration(milliseconds:math.max(1,math.min(3000,9000-metadataWatch.elapsedMilliseconds))));
              if(v.id.toString()!=old.id||v.channelId.toString()!=id)return;
              final h=_ytVideo(v,old.rank,names:[name],tentative:isExcludedMusicUpload(v.title)||!(isExplicitMusicUpload(v.title)||v.author.endsWith(' - Topic')||v.musicData.isNotEmpty));
              if(hasVideoMetadata(h)){addHit(h);hydrated++;}
            }catch(e){warnings['video_metadata']=safeError(e);}
          }));
        }
        metadataWatch.stop();
      }
      final usable=children.where(hasVideoMetadata).length;
      if(usable<children.length)warnings['incomplete_video_metadata']='Some video IDs have no usable title/duration; retained as candidates only';
      if(children.isEmpty)warnings['uploads_empty']='No direct channel upload path returned videos';
      if(children.length>=o.trackLimit)warnings['tracks']='Track limit reached';
      warnings['coverage']='Channel uploads only; albums supplied by linked YM album pages; non-music uploads remain candidates';return SourceDetail(_root(item,'Y',id,url,title:name,youtubeId:id).copyWith(artwork:channelArtwork),children:children,metadata:{'catalog_method':method,'pages':pages,'reused_channel_identity':reusedRoot,'retained_sample_videos':retained,'direct_web_attempted':webAttempted,'direct_web_requests':webRequests,'direct_web_resumed':webResumed,'direct_videos':children.length,'usable_video_metadata':usable,'id_only_or_incomplete':children.length-usable,'metadata_before_fallback':before,'direct_web_rows':webRows,'direct_web_pages':webPages,'direct_web_exhausted':webExhausted,'direct_web_diagnostics':webDiagnostics,'hydration_attempted':attempted,'hydrated_videos':hydrated},warnings:warnings,catalogState:{'videos': webState ?? CatalogPageState(const [], null, const {}, warning: 'No reusable Videos state')});
    }
    if(item.kind==MusicKind.album){
      final page=await _publicPlaylist(p,item,url,id,o,previous);
      if(page!=null)return page;
      final a=await c.playlists.get(id);try{await for(final v in c.playlists.getVideos(id).take(o.trackLimit)){children.add(_ytVideo(v,children.length,tentative:false));}}catch(e){warnings['tracks']=safeError(e);}if(children.isEmpty)warnings['tracks']='Direct playlist returned no videos';else if(children.length>=o.trackLimit)warnings['tracks']='Track limit reached';
      return SourceDetail(_root(item,'Y',id,url,title:a.title.replaceFirst(RegExp(r'^Album - '),''),artists:item.artists,youtubeId:id).copyWith(rawReleaseType:id.startsWith('OLAK5uy_')?'':'playlist'),children:children,warnings:warnings);}
    final v=await c.videos.get(id);
    if (v.id.toString() != id || v.title.trim().isEmpty) {
      throw StateError('YouTube video metadata unavailable');
    }
    return SourceDetail(_ytVideo(v,0,tentative:false), metadata: {
      if (v.musicData.isNotEmpty)
        'music': [
          for (final entry in v.musicData)
            {'song':entry.song,'artist':entry.artist,'album':entry.album,'image':entry.image?.toString()},
        ],
    });
  }finally{c.close();}
}
Hit? _scHit(Json x,String kind,int rank){
  final id=firstText([x['id'],x['urn']]);final url=str(x['permalink_url']);final title=str(kind=='artists'?x['username']:x['title']);if(id.isEmpty||title.isEmpty||Uri.tryParse(url)?.host!='soundcloud.com')return null;
  final declaredType = firstText([x['set_type'], x['playlist_type']]);
  final normalized = ReleaseType.fromProvider(declaredType);
  final releaseType = switch (normalized) {
    ReleaseType.album || ReleaseType.ep || ReleaseType.single || ReleaseType.compilation => declaredType,
    _ => x['is_album'] == true ? 'album' : 'playlist',
  };
  final user=map(x['user']);final pub=map(x['publisher_metadata']);final credited=firstText([x['metadata_artist'],pub['artist']]);final artist=firstText([credited,user['username']]);final names=kind=='artists'||artist.isEmpty?<String>[]:[artist];
  return Hit(kind:kind,platform:'SC',providerVerified:x['verified']==true,popularity:positive(kind=='artists'?x['followers_count']:x['playback_count']),releaseDate:str(x['release_date']),id:id,title:kind=='tracks'?cleanTrackTitle(title,names):title,url:url,artists:names,rank:rank,durationMs:positive(x['full_duration'])??positive(x['duration']),isrc:firstText([x['isrc'],pub['isrc']]),year:str(x['release_date']).split('-').first,tentative:kind=='tracks'&&credited.isEmpty,profileId:firstText([user['id'],user['urn']]),profileName:str(user['username']),profileUrl:kind=='artists'?url:str(user['permalink_url']),
    rawReleaseType:kind=='albums'?releaseType:'',
    releaseMetadata:kind=='albums'?_safeMeta(x,['is_album','playlist_type','set_type','track_count']):const {},
    artwork:soundCloudArtworkVariants(_artwork([if(kind=='artists') x['avatar_url'] else x['artwork_url']])));
}
Future<dynamic> _scGet(SoundCloudProvider p,String path,Map<String,String> args)async{
  final clientId=await p._id();final r=await checkedGet(p._client,Uri.https('api-v2.soundcloud.com',path,{...args,'client_id':clientId}));return jsonDecode(r.body);
}
Future<SourceDetail> _scDetail(SoundCloudProvider p,MusicItem item,String url,DetailOptions o,{SourceDetail? previous})async{
  final u=Uri.parse(url);if(u.scheme!='https'||u.host!='soundcloud.com'||u.userInfo.isNotEmpty)throw ArgumentError('Invalid SoundCloud URL');
  final x=map(await _scGet(p,'/resolve',{'url':url}));final expected={'artists':'user','albums':'playlist','tracks':'track'}[item.kind.plural];if(x['kind']!=expected)throw StateError('SoundCloud resource type mismatch');
  final root=_scHit(x,item.kind.plural,0);if(root==null)throw StateError('SC metadata missing');final children=<Hit>[];final warnings=<String,String>{};
  final states=<String,CatalogPageState>{};final coverage=<String,dynamic>{};
  if(item.kind==MusicKind.artist){
    if(previous!=null&&previous.root.id!=root.id)throw StateError('SoundCloud profile changed');
    for(final entry in {'tracks':o.trackLimit,'albums':o.albumLimit}.entries){
      final path='/users/${root.id}/${entry.key=='albums'?'playlists':'tracks'}';
      final prior = previous?.catalogState[entry.key];
      var requests = 0;
      final page = await readCatalogPages(
        path: path,
        limit: entry.value,
        fetch: (args) {
          requests++;
          return _scGet(p, path, args);
        },
        accept: (row) => (row['kind'] == null || row['kind'] == (entry.key == 'albums' ? 'playlist' : 'track')),
        previous: prior,
      );
      states[entry.key] = page;
      final candidates = page.rows.take(entry.value).toList();
      final parsed = candidates
          .map((row) => _scHit(row, entry.key, 0))
          .whereType<Hit>().toList();
      children.addAll(parsed.indexed.map((entry) => entry.$2.copyWith(rank: entry.$1)));
      final reported = entry.key == 'tracks' ? positive(x['track_count']) : null;
      final buffered = page.rows.length > entry.value;
      coverage[entry.key] = {
        'endpoint': entry.key == 'tracks' ? 'profile_uploads' : 'profile_playlists',
        'returned': parsed.length,
        'raw_unique': page.rows.length,
        'rejected_metadata': candidates.length - parsed.length,
        'page_requests': requests,
        'pages_read': page.visited.length,
        'has_more': !page.exhausted || buffered,
        'cursor_exhausted': page.exhausted,
        'resumed': prior != null,
        if (reported != null) 'profile_reported_tracks': reported,
      };
      if (page.warning != null) {
        warnings[entry.key] = page.warning!;
      } else if (!page.exhausted || buffered) {
        warnings[entry.key] = 'Catalog limit reached; continuation available';
      }
      if (parsed.length < candidates.length) {
        warnings['${entry.key}_metadata'] = 'Some public rows lacked usable metadata';
      }
      if (page.exhausted && !buffered && reported != null && reported > parsed.length) {
        warnings['track_count'] = 'Profile reports $reported tracks; public uploads returned ${parsed.length}. '
            'Provider did not expose the reason for the difference.';
      }
    }
    // Label-managed profiles may list releases with no profile uploads.
    // Read one directly linked, owned release, within the expansion budget.
    if (o.expandAlbums > 0 && o.trackLimit > 0 && states['tracks']?.exhausted == true &&
        !children.any((hit) => hit.kind == 'tracks')) {
      final release = children.where((hit) => hit.kind == 'albums' &&
          hit.profileId == root.id && hit.releaseType == ReleaseType.album).firstOrNull;
      if (release != null) {
        final retained = previous?.children.where((hit) => hit.kind == 'tracks').toList();
        if (retained != null && retained.isNotEmpty) {
          children.addAll(retained);
        } else {
          try {
            final detail = await _scDetail(p,
                MusicItem(kind: MusicKind.album, name: release.title,
                    artists: release.artists, links: {'SC': release.url}),
                release.url,
                DetailOptions(trackLimit: math.min(o.trackLimit, 12), expandAlbums: 0));
            if (detail.root.id == release.id && detail.root.profileId == root.id) {
              children.addAll(detail.children.where((hit) => hit.kind == 'tracks' &&
                  hit.profileId == root.id));
            }
          } catch (error) {
            warnings['release_sample'] = safeError(error);
          }
        }
      }
    }
  }else if(item.kind==MusicKind.album){
    for(final row in list(x['tracks']).take(o.trackLimit)){var raw=map(row);if(str(raw['title']).isEmpty&&str(raw['id']).isNotEmpty){try{raw=map(await _scGet(p,'/tracks/${str(raw['id'])}',{}));}catch(e){warnings['track:${raw['id']}']=safeError(e);continue;}}final h=_scHit(raw,'tracks',children.length);if(h!=null)children.add(h);}
    if((positive(x['track_count'])??0)>children.length)warnings['tracks']='Tracklist incomplete or limited';
  }else{final user=map(x['user']);final h=_scHit(user,'artists',0);if(h!=null)children.add(h.copyWith(tentative:!credits(root.artists).contains(norm(h.title))||root.tentative));}
  return SourceDetail(root,children:item.kind==MusicKind.album?children:_uniqueChildren(children,o),metadata:{..._safeMeta(x,['description','artwork_url','avatar_url','track_count','full_duration','release_date','duration','access','followers_count']),if(coverage.isNotEmpty)'catalog':coverage},warnings:warnings,catalogState:states);
}

// Spotify's web queries can change. Keep the search adapter untouched and
// allow callers to override detail hashes without supplying credentials.
const _spotifyDetailHashes={
  'queryArtistOverview':'9f8134ef565e78621f1e1793555bd6633c5ac144ae0f89604ed3ae3f80b3c8e6',
  'queryArtistDiscographyAll':'5e07d323febb57b4a56a42abbf781490e58764aa45feb6e3dc0591564fc56599',
  'getTrack':'a8ef9e9f02b836feb0da3003c31dbb30decc6f4b473ef89ca88c882386d668de',
  'getAlbum':'11c9cad9cb24c4f9e25ef9456f68621cfd6006a90f679e729c1d2f2fd70dfe16',
};
Future<Json> _spQuery(SpotifyProvider p,String op,Json vars)async{
  final hashes=<String>{if(p.detailHashes[op]!=null)p.detailHashes[op]!,if(op=='getAlbum')SpotifyProvider.albumHash,if(_spotifyDetailHashes[op]!=null)_spotifyDetailHashes[op]!};
  Object? last;
  for (final (index, hash) in hashes.indexed) {
    try {
      return await p._gql(op, hash, vars, retry: index > 0);
    } on _ProviderHttpError catch (error) {
      if (error.status != 400) rethrow;
      last = error;
    } on TimeoutException {
      rethrow;
    } on StateError catch (error) {
      last = error;
    }
  }throw StateError('Spotify $op: ${last==null?'missing hash':safeError(last)}');
}
Json _spUnion(Json data,List<String> keys){for(final k in keys){final x=map(data[k]);if(x.isNotEmpty&&x['__typename']!='NotFound'&&x['__typename']!='RestrictedContent')return x;}throw StateError('Spotify detail response missing: ${keys.join('/')}');}
String _spId(Json x,String kind){final uri=str(x['uri']);if(uri.startsWith('spotify:$kind:'))return uri.split(':').last;final type=str(x['__typename']).toLowerCase();return type==kind?str(x['id']):'';}
// Only traverse the specific catalog containers passed by the caller, not
// the entire page (which also contains recommendations and other artists).
Iterable<Json> _spNodes(dynamic raw,String type)sync*{
  if(raw is List){for(final child in raw){yield* _spNodes(child,type);}return;}
  if(raw is! Map)return;final x=map(raw);if(_spId(x,type).isNotEmpty&&firstText([x['name'],map(x['profile'])['name']]).isNotEmpty){yield x;return;}
  for(final key in ['items','data','item','track','trackUnion','album','albumUnion','releases','release','artists','artist','artistUnion']){if(x.containsKey(key))yield* _spNodes(x[key],type);}
}
Hit? _spHit(SpotifyProvider p,Json x,String kind,int rank,{List<String> fallback=const [],String artistId=''}){
  final type=kind.substring(0,kind.length-1);final id=_spId(x,type);final title=firstText([x['name'],map(x['profile'])['name']]);if(!RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(id)||title.isEmpty)return null;
  final rawArtists=x['artists'];final names=p._artists(rawArtists);final ids=p._artistIds(rawArtists);
  return Hit(kind:kind,platform:'Spotify',releaseDate:firstText([map(x['date'])['isoString'],x['releaseDate']]),id:id,title:title,url:'https://open.spotify.com/$type/$id',artists:kind=='artists'?[]:_namesOr(names,fallback),artistIds:ids.isNotEmpty?ids:artistId.isNotEmpty&&fallback.length==1?{fallback.first:artistId}:{},durationMs:positive(map(x['duration'])['totalMilliseconds'])??positive(map(x['trackDuration'])['totalMilliseconds'])??positive(x['durationMs'])??positive(x['duration_ms']),year:firstText([map(x['date'])['year'],str(map(x['date'])['isoString']).split('-').first,str(x['releaseDate']).split('-').first]),isrc:firstText([x['isrc'],map(x['externalIds'])['isrc']]),rank:rank,artwork:parseSpotifyArtwork(x),
    rawReleaseType:kind=='albums'?firstText([x['type'],x['albumType']]):'',
    releaseMetadata:kind=='albums'?_safeMeta(x,['date','type','label','coverArt','copyright','totalTracks']):const {});
}
Future<Json> _spAlbum(SpotifyProvider p,String id,int limit,int offset)async=>_spUnion(await _spQuery(p,'getAlbum',{'uri':'spotify:album:$id','locale':'','offset':offset,'limit':limit}),['albumUnion','album']);
Future<List<Hit>> _spAlbumTracks(SpotifyProvider p,String id,Json first,DetailOptions o,Map<String,String> warnings)async{
  final out = <Hit>[];
  final seenPages = <String>{};
  final names = p._artists(first['artists']);
  final deadline = Stopwatch()..start();
  const budget = Duration(seconds: 5);
  var album = first;
  var offset = 0;
  int? total;
  for (var pages = 0; pages < 12; pages++) {
    if (_spId(album, 'album') != id) {
      warnings['tracks'] = 'Spotify tracklist page belongs to another release';
      break;
    }
    final block = map(album['tracksV2'] ?? album['tracks']);
    final rows = list(block['items']);
    total = int.tryParse(str(block['totalCount'])) ??
        int.tryParse(str(album['totalTracks'])) ?? total;
    if (block['items'] is! List || rows.isEmpty) {
      if (block['items'] is! List || (total != null && offset < total)) {
        warnings['tracks'] = 'Spotify tracklist page is missing or empty before the reported end';
      }
      return out;
    }
    final page = _spNodes(rows, 'track')
        .map((row) => _spHit(p, row, 'tracks', 0, fallback: names))
        .whereType<Hit>().toList();
    final signature = page.map((hit) => hit.id).join(',');
    if (page.isNotEmpty && !seenPages.add(signature)) {
      warnings['tracks'] = 'Spotify returned a repeated tracklist page';
      break;
    }
    if (page.length != rows.length) {
      warnings['tracks'] = 'Some Spotify tracklist slots lacked usable metadata';
    }
    for (final hit in page.take(o.trackLimit - out.length)) {
      out.add(hit.copyWith(rank: out.length));
    }
    offset += rows.length;
    if (total != null && offset >= total && out.length == offset) return out;
    if (out.length >= o.trackLimit || offset >= o.trackLimit) {
      warnings['tracks'] ??= 'Track limit reached';
      break;
    }
    if (total != null && offset >= total) return out;
    if (pages == 11 || deadline.elapsed >= budget) {
      warnings['tracks'] ??= 'Spotify tracklist page budget reached';
      break;
    }
    try {
      album = await _spAlbum(p, id, math.min(50, o.trackLimit - offset), offset)
          .timeout(budget - deadline.elapsed);
    } catch (error) {
      warnings['tracks'] = safeError(error);
      break;
    }
  }
  return out;
}
Future<SourceDetail> _spDetail(SpotifyProvider p,MusicItem item,String url,DetailOptions o,{SourceDetail? previous})async{
  final id=_detailId(url,'open.spotify.com',item.kind);final children=<Hit>[];final warnings=<String,String>{};
  if(item.kind==MusicKind.album){final a=await _spAlbum(p,id,math.min(50,o.trackLimit),0);final root=_spHit(p,a,'albums',0);if(root==null||root.id!=id)throw StateError('Spotify album metadata missing');children.addAll(await _spAlbumTracks(p,id,a,o,warnings));for(final r in _spNodes(a['artists'],'artist')){final h=_spHit(p,r,'artists',children.length);if(h!=null)children.add(h);}return SourceDetail(root,children:children,metadata:_safeMeta(a,['date','type','label','coverArt','copyright','totalTracks']),warnings:warnings);}
  if (item.kind == MusicKind.track) {
    final track = _spUnion(await _spQuery(
        p, 'getTrack', {'uri': 'spotify:track:$id', 'locale': ''}),
        ['trackUnion', 'track']);
    final credits = <String, Json>{
      for (final artist in _spNodes(
        [track['artists'], track['firstArtist'], track['otherArtists']], 'artist'))
        _spId(artist, 'artist'): artist,
    };
    final root = _spHit(p, {...track, 'artists': credits.values.toList()}, 'tracks', 0);
    if (root == null || root.id != id) {
      throw StateError('Spotify track metadata missing');
    }
    for (final credit in credits.values) {
      final artist = _spHit(p, credit, 'artists', children.length);
      if (artist != null) children.add(artist);
    }
    for (final row in _spNodes(track['albumOfTrack'] ?? track['album'], 'album')) {
      final album = _spHit(p, row, 'albums', children.length, fallback: root.artists);
      if (album != null) children.add(album);
    }
    return SourceDetail(root, children: children, metadata: _safeMeta(track,
        ['duration', 'playcount', 'trackNumber', 'discNumber', 'contentRating', 'externalIds']));
  }
  final a=_spUnion(await _spQuery(p,'queryArtistOverview',{'uri':'spotify:artist:$id','locale':'','includePrerelease':true}),['artistUnion','artist']);final root=_spHit(p,a,'artists',0);if(root==null||root.id!=id)throw StateError('Spotify artist metadata missing');final d=map(a['discography']);
  for(final x in _spNodes(d['topTracks']??a['topTracks'],'track')){final h=_spHit(p,x,'tracks',children.length,fallback:[root.title],artistId:id);if(h!=null)children.add(h);}
  final releases=<String,Hit>{};final sizes=<String,int>{};final fullAlbums=<String>{};
  void add(dynamic raw,{bool full=false}){for(final x in _spNodes(raw,'album')){var h=_spHit(p,x,'albums',releases.length,fallback:[root.title],artistId:id);if(h==null)continue;if(full&&h.rawReleaseType.isEmpty)h=h.copyWith(rawReleaseType:'album');final count=positive(x['totalTracks'])??positive(x['trackCount'])??positive(map(x['tracks'])['totalCount'])??positive(map(x['tracksV2'])['totalCount']);if(count!=null)sizes[h.id]=count;if(full||str(x['type']).toUpperCase()=='ALBUM')fullAlbums.add(h.id);if(releases.length<o.albumLimit)releases.putIfAbsent(h.id,()=>h!);}}
  // Buffer actual discography pages by release ID and advance by raw group
  // count, not unique releases. Reuse the offset only within this artist.
  final priorDiscography=previous?.root.id==id?previous?.catalogState['discography']:null;
  final discography=await readOffsetCatalogPages(limit:o.albumLimit,
    previous:priorDiscography,keyOf:(x){final key=_spId(x,'album');return RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(key)?key:'';},
    fetch:(offset,pageSize)async{
      final page=_spUnion(await _spQuery(p,'queryArtistDiscographyAll',{'uri':'spotify:artist:$id','offset':offset,'limit':pageSize}).timeout(const Duration(seconds:5)),['artistUnion','artist']);
      if(_spId(page,'artist').isNotEmpty&&_spId(page,'artist')!=id)throw StateError('Discography artist mismatch');
      final block=map(map(page['discography'])['all']);
      if(block['items'] is! List)throw StateError('Discography items missing');
      final slots=list(block['items']);
      final total=int.tryParse(str(block['totalCount']));
      return OffsetCatalogBatch(_spNodes(slots,'album').toList(),slotCount:slots.length,totalSlots:total);
    });
  add(discography.rows);
  if(discography.warning!=null)warnings['discography']=discography.warning!;
  else if(!discography.exhausted||discography.rows.length>o.albumLimit)warnings['discography']='Release limit reached; buffered editions or further pages available';
  for(final k in ['popularReleases','albums','singles','compilations']){add(d[k],full:k=='albums');}add(d['latest']);
  final ordered=releases.values.toList()..sort((a,b){final x=(sizes[a.id]??(fullAlbums.contains(a.id)?10:1));final y=(sizes[b.id]??(fullAlbums.contains(b.id)?10:1));final c=y.compareTo(x);return c!=0?c:a.rank.compareTo(b.rank);});
  final oldAlbums={for(final h in previous?.children??<Hit>[])if(h.kind=='albums')h.id:h};
  final oldCatalog=map(previous?.metadata['catalog']);final priorLimit=positive(oldCatalog['track_limit'])??0;
  final completed=list(oldCatalog['expanded_release_ids']).map(str).toSet();
  final expanded=<String>{};final watch=Stopwatch()..start();final selected=ordered.take(o.expandAlbums).toList();final pending=<Hit>[];var reused=0;
  for(final h in selected){final old=oldAlbums[h.id];if(old!=null&&completed.contains(h.id)&&old.releaseTracks.isNotEmpty&&old.releaseTracks.length<priorLimit){releases[h.id]=retainHit(old,h);children.addAll(old.releaseTracks);expanded.add(h.id);reused++;}else{pending.add(h);}}
  for(var i=0;i<pending.length;i+=3){
    if(watch.elapsedMilliseconds>=10000){warnings['expansion_budget']='Stopped after bounded expansion time';break;}
    if(children.where((h)=>h.kind=='tracks').map((h)=>h.id).toSet().length>=o.trackLimit){warnings['tracks']='Track limit reached';break;}
    final batch=await Future.wait(pending.skip(i).take(3).map((album)async{
      final localWarnings=<String,String>{};
      try{final x=await _spAlbum(p,album.id,math.min(50,o.trackLimit),0).timeout(const Duration(seconds:5));final tracks=await _spAlbumTracks(p,album.id,x,o,localWarnings);final actual=_spHit(p,x,'albums',album.rank,fallback:album.artists,artistId:id);final total=positive(map(x['tracksV2']??x['tracks'])['totalCount'])??positive(x['totalTracks']);return (album,actual,tracks,localWarnings,total!=null&&tracks.length==total);}
      catch(e){return (album,null as Hit?,<Hit>[],{'fetch':safeError(e)},false);}
    }));
    for(final (album,actual,tracks,notes,allTracks) in batch){if(actual!=null||tracks.isNotEmpty){final complete=allTracks&&notes.isEmpty&&tracks.isNotEmpty&&tracks.length<o.trackLimit;if(complete)expanded.add(album.id);if(actual!=null&&actual.id==album.id)releases[album.id]=actual.copyWith(releaseTracks:complete?tracks:const []);children.addAll(tracks);}for(final e in notes.entries){warnings['album:${album.id}:${e.key}']=e.value;}}
  }
  children.addAll(releases.values);
  warnings['coverage']='Top tracks and bounded album expansion; artist catalog may be incomplete';return SourceDetail(root,children:_uniqueChildren(children,o),metadata:{..._safeMeta(a,['profile','stats','visuals']),'catalog':{'discography':{'buffered_releases':discography.rows.length,'pages_read':discography.visited.length,'exhausted':discography.exhausted,'has_more':!discography.exhausted||discography.rows.length>o.albumLimit,'resumed':priorDiscography!=null,'new_pages':discography.visited.length-(priorDiscography?.visited.length??0)},'releases_found':releases.length,'expanded_releases':expanded.length,'expanded_release_ids':expanded.toList(),'reused_releases':reused,'track_limit':o.trackLimit,'expansion_requested':o.expandAlbums,'unexpanded_releases':releases.length-expanded.length}},warnings:warnings,catalogState:{'discography':discography});
}
