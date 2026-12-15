import 'artwork.dart';
import 'dart:math' as math;
import 'package:unorm_dart/unorm_dart.dart' as unorm;
import 'model.dart';

String norm(String s) => unorm.nfd(s.toLowerCase().replaceAll('ي','ی')
  .replaceAll('ى','ی').replaceAll('ك','ک').replaceAll('ـ','').replaceAll('\u200c',' '))
  .replaceAll(RegExp(r'\p{M}',unicode:true),'')
  .replaceAll(RegExp(r'[^\p{L}\p{N}]+',unicode:true),' ').trim();
Set<String> credits(List<String> xs) => xs.expand((x)=>x.split(RegExp(r'[,;]')))
  .map(norm).where((x)=>x.isNotEmpty).toSet();
// Only remove explicit promotional suffixes and credited artist prefixes.
final officialLabel=RegExp(r'\b(?:official (?:music video|music track|track|audio|video|lyrics? video|visualizer)|original audio)\b',caseSensitive:false);
final _presentationSuffix = RegExp(
  r'\s*(?:[|–—-]\s*' + officialLabel.pattern +
      r'(?:\s*(?:\([^()]*[\u0600-\u06ff][^()]*\)|[\u0600-\u06ff][\u0600-\u06ff\s|–—\-۰-۹0-9]*))?'
      r'|[\[(](?:' + officialLabel.pattern + r'|audio)[\])])'
      r'(?:\s*\[(?:4k|8k|hd)(?: upgrade)?\])?\s*$',
  caseSensitive: false,
);
final _collaborationSeparator = RegExp(r'\s+[x&+]\s+|\s*[,;×]\s*', caseSensitive: false);
String cleanTrackTitle(String title,List<String> artists){
  // Keep the provider's raw title for localized text in a promotional suffix.
  String stripPresentation(String value) {
    final suffix = _presentationSuffix.firstMatch(value);
    return suffix == null || _modified.hasMatch(norm(suffix.group(0)!))
        ? value
        : value.substring(0, suffix.start);
  }
  var t=stripPresentation(title.trim());
  final a=credits(artists);
  for(final m in RegExp(r'[-–—]').allMatches(t)){
    final prefix = t.substring(0, m.start);
    final k = norm(prefix);
    final collaborators = prefix.split(_collaborationSeparator).map(norm).toList();
    if (a.contains(k) ||
        (collaborators.length > 1 && collaborators.every(a.contains)) ||
        (a.length==1&&k.length>=4&&!k.contains(' ')&&a.single.endsWith(' $k'))) {
      t = t.substring(m.end);
      break;
    }
  }
  for(final m in RegExp(r'[-–—]').allMatches(t)){
    final k=norm(t.substring(m.end));
    if(a.contains(k)&&t.substring(0,m.start).trim().isNotEmpty){t=t.substring(0,m.start);break;}
  }
  return stripPresentation(t).trim();
}
String titleKey(Hit h)=>norm(h.kind=='tracks'?cleanTrackTitle(h.title,h.artists):h.title);
final _featured=RegExp(r'\s*[\[(]\s*(?:feat\.?|ft\.?|featuring)\s+([^\])]+)[\])]\s*$',caseSensitive:false);
Set<String> featuredCredits(Hit hit){
  final credit=_featured.firstMatch(cleanTrackTitle(hit.title,hit.artists));
  return credit==null?{}:credits(credit.group(1)!.split(RegExp(r'[,;]|\s+&\s+')));
}

final _modified=RegExp(r'\b(remix|live|cover|karaoke|tribute|slowed|sped up|instrumental|mashup|flip|8d|acoustic|remaster|bass boosted|freestyle|reaction|tutorial|beat|demo|edit|teaser|preview|snippet)\b');
final _metadataCache=Expando<(String,Set<String>)>();
(String,Set<String>) metadata(Hit h)=>_metadataCache[h]??=_computeMetadata(h);
(String,Set<String>) _computeMetadata(Hit h){
  final a=credits(h.artists); var t=titleKey(h); final cleaned=cleanTrackTitle(h.title,h.artists); final m=_featured.firstMatch(cleaned);
  if((h.kind=='tracks'||h.kind=='albums') && a.isNotEmpty && m!=null && !_modified.hasMatch(norm(m.group(1)!))){
    a.addAll(credits(m.group(1)!.split(RegExp(r'\s+&\s+')))); t=norm(cleaned.substring(0,m.start));
  }
  return (t,Set<String>.unmodifiable(a));
}
bool equalSet(Set<String> a,Set<String>b)=>a.length==b.length&&a.containsAll(b);
bool conflictingRecordingCodes(Hit a, Hit b) => a.kind == 'tracks' && b.kind == 'tracks' &&
    a.isrc.isNotEmpty && b.isrc.isNotEmpty && a.isrc.toUpperCase() != b.isrc.toUpperCase();
bool sameResource(Hit a,Hit b)=>a.kind==b.kind&&((a.platform==b.platform&&a.id==b.id)||
  (a.youtubeId.isNotEmpty&&a.youtubeId==b.youtubeId&&['Y','YM'].contains(a.platform)&&['Y','YM'].contains(b.platform)&&
    (a.kind!='tracks'||(a.id==a.youtubeId&&b.id==b.youtubeId))));
bool _compatibleReleaseTypes(Hit a, Hit b) =>
    a.releaseType != ReleaseType.playlist && b.releaseType != ReleaseType.playlist &&
    (a.releaseType == ReleaseType.unknown || b.releaseType == ReleaseType.unknown ||
        a.releaseType == b.releaseType);

