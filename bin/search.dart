import 'dart:convert';
import 'dart:io';
import 'package:tunehub_core/tunehub_core.dart';

Future<void> main(List<String> args)async{
  if(args.isEmpty){stderr.writeln('Usage: dart run bin/search.dart "query" [--progressive] [--strict-recordings] [--provider YM|Y|Spotify|SC] [--limit 10] [--include-candidates]');exitCode=64;return;}
  final query=args.first;final progressive=args.contains('--progressive');final strict=args.contains('--strict-recordings');final candidates=args.contains('--include-candidates');
  int limit=10;String? provider;for(var i=1;i<args.length;i++){if(args[i]=='--limit'&&i+1<args.length){limit=int.tryParse(args[++i])??0;}else if(args[i]=='--provider'&&i+1<args.length){provider=args[++i];}else if(!['--progressive','--strict-recordings','--include-candidates'].contains(args[i])){stderr.writeln('Unknown option: ${args[i]}');exitCode=64;return;}}
  final all=<SearchProvider>[YouTubeMusicProvider(),YouTubeProvider(),SpotifyProvider(),SoundCloudProvider()];final selected=all.where((p)=>provider==null||p.platform==provider).toList();
  if(selected.isEmpty||limit<1||limit>50){stderr.writeln('Invalid --provider or --limit');for(final p in all)p.close();exitCode=64;return;}
  final engine=UnifiedMusicSearch(providers:selected);try{
    final stream=engine.searchStream(query,limit:limit,strictRecordings:strict,includeCandidates:candidates);
    await for(final s in stream){if(progressive){stdout.writeln(jsonEncode(s.toJson()));}else if(s.stage=='complete'){stdout.writeln(const JsonEncoder.withIndent('  ').convert(s.toJson()));}if(s.stage=='complete'&&s.providers.values.every((v)=>v['status']=='error'))exitCode=1;}
  }finally{for(final p in all)p.close();}
}
