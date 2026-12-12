import 'dart:convert';
import 'dart:io';
import 'src/infrastructure/cache/identity_cache.dart';
import 'src/domain/model.dart';

/// Optional native (Flutter mobile/desktop/CLI) JSON storage. Pass an
/// app-owned file path. A single store serializes its own writes. Do not share
/// a file between simultaneously writing processes; last writer may win.
class FileIdentityCacheStore implements ManagedCacheStore {
  final File file;
  final int maxEntries;
  static const _maxBytes = 4 * 1024 * 1024;
  Future<void> _pending=Future<void>.value();
  FileIdentityCacheStore(String path,{this.maxEntries=128}):file=File(path){
    if(maxEntries<1)throw ArgumentError.value(maxEntries,'maxEntries');
  }
  Future<Json> _load()async{
    try{
      if(!await file.exists())return {};
      if(await file.length()>_maxBytes)return {};
      final raw=jsonDecode(await file.readAsString());
      if(raw is! Map)return {};
      return Map<String,dynamic>.from(raw);
    }catch(_){return {};}
  }
  @override Future<Json?> read(String key)async{
    await _pending;
    final all=await _load(),row=all[key];
    return row is Map?Map<String,dynamic>.from(row):null;
  }
  @override Future<Map<String, Json>> entries() async {
    await _pending;
    return _records(await _load());
  }
  Map<String, Json> _records(Json all) => {
    for (final e in all.entries)
      if (e.value is Map) e.key: Json.from(e.value as Map),
  };
  @override Future<void> write(String key,Json value) => edit((all) {
    all.remove(key);
    all[key] = value;
  });
  @override Future<void> edit(void Function(Map<String, Json>) change){
    final op=_pending.then((_)async{
      final all=_records(await _load());
      change(all);
      if (all.isEmpty) {
        if (await file.exists()) await file.delete();
        return;
      }
      while(all.length>maxEntries)all.remove(all.keys.first);
      var encoded = utf8.encode(jsonEncode(all));
      while (encoded.length > _maxBytes && all.length > 1) {
        all.remove(all.keys.first);
        encoded = utf8.encode(jsonEncode(all));
      }
      if (encoded.length > _maxBytes) {
        throw ArgumentError('Cache entry exceeds the file size limit');
      }
      await file.parent.create(recursive:true);
      final temp=await file.parent.createTemp('.identity-write-');
      try{
        final staged=File('${temp.path}${Platform.pathSeparator}cache.json');
        await staged.writeAsBytes(encoded,flush:true);
        await staged.rename(file.absolute.path);
      }finally{await temp.delete(recursive:true);}
    });
    _pending=op.then<void>((_) {},onError:(Object _,StackTrace __){});
    return op;
  }
  @override Future<void> clear(){
    final op=_pending.then((_)async{if(await file.exists())await file.delete();});
    _pending=op.then<void>((_) {},onError:(Object _,StackTrace __){});
    return op;
  }
}