bool compatible(Hit a,Hit b){
  if(a.kind!=b.kind)return false;
  if(a.platform==b.platform)return a.id==b.id;
  if(sameResource(a,b))return true;
  if(a.kind=='tracks'&&a.isrc.isNotEmpty&&b.isrc.isNotEmpty)return a.isrc.toUpperCase()==b.isrc.toUpperCase();
  final (at,aa)=metadata(a); final (bt,ba)=metadata(b);
  if(at.isEmpty||at!=bt)return false;
  if(a.kind=='artists')return !a.tentative&&!b.tentative;
  if(aa.isEmpty||ba.isEmpty)return false;
  if(a.kind=='albums' && !_compatibleReleaseTypes(a, b)) return false;
  if(a.kind=='albums' && a.releaseTracks.isNotEmpty && b.releaseTracks.isNotEmpty){
    final x=a.releaseTracks,y=b.releaseTracks;
    if(x.length!=y.length)return false;
    final left=alignReleaseCredits(y,x),right=alignReleaseCredits(x,y);
    for(var i=0;i<x.length;i++){
      if(conflictingRecordingCodes(x[i],y[i]) || !compatible(left[i],right[i]))return false;
    }
  }
  if(a.kind=='albums'&&!equalSet(aa,ba)){
    // A partial credit list is not enough on its own. Require an ordered,
    // one-to-one, duration/credit-compatible tracklist from both releases.
    if(a.tentative||b.tentative||(!aa.containsAll(ba)&&!ba.containsAll(aa))||
      (a.year.isNotEmpty&&b.year.isNotEmpty&&a.year!=b.year))return false;
    final x=a.releaseTracks,y=b.releaseTracks;
    if(x.isEmpty||x.length!=y.length)return false;
    return List.generate(x.length,(i)=>compatible(x[i],y[i])).every((v)=>v);
  }
  if(!equalSet(aa,ba))return false;
  if(a.kind=='tracks')return a.durationMs!=null&&b.durationMs!=null&&a.durationMs!>0&&b.durationMs!>0&&(a.durationMs!-b.durationMs!).abs()<=2500;
  return !a.tentative&&!b.tentative&&(a.year.isEmpty||b.year.isEmpty||a.year==b.year);
}
/// Restore omitted guest credits only across independently sourced ordered
/// tracklists that agree throughout and have multiple exact recording matches.
List<Hit> alignReleaseCredits(List<Hit> anchor, List<Hit> candidate) {
  if (anchor.length != candidate.length || anchor.length < 3 ||
      _catalog(anchor.first.platform) == _catalog(candidate.first.platform)) {
    return candidate;
  }
  final provenTitles = <String>{};
  final aligned = <Hit>[];
  for (final (index, hit) in candidate.indexed) {
    final reference = anchor[index];
    if (compatible(reference, hit)) {
      provenTitles.add(metadata(reference).$1);
      aligned.add(hit);
      continue;
    }
    final (title, artistCredits) = metadata(hit);
    final (referenceTitle, referenceCredits) = metadata(reference);
    final duration = hit.durationMs;
    final referenceDuration = reference.durationMs;
    if (title.isEmpty || title != referenceTitle || _modified.hasMatch(title) ||
        artistCredits.isEmpty || !referenceCredits.containsAll(artistCredits) ||
        hit.tentative || reference.tentative ||
        duration == null || referenceDuration == null || duration <= 0 ||
        referenceDuration <= 0 || (duration - referenceDuration).abs() > 2500 ||
        (hit.isrc.isNotEmpty && reference.isrc.isNotEmpty &&
            hit.isrc.toUpperCase() != reference.isrc.toUpperCase())) {
      return candidate;
    }
    final featured = _featured.firstMatch(cleanTrackTitle(reference.title, reference.artists));
    aligned.add(hit.copyWith(artists: [
      ...reference.artists,
      if (featured != null) ...featured.group(1)!.split(RegExp(r'[,;]|\s+&\s+')),
    ]));
  }
  return provenTitles.length >= 2 ? aligned : candidate;
}

String phonetic(String s){
  const fa={'ب':'b','پ':'p','ت':'t','ث':'s','ج':'j','چ':'ch','ح':'h','خ':'kh','د':'d','ذ':'z','ر':'r','ز':'z','ژ':'zh','س':'s','ش':'sh','ص':'s','ض':'z','ط':'t','ظ':'z','ع':'','غ':'gh','ف':'f','ق':'gh','ک':'k','گ':'g','ل':'l','م':'m','ن':'n','و':'','ه':'h','ی':'','ا':'','آ':'','ء':'','ؤ':'','ئ':''};
  return norm(s).split(' ').map((w)=>w.split('').map((c)=>fa[c]??c).join().replaceAll(RegExp('[aeiouyw]'),'')).where((w)=>w.isNotEmpty).join(' ');
}
bool crossScript(String a,String b){final re=RegExp(r'[\u0600-\u06ff]'); if(re.hasMatch(a)==re.hasMatch(b))return false;
  final x=phonetic(a);return x.contains(' ')&&x.replaceAll(' ','').length>=5&&x==phonetic(b);}
