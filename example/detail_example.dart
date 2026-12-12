import 'package:tunehub_core/tunehub_core.dart';

Future<void> main() async {
  final engine = UnifiedMusicSearch();
  final token = CancellationToken();
  try {
    final search = await engine.search('Reza Pishro', cancellation: token);
    final artists = search.items(MusicKind.artist);
    if (artists.isEmpty) return;
    final artist = await engine.fetchArtist(
      artists.first,
      options: const DetailOptions(albumLimit: 30, trackLimit: 100, expandAlbums: 5),
      cancellation: token,
      onUpdate: (partial) => print('Artist links so far: ${partial.item.links}'),
    );
    print(artist.item.links);
    final albums = artist.items(MusicKind.album);
    final tracks = artist.items(MusicKind.track);
    if (albums.isNotEmpty) {
      final album = await engine.fetchAlbum(albums.first, cancellation: token);
      print(album.items(MusicKind.track).map((t) => t.name).toList());
    }
    if (tracks.isNotEmpty) {
      final track = await engine.fetchTrack(tracks.first, cancellation: token);
      print(track.toJson());
    }
  } finally {
    token.cancel();
    engine.close();
  }
}
