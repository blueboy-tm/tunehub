/// In-memory continuation state. Never serialize cursors into public JSON.
class CatalogPageState {
  final List<Map<String,dynamic>> rows;
  final Map<String,String>? next;
  final Set<String> visited;
  final String? warning;
  CatalogPageState(List<Map<String,dynamic>> rows, Map<String,String>? next,
      Set<String> visited, {this.warning})
      : rows=List.unmodifiable(rows), next=next==null?null:Map.unmodifiable(next),
        visited=Set.unmodifiable(visited);
  bool get exhausted=>next==null&&warning==null;
}

/// Resume SoundCloud's linked_partitioning pagination, keeping buffered rows
/// even if the caller requested fewer than the page returned. A failed page
/// remains retryable and previous successful pages are never discarded.
Future<CatalogPageState> readCatalogPages({required String path, required int limit,
    required Future<dynamic> Function(Map<String,String>) fetch,
    required bool Function(Map<String,dynamic>) accept,
    CatalogPageState? previous, int maxPages=40}) async {
  final rows=<Map<String,dynamic>>[...?previous?.rows];
  final ids={for(final r in rows) '${r['id']??r['urn']??''}'};
  Map<String,String>? args=previous==null?{'limit':'50','linked_partitioning':'1'}:previous.next;
  final visited=<String>{...?previous?.visited};
  String? warning;
  if(previous!=null&&args==null) return previous;
  var pages=0;
  while(args!=null&&rows.length<limit&&pages<maxPages){
    final request=args;
    final key=Uri(queryParameters:request).query;
    if(visited.contains(key)){warning='Repeated continuation';break;}
    dynamic body;
    try{body=await fetch(request);}catch(_){warning='Page request failed; previous pages retained';break;}
    final collection=body is List?body:body is Map?body['collection']:null;
    if(collection is! List){warning='Invalid page response';break;}
    visited.add(key);pages++;
    for(final raw in collection){if(raw is! Map)continue;final r=Map<String,dynamic>.from(raw);final id='${r['id']??r['urn']??''}';if(id.isNotEmpty&&accept(r)&&ids.add(id))rows.add(r);}
    final href=body is Map?body['next_href']:null;
    if(href==null||href==''){args=null;break;}
    final u=Uri.tryParse('$href');
    if(u==null||u.scheme!='https'||u.host!='api-v2.soundcloud.com'||u.path!=path||u.userInfo.isNotEmpty||u.hasPort){warning='Unexpected continuation URL';args=null;break;}
    args={...u.queryParameters}..remove('client_id');
  }
  if(args!=null&&rows.length<limit&&warning==null)warning='Page budget reached; resume to continue';
  return CatalogPageState(rows,args,visited,warning:warning);
}

/// Spotify offsets count response slots (release groups), not distinct albums.
/// A slot may contain multiple editions. Preserve buffered editions for Load More.
class OffsetCatalogBatch {
  final List<Map<String,dynamic>> rows;
  final int slotCount;
  final int? totalSlots;
  const OffsetCatalogBatch(this.rows, {required this.slotCount, this.totalSlots});
}

Future<CatalogPageState> readOffsetCatalogPages({required int limit,
    required Future<OffsetCatalogBatch> Function(int offset,int pageSize) fetch,
    required String Function(Map<String,dynamic>) keyOf,
    CatalogPageState? previous, int pageSize=50, int maxPages=12,
    Duration timeBudget=const Duration(seconds:8)}) async {
  if(limit<1||pageSize<1||maxPages<1)throw ArgumentError('Invalid paging limits');
  final rows=<Map<String,dynamic>>[...?previous?.rows];
  final keys=rows.map(keyOf).where((k)=>k.isNotEmpty).toSet();
  final visited=<String>{...?previous?.visited};
  int? offset=previous==null?0:int.tryParse(previous.next?['offset']??'');
  if(previous!=null&&offset==null)return previous;
  if(rows.length>=limit&&previous!=null)return previous;
  String? warning;
  var pages=0;
  final watch=Stopwatch()..start();
  while(offset!=null&&rows.length<limit&&pages<maxPages){
    if(watch.elapsed>=timeBudget){warning='Discography time budget reached';break;}
    final current=offset;
    if(visited.contains('$current')){warning='Repeated offset';break;}
    OffsetCatalogBatch batch;
    try{batch=await fetch(current,pageSize);}catch(_){warning='Discography page request failed; retained previous pages';break;}
    if(batch.slotCount<0||(batch.totalSlots!=null&&batch.totalSlots!<0)){
      warning='Invalid discography counts';break;
    }
    if(batch.slotCount==0){
      if(batch.totalSlots!=null&&current>=batch.totalSlots!){visited.add('$current');offset=null;}
      else{warning='Empty discography page without confirmed end';}
      break;
    }
    if(!batch.rows.any((row)=>keyOf(row).isNotEmpty)){warning='Discography slots could not be parsed';break;}
    final before=rows.length;
    for(final row in batch.rows){final key=keyOf(row);if(key.isNotEmpty&&keys.add(key))rows.add(row);}
    final next=current+batch.slotCount;
    if(rows.length==before&&!(batch.totalSlots!=null&&next>=batch.totalSlots!)){
      warning='Discography page added no unique releases; retry to continue';break;
    }
    visited.add('$current');pages++;
    if(batch.totalSlots!=null&&next>=batch.totalSlots!){offset=null;break;}
    offset=next;
    if(batch.totalSlots==null&&batch.slotCount<pageSize){warning='Total not exposed; resume to confirm end';break;}
  }
  if(offset!=null&&rows.length<limit&&warning==null)warning='Discography page budget reached';
  return CatalogPageState(rows,offset==null?null:{'offset':'$offset'},visited,warning:warning);
}

/// Only explicit playlist IDs from the artist's Songs/Videos sections.
/// Do not reinterpret radio/mix IDs or arbitrary browse endpoints as a catalog.
String? artistSectionPlaylistId(String browseId){
  final id=browseId.startsWith('VL')?browseId.substring(2):browseId;
  return RegExp(r'^(PL|OLAK5uy_)[\w-]+$').hasMatch(id)?id:null;
}