int relevance(Hit h,String q){
  final query=norm(q);if(query.isEmpty)return 0;
  final (t,a)=metadata(h);final qw=query.split(' ').toSet();final tw=t.split(' ').toSet();final aw=a.join(' ').split(' ').toSet();
  bool contains(String text)=>(' $text ').contains(' $query ');
  if(h.kind!='artists'&&{...tw,...aw}.containsAll(qw)&&qw.difference(tw).intersection(aw).isNotEmpty&&qw.difference(aw).intersection(tw).isNotEmpty)return 7;
  if(t==query||norm(h.title.replaceFirst(RegExp(r'\s*\([^()]+\)\s*$'),''))==query)return 6;
  if(contains(t)||crossScript(query,t))return 5;
  if(a.any((x)=>x==query||contains(x)||crossScript(query,x)))return 4;
  if([t,...a].any((x)=>x.split(' ').toSet().containsAll(qw)))return 3;
  if([t,...a].any((x)=>x.contains(query)))return 2;
  return 0;
}
List<Hit> aliases(List<Hit> hits){
  final out=[...hits]; final known=hits.where((h)=>h.platform=='Y').map((h)=>'${h.kind}:${h.id}').toSet();
  for(final h in hits.where((h)=>h.platform=='YM')){
    final id=h.youtubeId; if(id.isEmpty||known.contains('${h.kind}:$id'))continue;
    final String? path=switch(h.kind){'artists' when RegExp(r'^UC[\w-]{22}$').hasMatch(id)=>'channel/$id',
      'tracks' when RegExp(r'^[\w-]{11}$').hasMatch(id)=>'watch?v=$id',
      'albums' when id.startsWith('OLAK5uy_')=>'playlist?list=$id',_=>null};
    if(path!=null){out.add(h.copyWith(platform:'Y',id:id,url:'https://www.youtube.com/$path',artwork:const []));known.add('${h.kind}:$id');}
  }return out;
}
List<Hit> corroborateProfiles(List<Hit> hits){
  final evidence=<String,Set<String>>{}; final profiles=<String,Hit>{};
  final catalog=hits.where((h)=>['YM','Spotify'].contains(h.platform)&&h.kind!='artists');
  for(final h in hits.where((h)=>h.platform=='SC'&&h.kind!='artists'&&h.profileId.isNotEmpty&&h.profileUrl.isNotEmpty&&h.profileName.isNotEmpty)){
    if(!credits(h.artists).contains(norm(h.profileName)))continue;
    profiles[h.profileId]=h;
    for(final c in catalog){if(compatible(h,c)&&credits(c.artists).contains(norm(h.profileName))){(evidence[h.profileId]??=<String>{}).add(titleKey(c));}}
  }
  final out=[for(final h in hits) if(h.kind=='artists'&&h.platform=='SC'&&(evidence[h.id]?.length??0)>=2) h.copyWith(tentative:false) else h];
  for(final e in evidence.entries){if(e.value.length<2||out.any((h)=>h.kind=='artists'&&h.platform=='SC'&&h.id==e.key))continue;
    final h=profiles[e.key]!;out.add(Hit(kind:'artists',platform:'SC',id:e.key,title:h.profileName,url:h.profileUrl,profileUrl:h.profileUrl,rank:99));}
  return out;
}
// Trust identical video IDs already classified as music, or a real artist ID
// plus an explicit official marker. Name similarity by itself is insufficient.
List<Hit> promoteVideos(List<Hit> hits){
  final trustedIds={for(final h in hits.where((h)=>h.kind=='artists'&&h.platform=='YM'&&!h.tentative))h.id:norm(h.title)};
  final known=hits.where((h)=>h.kind=='tracks'&&!h.tentative&&h.youtubeId.isNotEmpty).map((h)=>h.youtubeId).toSet();
  return hits.map((h){
    if(h.kind!='tracks'||!h.tentative||!['Y','YM'].contains(h.platform))return h;
    if(h.youtubeId.isNotEmpty&&known.contains(h.youtubeId))return h.copyWith(tentative:false);
    final raw=h.rawTitle.isEmpty?h.title:h.rawTitle;
    final artistMatch=credits(h.artists).contains(trustedIds[h.channelId])||
      h.artistIds.entries.any((e)=>trustedIds[e.value]==norm(e.key));
    if(officialLabel.hasMatch(raw)&&!_modified.hasMatch(norm(raw))&&artistMatch)return h.copyWith(tentative:false);
    return h;
  }).toList();
}
/// Search-based supplement, not a channel upload listing. An alternate channel
/// must have two distinct video IDs also present in trusted YM catalog results.
/// Exact shared IDs can always be corroborated without trusting the uploader.
List<Hit> recoverYoutubeTracks(String artist,String selectedChannel,List<Hit> candidates,List<Hit> ymTracks,{int limit=15,List<Json>? diagnostics}){
  final name=norm(artist);
  final known={for(final h in ymTracks)if(h.kind=='tracks'&&h.platform=='YM'&&!h.tentative&&h.youtubeId.isNotEmpty&&credits(h.artists).contains(name))h.youtubeId:h};
  final eligible=candidates.where((h)=>h.platform=='Y'&&h.kind=='tracks'&&RegExp(r'^[\w-]{11}$').hasMatch(h.id)).toList();
  final evidence=<String,Set<String>>{};
  for(final h in eligible){if(known.containsKey(h.id)&&credits(h.artists).contains(name)&&RegExp(r'^UC[\w-]{22}$').hasMatch(h.channelId)){(evidence[h.channelId]??=<String>{}).add(h.id);}}
  final out=<Hit>[];final seen=<String>{};
  for(final h in eligible){
    if(!seen.add(h.id))continue;
    final anchor=known[h.id];
    final raw=h.rawTitle.isEmpty?h.title:h.rawTitle;
    final channelOk=RegExp(r'^UC[\w-]{22}$').hasMatch(h.channelId)&&(h.channelId==selectedChannel||(evidence[h.channelId]?.length??0)>=2);
    final reason=out.length>=limit?'limit':anchor!=null?'shared_video_id':!channelOk?'unverified_channel':!credits(h.artists).contains(name)?'artist_mismatch':!officialLabel.hasMatch(raw)?'missing_official_marker':_modified.hasMatch(norm(raw))?'version_marker':(h.durationMs??0)<=0?'missing_duration':'corroborated_official_video';
    final accepted=reason=='shared_video_id'||reason=='corroborated_official_video';
    diagnostics?.add({'id':h.id,'title':h.title,'raw_title':raw,'channel_id':h.channelId,'channel_shared_ids':evidence[h.channelId]?.length??0,'accepted':accepted,'reason':reason});
    if(accepted)out.add(anchor!=null?h.copyWith(title:anchor.title,artists:anchor.artists,tentative:false):h.copyWith(tentative:false));
  }
  return out;
}
// Catalog identity evidence is keyed by actual provider artist IDs. The
// YouTube alias is not an independent catalog, and an uploader is not an
// artist unless their credited name matches.
String _catalog(String p)=>['Y','YM'].contains(p)?'YT':p;
String _profileKey(String p,String id)=>'${_catalog(p)}:$id';
String _pairKey(String a,String b)=>a.compareTo(b)<0?'$a|$b':'$b|$a';
Map<String,String> _linkedArtists(Hit h){
  final a=credits(h.artists);
  if(h.platform=='SC')return h.profileId.isNotEmpty&&a.contains(norm(h.profileName))?{norm(h.profileName):h.profileId}:{};
  final out=<String,String>{};final ambiguous=<String>{};
  for(final e in h.artistIds.entries){final n=norm(e.key);if(!a.contains(n)||e.value.isEmpty)continue;
    if(out.containsKey(n)&&out[n]!=e.value)ambiguous.add(n);out[n]=e.value;}
  out.removeWhere((n,id)=>ambiguous.contains(n));return out;
}
class _ArtistEvidence {
  final identity=<String,Set<String>>{};
  final nameWorks=<String,Set<String>>{};
  final peers=<String,Set<String>>{};
  _ArtistEvidence(List<Hit> hits){
    final works=hits.where((h)=>h.kind!='artists'&&h.platform!='Y'&&!h.tentative).toList();
    final titles = <String, List<int>>{};
    final codes = <String, List<int>>{};
    for (final (index, hit) in works.indexed) {
      (titles[metadata(hit).$1] ??= []).add(index);
      if (hit.isrc.isNotEmpty) (codes[hit.isrc.toUpperCase()] ??= []).add(index);
    }
    for (final (i, a) in works.indexed) {
      final (title, an) = metadata(a);
      if (title.isEmpty) continue;
      final candidates = {...?titles[title], ...?codes[a.isrc.toUpperCase()]};
      for (final j in candidates) {
        if (j <= i) continue;
        final b = works[j];
        if (_catalog(a.platform) == _catalog(b.platform) || !compatible(a,b)) continue;
        final (_,bn)=metadata(b);
        for(final n in an.intersection(bn)){(nameWorks[n]??=<String>{}).add(title);}
        final ai=_linkedArtists(a);final bi=_linkedArtists(b);
        for(final x in ai.entries){for(final y in bi.entries){
          if(x.key!=y.key&&!crossScript(x.key,y.key))continue;
          final ak=_profileKey(a.platform,x.value);final bk=_profileKey(b.platform,y.value);
          (identity[_pairKey(ak,bk)]??=<String>{}).add(title);
          (peers[ak]??=<String>{}).add(bk);(peers[bk]??=<String>{}).add(ak);
        }}
      }
    }
  }
  int count(String a,String b)=>identity[_pairKey(a,b)]?.length??0;
  bool proof(Hit a,Hit b){
    final ak=_profileKey(a.platform,a.id);final bk=_profileKey(b.platform,b.id);
    if(_catalog(a.platform)==_catalog(b.platform)||count(ak,bk)<2)return false;
    // Do not pick one of two equally plausible same-catalog profiles by order.
    bool unique(String from,String to,String catalog)=>(peers[from]??<String>{}).where((p)=>p.startsWith('$catalog:')&&count(from,p)>=2).every((p)=>p==to);
    return unique(ak,bk,_catalog(b.platform))&&unique(bk,ak,_catalog(a.platform));
  }
}
// Combine only repeated IDs from the same provider. Keep a richer compatible
// credit list and previous shared IDs/tracklist if the refreshed hit is sparse.
Hit retainHit(Hit old,Hit fresh){
  if(old.kind!=fresh.kind||old.platform!=fresh.platform||old.id!=fresh.id)return fresh;
  final a=credits(old.artists),b=credits(fresh.artists);
  final useOld=(old.tentative!=fresh.tentative)?!old.tentative:
    (a.containsAll(b)&&a.length>b.length)||(old.durationMs!=null&&fresh.durationMs==null);
  final best=useOld?old:fresh;final other=useOld?fresh:old;
  return best.copyWith(providerVerified:fresh.providerVerified||old.providerVerified,
    popularity:fresh.popularity??old.popularity,releaseDate:fresh.releaseDate.isNotEmpty?fresh.releaseDate:old.releaseDate,year:best.year.isNotEmpty?best.year:other.year,isrc:best.isrc.isNotEmpty?best.isrc:other.isrc,durationMs:best.durationMs??other.durationMs,youtubeId:best.youtubeId.isNotEmpty?best.youtubeId:(useOld?fresh.youtubeId:old.youtubeId),
    releaseTracks:old.releaseTracks.length>fresh.releaseTracks.length?old.releaseTracks:fresh.releaseTracks,
    releaseMetadata:{...old.releaseMetadata,...fresh.releaseMetadata},
    rawReleaseType:fresh.rawReleaseType.isEmpty?old.rawReleaseType:fresh.rawReleaseType,
    artwork:mergeArtwork([...old.artwork,...fresh.artwork]));
}
Map<String, List<Json>> _groupArtwork(Iterable<Hit> hits) => {
  for(final provider in platforms)
    provider:mergeArtwork(hits.where((h)=>h.platform==provider).expand(observedArtwork)),
};

