import 'catalog_paging.dart';

typedef Json = Map<String, dynamic>;
const platforms = ['YM', 'Y', 'Spotify', 'SC'];
const kinds = ['artists', 'albums', 'tracks'];

enum ReleaseType {
  album, ep, single, compilation, playlist, track, unknown;

  static ReleaseType fromProvider(String value) => switch (value.trim().toLowerCase()) {
    'album' => album,
    'ep' => ep,
    'single' || 'singles' => single,
    'compilation' => compilation,
    'playlist' || 'set' => playlist,
    'track' => track,
    _ => unknown,
  };
}

class Hit {
  final String kind, platform, id, title, url, youtubeId, isrc, year;
  final String profileId, profileName, profileUrl;
  final String rawTitle, videoType, channelId;
  final Map<String,String> artistIds;
  final List<String> artists;
  final List<Hit> releaseTracks;
  final Json releaseMetadata;
  final List<Json> artwork;
  final String rawReleaseType;
  final bool providerVerified;
  final int? popularity;
  final String releaseDate;
  final int? durationMs;
  final int rank;
  final bool tentative;
  const Hit({required this.kind, required this.platform, required this.id,
    required this.title, required this.url, this.artists = const [],
    this.durationMs, this.rank = 0, this.youtubeId = '', this.isrc = '',
    this.year = '', this.tentative = false, this.profileId = '',
    this.profileName = '', this.profileUrl = '', this.rawTitle = '',
    this.videoType = '', this.channelId = '', this.artistIds = const {}, this.releaseTracks = const [], this.releaseMetadata = const {}, this.artwork = const [], this.rawReleaseType = '', this.providerVerified=false,this.popularity,this.releaseDate=''});
  Hit copyWith({String? platform, String? id, String? url, bool? tentative, String? title, List<String>? artists, Map<String,String>? artistIds, String? youtubeId, List<Hit>? releaseTracks, String? year, String? isrc, int? durationMs, int? rank, Json? releaseMetadata, List<Json>? artwork, String? rawReleaseType, bool? providerVerified,int? popularity,String? releaseDate}) => Hit(
    kind: kind, platform: platform ?? this.platform, id: id ?? this.id,
    title: title ?? this.title, url: url ?? this.url, artists: artists ?? this.artists, durationMs: durationMs ?? this.durationMs,
    rank: rank ?? this.rank, youtubeId: youtubeId ?? this.youtubeId, isrc: isrc ?? this.isrc, year: year ?? this.year,
    tentative: tentative ?? this.tentative, profileId: profileId,
    providerVerified:providerVerified??this.providerVerified,popularity:popularity??this.popularity,releaseDate:releaseDate??this.releaseDate,
    profileName: profileName, profileUrl: profileUrl, rawTitle: rawTitle,
    videoType: videoType, channelId: channelId, artistIds: artistIds ?? this.artistIds, releaseTracks: releaseTracks ?? this.releaseTracks, releaseMetadata: releaseMetadata ?? this.releaseMetadata, artwork: artwork ?? this.artwork, rawReleaseType: rawReleaseType ?? this.rawReleaseType);
  ReleaseType get releaseType => kind == 'tracks' ? ReleaseType.track :
      ReleaseType.fromProvider(rawReleaseType);
  Json get presentationMetadata => {
    if (artwork.isNotEmpty) 'artwork': artwork,
    if (providerVerified) 'provider_verified':true,
    if (popularity!=null) 'popularity':popularity,
    if (releaseDate.isNotEmpty) 'release_date':releaseDate,
    if (rawReleaseType.isNotEmpty) 'raw_release_type': rawReleaseType,
    if (kind != 'artists') 'release_type': releaseType.name,
  };
  Json toJson() => {
    'kind':kind, 'platform':platform, 'id':id,'url':url,'title':title,'artists':artists,
    'rank':rank, 'tentative':tentative, ...presentationMetadata,
    if (durationMs != null) 'duration_ms':durationMs,
    if (youtubeId.isNotEmpty) 'youtube_id':youtubeId,
    if (isrc.isNotEmpty) 'isrc':isrc, if (year.isNotEmpty) 'year':year,
    if (rawTitle.isNotEmpty) 'raw_title':rawTitle,
    if (videoType.isNotEmpty) 'video_type':videoType,
    if (channelId.isNotEmpty) 'channel_id':channelId,
    if (profileId.isNotEmpty) 'profile_id':profileId,
    if (profileName.isNotEmpty) 'profile_name':profileName,
    if (profileUrl.isNotEmpty) 'profile_url':profileUrl,
    if (artistIds.isNotEmpty) 'artist_ids':artistIds,
    if (releaseMetadata.isNotEmpty) 'release_metadata':releaseMetadata,
    if (releaseTracks.isNotEmpty) 'release_tracks':[for(final h in releaseTracks) h.toJson()],
  };
  factory Hit.fromJson(Json j) => Hit(kind: j['kind'] as String, platform: j['platform'] as String,
    id: j['id'] as String, title: j['title'] as String, url: j['url'] as String,
    artists: List<String>.from(j['artists'] as List? ?? []), durationMs: j['duration_ms'] as int?,
    youtubeId: j['youtube_id'] as String? ?? '', isrc: j['isrc'] as String? ?? '',
    year: j['year'] as String? ?? '', rank: j['rank'] as int? ?? 0,
    tentative: j['tentative'] as bool? ?? false, rawTitle: j['raw_title'] as String? ?? '',
    videoType: j['video_type'] as String? ?? '', channelId: j['channel_id'] as String? ?? '',
    artwork: (j['artwork'] as List? ?? []).whereType<Map>().map(Json.from).toList(),
    releaseTracks:(j['release_tracks'] as List? ?? []).whereType<Map>().map((row)=>Hit.fromJson(Json.from(row))).toList(),
    releaseMetadata:Json.from(j['release_metadata'] as Map? ?? {}),
    providerVerified:j['provider_verified']==true,popularity:j['popularity'] as int?,releaseDate:j['release_date'] as String? ?? '',
    rawReleaseType: j['raw_release_type'] as String? ?? '',
    profileId: j['profile_id'] as String? ?? '', profileName: j['profile_name'] as String? ?? '',
    profileUrl: j['profile_url'] as String? ?? '', artistIds: Map<String,String>.from(j['artist_ids'] as Map? ?? {}));
}
class ProviderResult {
  final List<Hit> hits;
  final Map<String,String> warnings;
  const ProviderResult(this.hits, [this.warnings = const {}]);
}
/// Optional narrow search used by catalog recovery to avoid album/artist requests.
/// Optional lookup of actual video metadata by known video ID, never a text search.
abstract interface class VideoOwnerProvider {
  Future<Hit> lookupVideo(String videoId);
}
abstract interface class IdentitySearchProvider {
  Future<ProviderResult> searchIdentity(MusicKind kind, String query, {int limit = 10});
}
abstract interface class TrackSearchProvider {
  Future<ProviderResult> searchTracks(String query, {int limit = 10});
}
abstract interface class SearchProvider {
  String get platform;
  Future<ProviderResult> search(String query, {int limit = 10});
  void close();
}
class SearchSnapshot {
  final String stage, query;
  final int elapsedMs;
  final Map<String, List<Json>> results;
  final Map<String, Json> providers;
  final Map<String,String> errors;
  SearchSnapshot(this.stage,this.query,this.elapsedMs,this.results,this.providers,this.errors);
  List<MusicItem> items(MusicKind kind)=>(results[kind.plural]??[]).map((r)=>MusicItem.fromRow(kind,r)).toList();
  Json toJson() => {'stage':stage,'elapsed_ms':elapsedMs,'query':query,...results,
    'providers':providers,'errors':errors};
}

