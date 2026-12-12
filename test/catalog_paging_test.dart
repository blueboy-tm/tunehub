import 'package:test/test.dart';
import 'package:tunehub_core/src/domain/catalog_paging.dart';

void main(){
  const path='/users/123/tracks';
  const href='https://api-v2.soundcloud.com/users/123/tracks?cursor=next&client_id=old';
  test('Load more consumes buffered items and resumes next_href without repeating page one',()async{
    final requests=<Map<String,String>>[];
    Future<dynamic> fetch(Map<String,String> args)async{
      requests.add({...args});
      return args['cursor']==null?{'collection':[{'id':1},{'id':2},{'id':3}],'next_href':href}:{'collection':[{'id':3},{'id':4}],'next_href':null};
    }
    final a=await readCatalogPages(path:path,limit:2,fetch:fetch,accept:(_)=>true);
    expect(a.rows.length,3);expect(a.exhausted,false);
    final b=await readCatalogPages(path:path,limit:3,fetch:fetch,accept:(_)=>true,previous:a);
    expect(requests,hasLength(1));
    final c=await readCatalogPages(path:path,limit:5,fetch:fetch,accept:(_)=>true,previous:b);
    expect(requests,hasLength(2));expect(requests.last['cursor'],'next');expect(requests.last.containsKey('client_id'),false);
    expect(c.rows.map((r)=>r['id']),[1,2,3,4]);expect(c.exhausted,true);
  });
  test('Failure retains rows and retries failed continuation',()async{
    var fail=true;
    Future<dynamic> fetch(Map<String,String> args)async{
      if(args['cursor']==null)return {'collection':[{'id':1}],'next_href':href};
      if(fail)throw StateError('network');return {'collection':[{'id':2}]};
    }
    final a=await readCatalogPages(path:path,limit:3,fetch:fetch,accept:(_)=>true);
    expect(a.rows,hasLength(1));expect(a.warning,isNotNull);expect(a.exhausted,false);
    fail=false;
    final b=await readCatalogPages(path:path,limit:3,fetch:fetch,accept:(_)=>true,previous:a);
    expect(b.rows,hasLength(2));expect(b.exhausted,true);
  });
  test('Rejects foreign continuation host',()async{
    var calls=0;
    final a=await readCatalogPages(path:path,limit:3,fetch:(_)async{calls++;return {'collection':[{'id':1}],'next_href':'https://example.invalid/users/123/tracks'};},accept:(_)=>true);
    expect(calls,1);expect(a.warning,isNotNull);expect(a.exhausted,false);
  });
  test('Spotify offsets count release slots, buffer editions, and resume',()async{
    final calls=<int>[];
    Future<OffsetCatalogBatch> fetch(int offset,int size)async{
      calls.add(offset);
      if(offset==0)return const OffsetCatalogBatch([{'id':'a'},{'id':'b'},{'id':'c'}],slotCount:2,totalSlots:4);
      expect(offset,2);
      return const OffsetCatalogBatch([{'id':'c'},{'id':'d'},{'id':'e'}],slotCount:2,totalSlots:4);
    }
    String key(Map<String,dynamic> x)=>x['id'] as String;
    final a=await readOffsetCatalogPages(limit:2,fetch:fetch,keyOf:key,pageSize:2);
    expect(a.rows,hasLength(3));expect(a.next,{'offset':'2'});
    final b=await readOffsetCatalogPages(limit:3,fetch:fetch,keyOf:key,previous:a,pageSize:2);
    expect(calls,[0]);
    final c=await readOffsetCatalogPages(limit:6,fetch:fetch,keyOf:key,previous:b,pageSize:2);
    expect(calls,[0,2]);expect(c.exhausted,true);
    expect(c.rows.map(key),['a','b','c','d','e']);
  });
  test('Spotify failed offset retains earlier pages and can retry',()async{
    var fail=true;
    Future<OffsetCatalogBatch> fetch(int offset,int size)async{
      if(offset==0)return const OffsetCatalogBatch([{'id':'a'}],slotCount:1,totalSlots:2);
      if(fail)throw StateError('network');
      return const OffsetCatalogBatch([{'id':'b'}],slotCount:1,totalSlots:2);
    }
    String key(Map<String,dynamic> x)=>x['id'] as String;
    final a=await readOffsetCatalogPages(limit:3,fetch:fetch,keyOf:key,pageSize:1);
    expect(a.rows,hasLength(1));expect(a.warning,isNotNull);expect(a.next,{'offset':'1'});
    fail=false;
    final b=await readOffsetCatalogPages(limit:3,fetch:fetch,keyOf:key,previous:a,pageSize:1);
    expect(b.rows.map(key),['a','b']);expect(b.exhausted,true);
  });
  test('Spotify unparseable terminal slots do not report exhaustion',()async{
    final a=await readOffsetCatalogPages(limit:3,fetch:(_,__)async=>const OffsetCatalogBatch([],slotCount:2,totalSlots:2),keyOf:(x)=>x['id'] as String);
    expect(a.exhausted,false);expect(a.warning,isNotNull);expect(a.next,{'offset':'0'});
  });
  test('Spotify short page without total stays resumable and partial',()async{
    final a=await readOffsetCatalogPages(limit:3,fetch:(_,__)async=>const OffsetCatalogBatch([{'id':'a'}],slotCount:1),keyOf:(x)=>x['id'] as String,pageSize:2);
    expect(a.exhausted,false);expect(a.next,{'offset':'1'});expect(a.warning,isNotNull);
  });
  test('YM section endpoints are explicit playlist IDs, never radio or search',(){
    expect(artistSectionPlaylistId('VLPLabc123'),'PLabc123');
    expect(artistSectionPlaylistId('PLabc123'),'PLabc123');
    expect(artistSectionPlaylistId('VLOLAK5uy_abc'),'OLAK5uy_abc');
    for(final invalid in ['VLRDabc','UCabc','MPREabc','https://music.youtube.com/playlist?list=PLabc','']){
      expect(artistSectionPlaylistId(invalid),isNull);
    }
  });
}