class _Group {
  final List<Hit> hits;
  _Group(Hit h):hits=[h];
  Json row(){final h=hits.first;final displayArtists=h.kind=='albums'?hits.reduce((a,b)=>credits(b.artists).length>credits(a.artists).length?b:a).artists:h.artists;return {'name':h.kind=='tracks'?cleanTrackTitle(h.title,h.artists):h.title,'artists':displayArtists.expand((s)=>s.split(RegExp(r'[,;]'))).map((s)=>s.trim()).where((s)=>s.isNotEmpty).toSet().toList(),
    'links':{for(final x in hits)x.platform:x.url},
    if(h.kind!='artists') 'release_type':hits.map((x)=>x.releaseType).firstWhere((type)=>type!=ReleaseType.unknown,orElse:()=>ReleaseType.unknown).name,
    if(hits.any((x)=>x.rawReleaseType.isNotEmpty)) 'raw_release_types':{for(final x in hits)if(x.rawReleaseType.isNotEmpty)x.platform:x.rawReleaseType},
    if(hits.any((x)=>x.artwork.isNotEmpty)) 'artwork':_groupArtwork(hits),
    if(hits.every((h)=>h.tentative))'candidate':true};}
  bool get candidate=>hits.every((h)=>h.tentative);
}
Map<String,List<Json>> mergeHits(List<Hit> input,String q,{bool strictRecordings=false,bool includeCandidates=false,bool showDirectProfiles=false,bool requireArtistEvidence=false,List<Json>? decisions}){
  final unique=<String,Hit>{};for(final h in input){final k='${h.kind}|${h.platform}|${h.id}';final old=unique[k];unique[k]=old==null?h:retainHit(old,h);}
  final hits=aliases(corroborateProfiles(promoteVideos(_catalogAliases(unique.values.toList()))));
  hits.sort((a,b){final t=(a.tentative?1:0).compareTo(b.tentative?1:0);if(t!=0)return t;final p=platforms.indexOf(a.platform).compareTo(platforms.indexOf(b.platform));if(p!=0)return p;final r=a.rank.compareTo(b.rank);return r!=0?r:a.id.compareTo(b.id);});
  final evidence=_ArtistEvidence(hits);
  final groups=<_Group>[]; final homonyms=<String,Set<String>>{};
  for(final h in hits.where((x)=>x.kind=='artists'&&!x.tentative)){(homonyms['${h.platform}:${norm(h.title)}']??=<String>{}).add(h.id);}
  bool occupied(_Group g,Hit h)=>g.hits.any((x)=>x.platform==h.platform&&x.id!=h.id);
  for(final h in hits){
    if(!kinds.contains(h.kind)||!platforms.contains(h.platform))continue;
    bool conflict(_Group group) {
      if (h.kind != 'tracks' || h.isrc.isEmpty) return false;
      for (final member in group.hits) {
        if (!conflictingRecordingCodes(member,h)) continue;
        if (decisions != null && metadata(member).$1 == metadata(h).$1) {
          decisions.add({'decision':'separate','reason':'conflicting_isrc',
            'left':member.url,'right':h.url,'codes':[member.isrc,h.isrc]});
        }
        return true;
      }
      return false;
    }
    final exact=groups.where((g)=>!occupied(g,h)&&g.hits.any((x)=>sameResource(x,h))&&!conflict(g)).toList();
    final candidates=exact.isNotEmpty?exact:groups.where((g){if(g.hits.first.kind!=h.kind||occupied(g,h))return false;
      if(h.kind!='artists'&&!g.hits.any((x)=>metadata(x).$1==metadata(h).$1||(h.kind=='tracks'&&h.isrc.isNotEmpty&&x.isrc.toUpperCase()==h.isrc.toUpperCase())))return false;
      if (conflict(g)) return false;
      final reps=<Hit>[];for(final x in g.hits){if(!reps.any((r)=>sameResource(r,x)))reps.add(x);}
      if(h.kind=='artists'){
        if(reps.any((x)=>x.kind!='artists'))return false;
        if(reps.any((x)=>evidence.proof(h,x)))return reps.every((x)=>evidence.proof(h,x)||norm(h.title)==norm(x.title)||crossScript(h.title,x.title));
        if (showDirectProfiles || requireArtistEvidence || [h,...g.hits].any((x) => x.platform == 'SC' && x.profileUrl == x.url)) return false;
        if([h,...g.hits].any((x)=>(homonyms['${x.platform}:${norm(x.title)}']?.length??0)>1))return false;
      }
      return reps.every((x)=>compatible(x,h));}).toList();
    final strong=candidates.where((g)=>(h.kind=='tracks'&&h.isrc.isNotEmpty&&g.hits.any((x)=>x.isrc.toUpperCase()==h.isrc.toUpperCase()))||(h.kind=='artists'&&g.hits.any((x)=>evidence.proof(h,x)))).toList();
    final chosen=candidates.length==1?candidates.first:strong.length==1?strong.first:null;
    if (decisions != null) {
      decisions.add({'url':h.url,'kind':h.kind,'decision':chosen==null?'separate':'merge',
        'reason':chosen==null?(candidates.isEmpty?'no_compatible_group':'ambiguous_groups'):
          exact.contains(chosen)?'shared_resource':strong.contains(chosen)?'identifier_or_shared_works':'compatible_metadata',
        'members':chosen?.hits.map((hit)=>hit.url).toList() ?? [],
        'isrc':h.isrc,'duration_ms':h.durationMs,'credits':h.artists});
    }
    if(chosen==null){groups.add(_Group(h));}else if(!chosen.hits.any((x)=>x.platform==h.platform&&x.id==h.id)){chosen.hits.add(h);}
  }
  double score(_Group g){final best=g.hits.map((h)=>relevance(h,q)).reduce(math.max);final modified=g.hits.every((h)=>_modified.hasMatch(norm(h.title)));
    final votes=<String,double>{};for(final h in g.hits){final p=['YM','Y'].contains(h.platform)?'YT':h.platform;votes[p]=math.max(votes[p]??0,1/(61+h.rank));}
    return best*100+((!modified||_modified.hasMatch(norm(q)))?10:0)+votes.values.fold<double>(0,(a,b)=>a+b);}
  final scores={for(final g in groups)g:score(g)};
  groups.sort((a,b){final c=scores[b]!.compareTo(scores[a]!);return c!=0?c:a.hits.first.url.compareTo(b.hits.first.url);});
  bool directSearchCandidate(Hit h) {
    if (h.kind=='artists') return (h.platform=='SC' && h.url==h.profileUrl) ||
        (h.platform=='Y' && h.url=='https://www.youtube.com/channel/${h.id}');
    if (h.kind!='tracks' || h.platform!='Y' || (h.durationMs??0)<=0 ||
        h.channelId.isEmpty || !officialLabel.hasMatch(h.rawTitle)) return false;
    // Show a specifically queried video as a candidate. This does not
    // establish uploader ownership or promote it for catalog evidence.
    final names = h.artists.isEmpty && h.profileName.isNotEmpty
        ? [h.profileName.replaceFirst(RegExp(r'\s+-\s+Topic$', caseSensitive: false), '')]
        : h.artists;
    final title=norm(cleanTrackTitle(h.title,names));
    final requested=norm(q);
    return title.isNotEmpty && (title==requested ||
        names.any((name)=>norm('$name $title')==requested || norm('$title $name')==requested));
  }
  final visible=groups.where((g)=>includeCandidates||!g.candidate||
      (showDirectProfiles&&g.hits.any(directSearchCandidate))).toList();
  return {for(final k in kinds)k:k=='artists'?_groupArtistProfiles(visible.where((g)=>g.hits.first.kind==k).toList(),evidence):k=='tracks'&&!strictRecordings?_groupEditions(visible.where((g)=>g.hits.first.kind==k).toList()):k=='albums'?_groupAlbums(visible.where((g)=>g.hits.first.kind==k).toList()):visible.where((g)=>g.hits.first.kind==k).map((g)=>g.row()).toList()};
}
class _Cluster{final List<_Group> groups;final String key;final List<int> durations;_Cluster(this.groups,this.key,this.durations);}
List<Json> _groupEditions(List<_Group> groups){
  final clusters=<_Cluster>[];
  for(final g in groups){final trusted=g.hits.where((h)=>!h.tentative&&(h.durationMs??0)>0).toList();final ds=g.hits.map((h)=>h.durationMs??0).where((d)=>d>0).toList();var key='';
    if(trusted.isNotEmpty&&ds.isNotEmpty&&ds.reduce(math.max)-ds.reduce(math.min)<=2500){final (t,a)=metadata(trusted.first);if(t.isNotEmpty&&a.isNotEmpty)key='$t|${(a.toList()..sort()).join('|')}';}
    final matches=clusters.where((c){if(key.isEmpty||c.key!=key)return false;final d=[...ds,...c.durations];return d.reduce(math.max)-d.reduce(math.min)<=2500;}).toList();
    if(matches.length==1){matches.first.groups.add(g);matches.first.durations.addAll(ds);}else{clusters.add(_Cluster([g],key,ds));}
  }
  final out=<Json>[];
  for(final c in clusters){final independent=c.groups.expand((g)=>g.hits).map((h)=>['Y','YM'].contains(h.platform)?'YT':h.platform).toSet();
    if(c.groups.length==1||independent.length<2){out.addAll(c.groups.map((g)=>g.row()));continue;}
    final links=<String,String>{};final all=<String,Set<String>>{};final isrcs=<String>{};final recordings=<Json>[];
    for(final g in c.groups){final local=<String,String>{};final codes=<String>{};for(final h in g.hits){links.putIfAbsent(h.platform,()=>h.url);(all[h.platform]??=<String>{}).add(h.url);local[h.platform]=h.url;if(h.isrc.isNotEmpty)codes.add(h.isrc.toUpperCase());}isrcs.addAll(codes);recordings.add({'links':local,'isrcs':codes.toList()..sort()});}
    if(links.containsKey('YM')){for(final g in c.groups){final row=g.row()['links'] as Map;if(row['YM']==links['YM']&&row['Y']!=null){links['Y']=row['Y'] as String;break;}}}
    out.add({...c.groups.first.row(),'links':links,'match_status':'possible_editions','artwork':_groupArtwork(c.groups.expand((g)=>g.hits)),'alternatives':{for(final e in all.entries)if(e.value.length>1)e.key:e.value.where((u)=>u!=links[e.key]).toList()},'recordings':recordings,'conflicting_isrc':isrcs.length>1});
  }return out;
}

