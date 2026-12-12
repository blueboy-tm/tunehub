import 'dart:convert';
import 'dart:io';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_core/identity_file_store.dart';

Future<void> main(List<String> args)async{
  if(args.length<2||!MusicKind.values.any((k)=>k.name==args[0])){stderr.writeln('Usage: dart run bin/catalog.dart artist|album|track "query" [--index N] [--anchor-url URL] [--from-json search.json] [--album-limit 30] [--track-limit 100] [--expand-albums 5] [--youtube-metadata-budget 12] [--no-resolve] [--identity-cache FILE] [--refresh-identity] [--progressive] [--load-more]');exitCode=64;return;}
  final kind=MusicKind.values.byName(args[0]);var index=0,albums=30,tracks=100,expand=5,metadataBudget=12;String? file;var resolve=true,progressive=false,more=false;
  String? cacheFile, anchorUrl;var refreshIdentity=false;
  UnifiedMusicSearch? activeEngine;
  try{
    for(var i=2;i<args.length;i++){switch(args[i]){case '--index':index=int.parse(args[++i]);break;case '--anchor-url':anchorUrl=args[++i];break;case '--from-json':file=args[++i];break;case '--album-limit':albums=int.parse(args[++i]);break;case '--track-limit':tracks=int.parse(args[++i]);break;case '--expand-albums':expand=int.parse(args[++i]);break;case '--youtube-metadata-budget':metadataBudget=int.parse(args[++i]);break;case '--no-resolve':resolve=false;break;case '--identity-cache':cacheFile=args[++i];break;case '--refresh-identity':refreshIdentity=true;break;case '--progressive':progressive=true;break;case '--load-more':more=true;break;default:throw ArgumentError('Unknown option ${args[i]}');}}
    final engine=UnifiedMusicSearch(identityCacheStore:cacheFile==null?null:FileIdentityCacheStore(cacheFile));activeEngine=engine;
    final watch=Stopwatch()..start();final List<MusicItem> rows;
    if(file==null){rows=(await engine.search(args[1])).items(kind);}else{final raw=jsonDecode(await File(file).readAsString()) as Map;rows=(raw[kind.plural] as List? ?? []).map((x)=>MusicItem.fromRow(kind,Map<String,dynamic>.from(x as Map))).toList();}
    if(index<0||index>=rows.length)throw StateError('No result at index $index');
    stderr.writeln('Selection: ${watch.elapsedMilliseconds} ms; ${rows[index].name}');
    var selected = rows[index];
    if (anchorUrl != null) {
      final matching = selected.links.entries.where((entry) => entry.value == anchorUrl);
      if (matching.length != 1) throw ArgumentError('Anchor URL is absent or ambiguous');
      final entry = matching.single;
      selected = MusicItem(kind: selected.kind, name: selected.name, artists: selected.artists,
          links: {entry.key: entry.value}, matchStatus: selected.matchStatus, source: selected.source);
    }
    final identity=await engine.resolveIdentity(selected,resolveMissing:resolve,refreshIdentity:refreshIdentity);
    stderr.writeln('Identity: ${identity.elapsedMs} ms; ${identity.pages.length} resolved pages; cache=${identity.cacheHit?'hit':'miss'}; ${identity.pages.where((p)=>p.hasCatalog).length} with catalog children');
    void emit(ResolvedCatalog x){stdout.writeln(jsonEncode(x.toJson()));}
    final target=DetailOptions(albumLimit:albums,trackLimit:tracks,expandAlbums:expand,youtubeMetadataBudget:metadataBudget,resolveMissing:false,resolveRelatedArtists:false);
    ResolvedCatalog result;
    if(more){if(kind!=MusicKind.artist)throw ArgumentError('--load-more is for artists');final first=await engine.fetchArtistCatalog(identity,options:DetailOptions(albumLimit:albums<30?albums:30,trackLimit:tracks<100?tracks:100,expandAlbums:expand<5?expand:5,youtubeMetadataBudget:metadataBudget),onUpdate:progressive?emit:null);stderr.writeln('Initial: ${first.albums.length} releases, ${first.tracks.length} tracks; ${first.elapsedMs} ms');if(progressive)emit(first);result=await engine.loadMoreCatalog(first,options:target,onUpdate:progressive?emit:null);}else{result=await engine.fetchResolvedCatalog(identity,options:target,onUpdate:progressive?emit:null);}
    stdout.writeln(progressive?jsonEncode(result.toJson()):const JsonEncoder.withIndent('  ').convert(result.toJson()));
  }catch(e){stderr.writeln('Catalog error: $e');exitCode=1;}finally{activeEngine?.close();}
}