/// An existing search row, selected by the user. Only primary links are used
/// automatically; alternatives may represent unrelated profiles or editions.
enum MusicKind { artist, album, track;
  String get plural => '${this.name}s';
}
class MusicItem {
  final MusicKind kind;
  final String name;
  final List<String> artists;
  final Map<String,String> links;
  final String? matchStatus;
  final Json source;
  MusicItem({required this.kind, required this.name, List<String> artists=const [], Map<String,String> links=const {},this.matchStatus,Json source=const {}}):artists=List.unmodifiable(artists),links=Map.unmodifiable(links),source=Map.unmodifiable(source);
  ReleaseType get releaseType => kind == MusicKind.track
      ? ReleaseType.track
      : ReleaseType.fromProvider(source['release_type'] as String? ?? '');
  factory MusicItem.fromRow(MusicKind kind,Json row)=>MusicItem(kind:kind,name:row['name'] as String,artists:List<String>.from(row['artists'] as List? ?? []),links:Map<String,String>.from(row['links'] as Map? ?? {}),matchStatus:row['match_status'] as String?,source:row);
  Json toJson()=>{...source,'kind':kind.name,'name':name,'artists':artists,'links':links,if(matchStatus!=null)'match_status':matchStatus};
}
class DetailOptions {
  final int albumLimit, trackLimit, searchLimit, expandAlbums, recoveryLinkBudget, youtubeMetadataBudget;
  final bool resolveMissing, resolveRelatedArtists, recoverYoutubeCatalog;
  const DetailOptions({this.albumLimit=30,this.trackLimit=100,this.searchLimit=15,this.expandAlbums=5,this.resolveMissing=true,this.resolveRelatedArtists=true,this.recoverYoutubeCatalog=false,this.recoveryLinkBudget=0,this.youtubeMetadataBudget=12});
  void validate(){if(albumLimit<1||albumLimit>200||trackLimit<1||trackLimit>500||searchLimit<1||searchLimit>50||expandAlbums<0||expandAlbums>100||recoveryLinkBudget<0||recoveryLinkBudget>18||youtubeMetadataBudget<0||youtubeMetadataBudget>24)throw ArgumentError('Invalid detail limits');}
  String get key=>'$albumLimit:$trackLimit:$searchLimit:$expandAlbums:$resolveMissing:$resolveRelatedArtists:$recoverYoutubeCatalog:$recoveryLinkBudget:$youtubeMetadataBudget';
}
class SourceDetail {
  final Hit root;
  final List<Hit> children;
  final Json metadata;
  final Map<String,String> warnings;
  final Map<String,CatalogPageState> catalogState;
  const SourceDetail(this.root,{this.children=const [],this.metadata=const {},this.warnings=const {},this.catalogState=const {}});
  Json toJson()=>{'name':root.title,...root.presentationMetadata,'id':root.id,'url':root.url,'artists':root.artists,if(root.durationMs!=null)'duration_ms':root.durationMs,if(root.isrc.isNotEmpty)'isrc':root.isrc,if(root.year.isNotEmpty)'year':root.year,'metadata':metadata,'warnings':warnings,'items':[for(final h in children){'kind':h.kind,...h.presentationMetadata,'name':h.title,'id':h.id,'url':h.url,'artists':h.artists,if(h.durationMs!=null)'duration_ms':h.durationMs,if(h.youtubeId.isNotEmpty)'youtube_id':h.youtubeId,if(h.channelId.isNotEmpty)'channel_id':h.channelId,if(h.rawTitle.isNotEmpty)'raw_title':h.rawTitle,if(h.videoType.isNotEmpty)'video_type':h.videoType,if(h.year.isNotEmpty)'year':h.year,if(h.isrc.isNotEmpty)'isrc':h.isrc,if(h.tentative)'tentative':true,if(h.releaseTracks.isNotEmpty)'release_track_ids':h.releaseTracks.map((t)=>t.id).toList()}]};
}
/// Optional direct artist probe that retains preview ownership evidence while
/// sampling a bounded catalog section for recording corroboration.
abstract interface class ArtistEvidenceProvider {
  Future<SourceDetail> fetchArtistEvidence(MusicItem item, String url, DetailOptions options);
}

