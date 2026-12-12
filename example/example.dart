import 'package:tunehub_core/tunehub_core.dart';
Future<void> main()async{
  final engine=UnifiedMusicSearch();
  try{await for(final snapshot in engine.searchStream('Linkin Park Numb')){
    print('${snapshot.stage}: ${snapshot.elapsedMs} ms');
    for(final track in snapshot.results['tracks']!){print('${track['name']} ${track['links']}');}
  }}finally{engine.close();}
}