// Presentation-only grouping: exact-name rows with shared catalog evidence
// can be shown together without asserting the profiles are the same person.
// Keep the individual identity groups and every visible alternative link.
List<Json> _groupArtistProfiles(List<_Group> groups,_ArtistEvidence evidence){
  final byName=<String,List<_Group>>{};
  for(final g in groups){final n=norm(g.hits.first.title);(byName[n]??=<_Group>[]).add(g);}
  final out=<Json>[];final emitted=<String>{};
  for(final g in groups){
    final name=norm(g.hits.first.title);final bucket=byName[name]!;
    final trusted=bucket.where((x)=>!x.candidate).toList();
    final catalogs=trusted.expand((x)=>x.hits).map((h)=>_catalog(h.platform)).toSet();
    if(g.candidate||name.isEmpty||trusted.length<2||catalogs.length<2||(evidence.nameWorks[name]?.length??0)<2){out.add(g.row());continue;}
    if(!emitted.add(name))continue;
    // Prefer groups with ID-linked corroboration, then coverage, then the
    // original deterministic relevance order. Do not count Y/YM twice.
    int strength(_Group x){final pairs=<String>{};for(var i=0;i<x.hits.length;i++){for(var j=i+1;j<x.hits.length;j++){final a=x.hits[i];final b=x.hits[j];if(evidence.proof(a,b))pairs.add(_pairKey(_profileKey(a.platform,a.id),_profileKey(b.platform,b.id)));}}return pairs.length;}
    int coverage(_Group x)=>x.hits.map((h)=>_catalog(h.platform)).toSet().length;
    final ordered=[...trusted]..sort((a,b){final p=strength(b).compareTo(strength(a));if(p!=0)return p;final c=coverage(b).compareTo(coverage(a));return c!=0?c:trusted.indexOf(a).compareTo(trusted.indexOf(b));});
    final links=<String,String>{};final all=<String,Set<String>>{};
    for(final x in ordered){for(final h in x.hits.where((h)=>!h.tentative)){links.putIfAbsent(h.platform,()=>h.url);(all[h.platform]??=<String>{}).add(h.url);}}
    // Preserve aliases from the same channel rather than mixing channels.
    for(final x in ordered){final row=x.row()['links'] as Map;if(row['YM']==links['YM']&&row['Y']!=null&&links['YM']!=null){links['Y']=row['Y'] as String;break;}}
    out.add({...ordered.first.row(),'links':links,'match_status':'possible_profiles','artwork':_groupArtwork(ordered.expand((g)=>g.hits)),
      'alternatives':{for(final e in all.entries)if(e.value.length>1)e.key:e.value.where((u)=>u!=links[e.key]).toList()},
      'profiles':trusted.map((x)=>x.row()).toList(),'shared_catalog_titles':evidence.nameWorks[name]!.length});
  }
  return out;
}

