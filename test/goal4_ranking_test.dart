import 'package:test/test.dart';
import 'package:tunehub_core/src/infrastructure/network/request_telemetry.dart';
import 'package:tunehub_core/src/domain/matching.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test(
    'nested adapter and SDK calls share a single search evidence budget',
    () async {
      final counts = RequestTelemetry();
      await counts.measure(
        () => ProviderRequestPolicy.run(() => true, () async {
          RequestTelemetry.request();
          await ProviderRequestPolicy.run(() => true, () async {
            RequestTelemetry.sdkRequest();
            expect(RequestTelemetry.request, throwsStateError);
          });
        }, maxRequests: 2),
      );
      expect(counts.toJson(), {
        'adapter_http_requests': 1,
        'adapter_http_retries': 0,
        'sdk_http_requests': 1,
      });
    },
  );
  test(
    'independently evidenced native artist leads exact-name fan and lower ranked homonym',
    () {
      final hits = [
        for (final (i, name)
            in ['Amir Tataloo', 'Tataloo', 'Amir Tataloo Fanpage'].indexed)
          Hit(
            kind: 'artists',
            platform: 'SC',
            id: 'u$i',
            title: name,
            url: 'https://example.test/u$i',
            rank: i,
          ),
        for (var i = 0; i < 3; i++)
          Hit(
            kind: 'tracks',
            platform: 'SC',
            id: 't$i',
            title: 'Song $i',
            artists: ['Amir Tataloo'],
            profileId: 'u0',
            profileName: 'Amir Tataloo',
            url: 'https://example.test/t$i',
            durationMs: 180000,
          ),
      ];
      for (final order in [hits, hits.reversed.toList()]) {
        final rows = mergeHits(order, 'Tataloo', showDirectProfiles: true);
        describeRows(rows, order, 'Tataloo', search: true);
        expect(rows['artists']!.first['links']['SC'], hits.first.url);
        expect(rows['artists']!.first['ranking']['linked_works'], 3);
        expect(rows['artists']!.last['ranking']['fan_indicator'], true);
        expect(rows['artists']!.length, 3);
      }
    },
  );

  test('explicit featured credit stays separate from multi-primary credit', () {
    Hit track(String title) => Hit(
      kind: 'tracks',
      platform: 'Spotify',
      id: 't',
      url: 'track',
      title: title,
      artists: ['A', 'B'],
    );
    expect(featuredCredits(track('Song (feat. Guest)')), {'guest'});
    expect(featuredCredits(track('Song')), isEmpty);
  });
}
