import 'dart:convert';
import 'dart:io';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_core/identity_file_store.dart';

Future<void> main(List<String> args)async{
  if(args.length<2||!MusicKind.values.any((k)=>k.name==args[0])){stderr.writeln('Usage: dart run bin/identity.dart artist|album|track "query" [--index N] [--from-json search.json] [--no-resolve] [--identity-cache FILE] [--refresh-identity]');exitCode=64;return;}
  final kind=MusicKind.values.byName(args[0]);var index=0;String? file;var resolve=true;
  String? cacheFile;var refreshIdentity=false;
  UnifiedMusicSearch? activeEngine;
  try{
    for(var i=2;i<args.length;i++){switch(args[i]){case '--index':index=int.parse(args[++i]);break;case '--from-json':file=args[++i];break;case '--no-resolve':resolve=false;break;case '--identity-cache':cacheFile=args[++i];break;case '--refresh-identity':refreshIdentity=true;break;default:throw ArgumentError('Unknown option ${args[i]}');}}
    final engine=UnifiedMusicSearch(identityCacheStore:cacheFile==null?null:FileIdentityCacheStore(cacheFile));activeEngine=engine;
    final watch=Stopwatch()..start();final List<MusicItem> rows;
    if(file==null){rows=(await engine.search(args[1])).items(kind);}else{final raw=jsonDecode(await File(file).readAsString()) as Map;rows=(raw[kind.plural] as List? ?? []).map((x)=>MusicItem.fromRow(kind,Map<String,dynamic>.from(x as Map))).toList();}
    if(index<0||index>=rows.length)throw StateError('No result at index $index');
    stderr.writeln('Selection: ${watch.elapsedMilliseconds} ms; ${rows[index].name}');
    final identity=await engine.resolveIdentity(rows[index],resolveMissing:resolve,refreshIdentity:refreshIdentity);
    stderr.writeln('Identity: ${identity.elapsedMs} ms; cache=${identity.cacheHit?'hit':'miss'}');
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(identity.toJson()));
  }catch(e){stderr.writeln('Identity error: $e');exitCode=1;}finally{activeEngine?.close();}
}