/// Phonetic similarity is candidate evidence, never an identity proof alone.
bool scriptCandidate(String a,String b){final re=RegExp(r'[\u0600-\u06ff]');if(re.hasMatch(a)==re.hasMatch(b))return false;
  String signature(String n){final f=norm(n);final parts=f.split(' ');return parts.map((p)=>p.startsWith('ی')||p.startsWith('y')?'y${phonetic(p.substring(1))}':phonetic(p)).join(' ');}
  final x=phonetic(a),y=signature(a);return (x.replaceAll(' ','').length>=2&&x==phonetic(b))||(y.replaceAll(' ','').length>=2&&y==signature(b));}

List<Hit> _catalogAliases(List<Hit> hits){
  // Learn a spelling alias from >=2 distinct shared track titles, shared
  // ISRC, or matching duration/title plus >=2 other identical co-credits.
  // Phonetics alone never creates an alias. No name dictionary.
  final tracks=hits.where((h)=>h.kind=='tracks'&&!h.tentative&&h.platform!='Y').toList();
  final evidence=<String,Set<String>>{};final pairs=<String,(String,String)>{};
  final byTitle=<String,List<Hit>>{};for(final h in tracks){(byTitle[metadata(h).$1]??=[]).add(h);}
  for(final bucket in byTitle.values){for(var i=0;i<bucket.length;i++){for(var j=i+1;j<bucket.length;j++){
    final a=bucket[i],b=bucket[j];if(_catalog(a.platform)==_catalog(b.platform))continue;
    final (t,ac)=metadata(a);final (_,bc)=metadata(b);if(t.isEmpty||a.durationMs==null||b.durationMs==null||(a.durationMs!-b.durationMs!).abs()>2500)continue;
    if(a.isrc.isNotEmpty&&b.isrc.isNotEmpty&&a.isrc.toUpperCase()!=b.isrc.toUpperCase())continue;
    final x=ac.difference(bc),y=bc.difference(ac);if(x.length!=1||y.length!=1||!scriptCandidate(x.single,y.single))continue;
    final fa=RegExp(r'[\u0600-\u06ff]').hasMatch(x.single)?x.single:y.single;final en=fa==x.single?y.single:x.single;final key='$fa|$en';pairs[key]=(fa,en);final e=evidence[key]??=<String>{};e.add(t);if(a.isrc.isNotEmpty&&a.isrc.toUpperCase()==b.isrc.toUpperCase())e.add('isrc:${a.isrc.toUpperCase()}');else if(ac.intersection(bc).length>=2&&t.length>=5)e.add('coartists:$t');
  }}}
  final accepted=pairs.entries.where((e)=>(evidence[e.key]?.length??0)>=2).toList();final aliases=<String,String>{};
  for(final e in accepted){final (fa,en)=e.value;if(accepted.where((p)=>p.value.$1==fa||p.value.$2==en).length==1)aliases[fa]=en;}
  if(aliases.isEmpty)return hits;
  final labels=<String,String>{for(final h in hits)for(final n in [h.title,...h.artists])norm(n):n};
  String convert(String n)=>aliases.containsKey(norm(n))?labels[aliases[norm(n)]]??aliases[norm(n)]!:n;
  return hits.map((h)=>h.copyWith(title:h.kind=='artists'?convert(h.title):h.title,artists:h.artists.map(convert).toList(),artistIds:{for(final e in h.artistIds.entries)convert(e.key):e.value})).toList();
}

