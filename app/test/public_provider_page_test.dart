import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/discovery/domain/public_provider_page.dart';

void main() {
  test('only known public provider page shapes are available', () {
    for (final (provider, url) in [
      ('YM', 'https://music.youtube.com/watch?v=abcdefghijk'),
      ('Y', 'https://www.youtube.com/channel/UCfixture'),
      ('Spotify', 'https://open.spotify.com/track/fixture'),
      ('SC', 'https://soundcloud.com/artist/sets/album'),
    ]) {
      expect(publicProviderPage(provider, url)?.toString(), url);
    }
  });
  test('reject media links, credentials, tokens and lookalike hosts', () {
    for (final (provider, url) in [
      ('Y', 'https://www.youtube.com.evil.test/watch?v=abcdefghijk'),
      ('Y', 'https://www.youtube.com/watch?v=abcdefghijk&token=secret'),
      ('Y', 'https://user@www.youtube.com/watch?v=abcdefghijk'),
      ('Y', 'https://www.youtube.com:8443/watch?v=abcdefghijk'),
      ('Y', 'https://media.googlevideo.com/videoplayback'),
      ('SC', 'https://soundcloud.com/artist/track?secret_token=secret'),
      ('Spotify', 'http://open.spotify.com/track/fixture'),
      ('Spotify', 'https://open.spotify.com/track/fixture#token'),
      ('YM', 'https://www.youtube.com/watch?v=abcdefghijk'),
    ]) {
      expect(publicProviderPage(provider, url), isNull);
    }
    expect(publicProviderPage('Y', null), isNull);
  });
}