abstract interface class IncrementalDetailProvider implements DetailProvider {
  Future<SourceDetail> extendDetail(MusicItem item,String url,DetailOptions options,SourceDetail previous);
}
abstract interface class DetailProvider implements SearchProvider {
  Future<SourceDetail> fetchDetail(MusicItem item,String url,DetailOptions options);
}
class CancellationToken {
  bool _cancelled=false;
  bool get isCancelled=>_cancelled;
  void cancel()=>_cancelled=true;
  void check(){if(_cancelled)throw const SearchCancelled();}
}
class SearchCancelled implements Exception {const SearchCancelled();@override String toString()=> 'Search cancelled';}
class MusicDetails {
  final MusicItem item;
  final Map<String,SourceDetail> sources;
  final Map<String,List<Json>> results;
  final Map<String,Json> providers;
  final Map<String,List<MusicItem>> unresolved;
  final int elapsedMs;
  final int mergeMs;
  final String stage;
  final DetailOptions options;
  final List<Hit> supplementalTracks;
  MusicDetails(this.item,this.sources,this.results,this.providers,this.unresolved,this.elapsedMs,{this.stage='complete',this.options=const DetailOptions(),this.mergeMs=0,this.supplementalTracks=const []});
  List<MusicItem> items(MusicKind kind)=>(results[kind.plural]??[]).map((r)=>MusicItem.fromRow(kind,r)).toList();
  Json toJson()=>{'stage':stage,'item':item.toJson(),'elapsed_ms':elapsedMs,'merge_ms':mergeMs,'catalog_limits':{'albums':options.albumLimit,'tracks':options.trackLimit,'expand_albums':options.expandAlbums,'recovery_link_budget':options.recoveryLinkBudget},if(supplementalTracks.isNotEmpty)'supplemental_tracks':[for(final h in supplementalTracks){'platform':h.platform,'id':h.id,'name':h.title,'url':h.url,'artists':h.artists,if(h.durationMs!=null)'duration_ms':h.durationMs,if(h.tentative)'tentative':true}],...results,'providers':providers,'sources':{for(final e in sources.entries)e.key:e.value.toJson()},'unresolved':{for(final e in unresolved.entries)e.key:e.value.map((x)=>x.toJson()).toList()}};
}
