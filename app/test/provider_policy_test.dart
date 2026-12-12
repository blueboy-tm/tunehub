import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tunehub_app/core/provider_policy/provider_policy.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test(
    'disabling a provider during bootstrap prevents its next HTTP request',
    () async {
      final started = Completer<void>();
      final response = Completer<http.Response>();
      var requests = 0;
      var enabled = true;
      final adapter = SpotifyProvider(
        client: MockClient((request) {
          requests++;
          started.complete();
          return response.future;
        }),
      );
      addTearDown(adapter.close);
      final client = PolicyProvider(adapter, (_) => enabled);
      final operation = client.fetchDetail(
        MusicItem(kind: MusicKind.track, name: 'Track'),
        'https://open.spotify.com/track/7IQx3bMB3zDDYllOzEbWQl',
        const DetailOptions(),
      );
      final failed = expectLater(operation, throwsStateError);
      await started.future;
      enabled = false;
      response.complete(
        http.Response(
          '<script id="__NEXT_DATA__">{"props":{"pageProps":{"state":'
          '{"settings":{"session":{"accessToken":"fixture",'
          '"accessTokenExpirationTimestampMs":9999999999999,'
          '"isAnonymous":true}}}}}}</script>',
          200,
        ),
      );
      await failed;
      expect(requests, 1);
      await expectLater(client.search('Track'), throwsStateError);
      expect(requests, 1);
    },
  );
}