// Same credited artist and title, compatible known release years, and at
// least two independent catalogs. Retain editions; don't assert identical UPC.
List<Json> _groupAlbums(List<_Group> groups){
  final buckets=<List<_Group>>[];
  String key(_Group g){final (t,a)=metadata(g.hits.first);return a.isEmpty?'':'$t|${(a.toList()..sort()).join('|')}';}
  for(final g in groups){final k=key(g);final ys=g.hits.map((h)=>h.year).where((y)=>y.isNotEmpty).toSet();final possible=buckets.where((b){if(g.candidate||b.first.candidate||k.isEmpty||key(b.first)!=k||!b.expand((x)=>x.hits).every((a)=>g.hits.every((h)=>_compatibleReleaseTypes(a,h))))return false;final years={...ys,...b.expand((x)=>x.hits).map((h)=>h.year).where((y)=>y.isNotEmpty)};return years.length<=1;}).toList();if(possible.length==1){possible.single.add(g);}else{buckets.add([g]);}}
  final out=<Json>[];for(final bucket in buckets){final catalogs=bucket.expand((g)=>g.hits).map((h)=>_catalog(h.platform)).toSet();if(bucket.length<2||catalogs.length<2){out.addAll(bucket.map((g)=>g.row()));continue;}
    final links=<String,String>{};final all=<String,Set<String>>{};for(final g in bucket){for(final h in g.hits.where((h)=>!h.tentative)){links.putIfAbsent(h.platform,()=>h.url);(all[h.platform]??=<String>{}).add(h.url);}}
    if(links.containsKey('YM')){for(final g in bucket){final l=g.row()['links'] as Map;if(l['YM']==links['YM']&&l['Y']!=null){links['Y']=l['Y'] as String;break;}}}
    out.add({...bucket.first.row(),'links':links,'match_status':'possible_releases','artwork':_groupArtwork(bucket.expand((g)=>g.hits)),'alternatives':{for(final e in all.entries)if(e.value.length>1)e.key:e.value.where((u)=>u!=links[e.key]).toList()},'releases':bucket.map((g)=>g.row()).toList()});
  }return out;
}

