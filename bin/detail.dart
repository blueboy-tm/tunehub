import 'dart:convert';
import 'dart:io';
import 'package:tunehub_core/tunehub_core.dart';

Future<void> main(List<String> args)async{
  if(args.length<2||!MusicKind.values.any((k)=>k.name==args[0])){stderr.writeln('Usage: dart run bin/detail.dart artist|album|track "query" [--index 0] [--album-limit 30] [--track-limit 100] [--expand-albums 5] [--progressive] [--load-more] [--from-json path] [--no-resolve] [--no-related] [--recover-youtube] [--recovery-link-budget 0..18]');exitCode=64;return;}
  final kind=MusicKind.values.byName(args.first);final query=args[1];var index=0,albums=30,tracks=100,expand=5,recoveryBudget=0;String? file;var progressive=false,resolve=true,related=true,loadMore=false,recoverYoutube=false;
  for(var i=2;i<args.length;i++){
    switch(args[i]){case '--index':index=int.parse(args[++i]);break;case '--album-limit':albums=int.parse(args[++i]);break;case '--track-limit':tracks=int.parse(args[++i]);break;case '--expand-albums':expand=int.parse(args[++i]);break;case '--from-json':file=args[++i];break;case '--progressive':progressive=true;break;case '--load-more':loadMore=true;break;case '--no-resolve':resolve=false;break;case '--no-related':related=false;break;case '--recover-youtube':recoverYoutube=true;break;case '--recovery-link-budget':recoveryBudget=int.parse(args[++i]);recoverYoutube=true;break;default:throw ArgumentError('Unknown option ${args[i]}');}
  }
  final engine=UnifiedMusicSearch();try{
    final searchWatch=Stopwatch()..start();final List<MusicItem> items;if(file!=null){final data=jsonDecode(await File(file).readAsString()) as Map;items=(data[kind.plural] as List? ?? []).map((x)=>MusicItem.fromRow(kind,Map<String,dynamic>.from(x as Map))).toList();}else{items=(await engine.search(query)).items(kind);}
    if(index<0||index>=items.length){stderr.writeln('No result at index $index');exitCode=1;return;}
    stderr.writeln('Selection: ${searchWatch.elapsedMilliseconds} ms');final item=items[index];stderr.writeln('Selected ${kind.name}: ${item.name} (${item.links.keys.join(', ')})');
    final target=DetailOptions(albumLimit:albums,trackLimit:tracks,expandAlbums:expand,resolveMissing:resolve,resolveRelatedArtists:related,recoverYoutubeCatalog:recoverYoutube,recoveryLinkBudget:recoveryBudget);
    void update(MusicDetails s){if(progressive)stdout.writeln(jsonEncode(s.toJson()));}
    MusicDetails result;
    if(loadMore){
      if(kind!=MusicKind.artist||(albums<=30&&tracks<=100&&expand<=5))throw ArgumentError('--load-more requires artist and at least one limit above the default');
      final initial=DetailOptions(albumLimit:albums<30?albums:30,trackLimit:tracks<100?tracks:100,expandAlbums:expand<5?expand:5,resolveMissing:resolve,resolveRelatedArtists:related,recoverYoutubeCatalog:recoverYoutube,recoveryLinkBudget:recoveryBudget);
      final first=await engine.fetchArtist(item,options:initial,onUpdate:progressive?update:null);
      stderr.writeln('Initial catalog: ${first.items(MusicKind.album).length} releases, ${first.items(MusicKind.track).length} tracks; ${first.elapsedMs} ms; providers=${jsonEncode(first.providers)}');
      if(progressive)stdout.writeln(jsonEncode(first.toJson()));
      result=await engine.loadMoreArtist(first,options:target,onUpdate:progressive?update:null);
    }else{result=await engine.fetchDetails(item,options:target,onUpdate:progressive?update:null);}
    stdout.writeln(progressive?jsonEncode(result.toJson()):const JsonEncoder.withIndent('  ').convert(result.toJson()));
  }catch(e){stderr.writeln('Detail error: $e');exitCode=1;}finally{engine.close();}
}
