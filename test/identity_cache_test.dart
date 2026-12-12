import 'dart:io';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_core/identity_file_store.dart';
import 'package:tunehub_core/src/infrastructure/cache/identity_cache.dart' show ArtistIdentityCache;
import 'identity_catalog_test.dart' show PageMock, root, track, selected;

void main(){
  test('Memory cache returns artist references, then direct catalog is fetched fresh',()async{
    final a=root('YM','artists','a'),one=track('YM','1','Old'),two=track('YM','2','New');
    final p=PageMock('YM',{a.url:SourceDetail(a,children:[one])});
    final e=UnifiedMusicSearch(providers:[p]);
    try{
      final first=await e.resolveIdentity(selected(a));expect(first.cacheHit,false);
      p.pages[a.url]=SourceDetail(a,children:[two]);
      final second=await e.resolveIdentity(selected(a));expect(second.cacheHit,true);expect(p.fetched.length,1);
      expect(second.pages.single.sample.children,isEmpty);expect(second.links,first.links);
      expect((second.toJson()['pages'] as List).single['page_fetched'],false);
      final catalog=await e.fetchArtistCatalog(second);expect(catalog.tracks.map((x)=>x.name),['New']);expect(p.fetched.length,2);expect(p.queries,isEmpty);expect(p.broadSearches,0);
    }finally{e.close();}
  });
  test('Different selected IDs with identical names never share cache',()async{
    final a=root('YM','artists','a'),b=root('YM','artists','b');
    final p=PageMock('YM',{a.url:SourceDetail(a),b.url:SourceDetail(b)});final e=UnifiedMusicSearch(providers:[p]);
    try{await e.resolveIdentity(selected(a));final second=await e.resolveIdentity(selected(b));expect(second.cacheHit,false);expect(second.links['YM'],b.url);expect(p.fetched.length,2);}finally{e.close();}
  });
  test('Missing provider and Topic-only Y identity are not cached',()async{
    const topic='UCaaaaaaaaaaaaaaaaaaaaaa';final a=root('YM','artists',topic,shared:topic),y=root('Y','artists',topic,shared:topic);
    final p=PageMock('YM',{a.url:SourceDetail(a)}),q=PageMock('Y',{y.url:SourceDetail(y)});
    final e=UnifiedMusicSearch(providers:[p,q]);
    final item=MusicItem(kind:MusicKind.artist,name:a.title,links:{'YM':a.url,'Y':y.url});
    try{await e.resolveIdentity(item);expect((await e.resolveIdentity(item)).cacheHit,false);expect(q.fetched.length,2);}finally{e.close();}
    final missing=PageMock('SC',{}),e2=UnifiedMusicSearch(providers:[p,missing]);
    try{await e2.resolveIdentity(selected(a));expect((await e2.resolveIdentity(selected(a))).cacheHit,false);}finally{e2.close();}
  });
  test('File cache survives engine restart and preserves both YouTube channel references',()async{
    final dir=await Directory.systemTemp.createTemp('music-identity-test-');
    final path='${dir.path}${Platform.pathSeparator}identity.json';
    const topic='UCaaaaaaaaaaaaaaaaaaaaaa',official='UCbbbbbbbbbbbbbbbbbbbbbb';
    final a=root('YM','artists',topic,shared:topic),alias=root('Y','artists',topic,shared:topic),b=root('Y','artists',official,shared:official);
    final x=track('YM','abcdefghijk','First',shared:'abcdefghijk'),z=track('YM','abcdefghijl','Second',shared:'abcdefghijl');
    final y1=track('Y',x.id,x.title,shared:x.id,channel:official),y2=track('Y',z.id,z.title,shared:z.id,channel:official);
    final p=PageMock('YM',{a.url:SourceDetail(a,children:[x,z])}),q=PageMock('Y',{alias.url:SourceDetail(alias),b.url:SourceDetail(b,children:[y1,y2])},candidates:[b]);
    final item=MusicItem(kind:MusicKind.artist,name:a.title,links:{'YM':a.url,'Y':alias.url});
    final e=UnifiedMusicSearch(providers:[p,q],identityCacheStore:FileIdentityCacheStore(path));
    try{
      final original=await e.resolveIdentity(item);expect(original.pages.length,3);e.close();
      final p2=PageMock('YM',{}),q2=PageMock('Y',{}),e2=UnifiedMusicSearch(providers:[p2,q2],identityCacheStore:FileIdentityCacheStore(path));
      try{final restored=await e2.resolveIdentity(item);expect(restored.cacheHit,true);expect(restored.links['Y'],b.url);expect(restored.pages.length,3);expect(restored.pages.where((r)=>r.root.id==official).single.sharedWorks.toSet(),{x.id,z.id});expect(p2.fetched+q2.fetched,isEmpty);expect(q2.queries,isEmpty);await e2.clearIdentityCache();expect(await File(path).exists(),false);}finally{e2.close();}
    }finally{e.close();await dir.delete(recursive:true);}
  });
  test('Force refresh and expiration perform direct identity lookup',()async{
    final a=root('YM','artists','a');final p=PageMock('YM',{a.url:SourceDetail(a)});
    final store=MemoryIdentityCacheStore(),e=UnifiedMusicSearch(providers:[p],identityCacheStore:store);
    try{await e.resolveIdentity(selected(a));expect((await e.resolveIdentity(selected(a),refreshIdentity:true)).cacheHit,false);expect(p.fetched.length,2);
      final cache=ArtistIdentityCache(store,const Duration(hours:24));final key=cache.key(selected(a),[p],10,true)!;final row=(await store.read(key))!;await store.write(key,{...row,'saved_ms':0});expect((await e.resolveIdentity(selected(a))).cacheHit,false);expect(p.fetched.length,3);
    }finally{e.close();}
  });
  test('Invalid cache JSON is a miss, not a failed identity',()async{
    final dir=await Directory.systemTemp.createTemp('music-identity-corrupt-');final path='${dir.path}${Platform.pathSeparator}identity.json';await File(path).writeAsString('{bad json');
    final a=root('YM','artists','a'),p=PageMock('YM',{a.url:SourceDetail(a)});final e=UnifiedMusicSearch(providers:[p],identityCacheStore:FileIdentityCacheStore(path));
    try{expect((await e.resolveIdentity(selected(a))).cacheHit,false);expect((await e.resolveIdentity(selected(a))).cacheHit,true);}finally{e.close();await dir.delete(recursive:true);}
  });
  test('Album identity remains live and is not persisted in artist cache',()async{
    final a=root('YM','albums','a',title:'Release',artists:['Artist']),p=PageMock('YM',{a.url:SourceDetail(a)});final e=UnifiedMusicSearch(providers:[p]);
    try{await e.resolveIdentity(selected(a));expect((await e.resolveIdentity(selected(a))).cacheHit,false);expect(p.fetched.length,2);}finally{e.close();}
  });
}