final _fanProfile = RegExp(
  r'(?:^|\s)(?:fans?|fanpage|tribute|unofficial|reuploads?|lyrics|هواداران|طرفداران|فن پیج)(?:\s|$)',
);

/// Attach provider-local display data to each observed link before the raw hits
/// are discarded. The native rank is comparable within its provider.
void describeRows(
  Map<String, List<Json>> rows,
  List<Hit> hits,
  String query, {
  bool search = false,
}) {
  final byUrl = {for (final h in hits) h.url: h};
  final linked = <String, Set<String>>{},
      worksByProfile = <String, List<Hit>>{};
  for (final h in hits.where((h) => h.kind != 'artists' && !h.tentative)) {
    for (final id in _linkedArtists(h).values) {
      (linked['${h.platform}:$id'] ??= {}).add(titleKey(h));
      if (search && h.kind == 'tracks')
        (worksByProfile['${h.platform}:$id'] ??= []).add(h);
    }
  }
  final normalized = norm(query);
  final evidence = search ? _ArtistEvidence(hits) : null;
  for (final group in rows.entries) {
    for (final row in [
      ...group.value,
      for (final outer in group.value)
        ...(outer['profiles'] as List? ?? []).whereType<Json>(),
    ]) {
      final links = Map<String, String>.from(row['links'] as Map);
      final urls = {
        ...links.values,
        for (final values
            in (row['alternatives'] as Map? ?? {}).values.whereType<List>())
          ...values.cast<String>(),
      };
      final sources = <String, Json>{};
      for (final url in urls) {
        final hit = byUrl[url];
        if (hit == null) continue;
        sources[url] = {
          'platform': hit.platform,
          'id': hit.id,
          'url': url,
          'name': hit.kind == 'tracks'
              ? cleanTrackTitle(hit.title, hit.artists)
              : hit.title,
          'artists': hit.artists,
          'rank': hit.rank,
          if (hit.artwork.isNotEmpty) 'artwork': observedArtwork(hit),
          if (hit.year.isNotEmpty) 'year': hit.year,
          if (hit.releaseDate.isNotEmpty) 'release_date': hit.releaseDate,
          if (hit.durationMs != null && hit.durationMs! > 0)
            'duration_ms': hit.durationMs,
          if (hit.kind == 'albums')
            for (final key in ['trackCount', 'track_count', 'totalTracks'])
              if (hit.releaseMetadata[key] is int &&
                  (hit.releaseMetadata[key] as int) > 0)
                key: hit.releaseMetadata[key],
          if (hit.popularity != null) 'popularity': hit.popularity,
          if (hit.providerVerified) 'verified': true,
          'release_type': hit.releaseType.name,
          'candidate': hit.tentative,
          if (search &&
              group.key == 'artists' &&
              worksByProfile.containsKey('${hit.platform}:${hit.id}'))
            'linked_recordings': [
              for (final h in worksByProfile['${hit.platform}:${hit.id}']!.take(
                24,
              ))
                {
                  'kind': h.kind,
                  'platform': h.platform,
                  'id': h.id,
                  'url': h.url,
                  'title': h.title,
                  'artists': h.artists,
                  'duration_ms': h.durationMs,
                  'isrc': h.isrc,
                  'youtube_id': h.youtubeId,
                  'artist_ids': h.artistIds,
                  'profile_id': h.profileId,
                  'profile_name': h.profileName,
                },
            ],
          if (hit.artistIds.isNotEmpty) 'artist_ids': hit.artistIds,
        };
      }
      row['source_rows'] = sources;
      row['link_provenance'] = {
        for (final e in links.entries)
          e.key: byUrl.containsKey(e.value) ? 'direct_hit' : 'shared_id_alias',
      };
      if (!search || group.key != 'artists') continue;
      final observed = [
        for (final url in links.values)
          if (byUrl[url] case final h?) h,
      ];
      final proofs = <List<String>>[];
      for (var i = 0; i < observed.length; i++) {
        for (final b in observed.skip(i + 1)) {
          final a = observed[i];
          if (evidence!.proof(a, b) || sameResource(a, b))
            proofs.add([a.url, b.url]);
        }
      }
      if (proofs.isNotEmpty) row['verified_pairs'] = proofs;
      Json best = {'score': -1e6};
      for (final h in observed) {
        final name = norm(h.title);
        final queryWords = normalized.split(' ').toSet();
        final exact = name == normalized;
        final tokens = name.split(' ').toSet().containsAll(queryWords);
        final phoneticHint = scriptCandidate(h.title, query);
        final text = exact
            ? 36
            : tokens
            ? 33
            : phoneticHint
            ? 30
            : name.contains(normalized)
            ? 17
            : 0;
        final works = linked['${h.platform}:${h.id}']?.length ?? 0;
        final fan =
            _fanProfile.hasMatch(name) ||
            _fanProfile.hasMatch(
              norm(Uri.tryParse(h.url)?.pathSegments.lastOrNull ?? ''),
            );
        final native = 22 / (1 + h.rank.clamp(0, 1000));
        final score =
            text +
            native +
            math.min(14, works * 4) +
            (h.providerVerified ? 5 : 0) +
            (proofs.isEmpty ? 0 : 7) -
            (fan && !exact ? 18 : 0);
        if (score > (best['score'] as num)) {
          best = {
            'score': score,
            'name_match': exact
                ? 'exact'
                : tokens
                ? 'query_tokens'
                : phoneticHint
                ? 'script_variant'
                : 'other',
            'native_rank': h.rank,
            'provider': h.platform,
            'linked_works': works,
            'verified': h.providerVerified,
            'fan_indicator': fan,
            'verified_pairs': proofs.length,
          };
        }
      }
      row['ranking'] = best;
    }
    if (search && group.key == 'artists') {
      group.value.sort((a, b) {
        final score = (b['ranking']['score'] as num).compareTo(
          a['ranking']['score'] as num,
        );
        return score != 0
            ? score
            : (a['links'] as Map).values.first.toString().compareTo(
                (b['links'] as Map).values.first.toString(),
              );
      });
    }
  }
}
