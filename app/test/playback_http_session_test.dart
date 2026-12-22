import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/media_extraction/domain/extracted_media.dart';
import 'package:tunehub_app/features/playback/data/playback_http_session.dart';

const _origin = 'https://audio.example.test';
const _cdn = 'https://cdn.example.test';

MediaFormat _format(String url, {bool hls = false}) {
  return ExtractedMedia.fromJson({
    'url': url,
    'http_headers': {
      'User-Agent': 'global-agent',
      'Accept': 'audio/*',
      'Referer': 'https://source.example.test/?ticket=ref-secret',
      'Cookie': 'unscoped=never-send',
      'Authorization': 'Bearer never-send',
      'Accept-Language': 'en',
    },
    'cookies': 'shared=global; Domain=.example.test; Path=/media; Secure',
    'formats': [
      {
        'url': url,
        'protocol': hls ? 'm3u8_native' : 'https',
        'vcodec': 'none',
        'acodec': 'aac',
        'http_headers': {
          'USER-AGENT': 'format-agent',
          'OrIgIn': 'https://source.example.test',
          'Sec-Fetch-Mode': 'cors',
          'Accept-Language': 'malformed\u0000value',
          'Host': 'injected.example.test',
          'X-Access-Token': 'never-send',
        },
        'cookies':
            'shared=format; Domain=.example.test; Path=/media; Secure; '
            'host=only; Domain=audio.example.test; Path=/; Secure; '
            'old=expired; Domain=audio.example.test; Path=/; Expires=1; '
            'foreign=invalid; Domain=other.test; Path=/; '
            'raw=unscoped; Path=/',
      },
    ],
  }, extractedAt: DateTime.utc(2026)).formats.single;
}

void main() {
  late HttpServer origin;
  late HttpClient player;
  late Future<void> Function(HttpRequest) respond;
  late List<({Uri url, Map<String, List<String>> headers})> requests;

  setUp(() async {
    requests = [];
    origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    player = HttpClient();
    origin.listen((request) async {
      try {
        await respond(request);
      } finally {
        await request.response.close();
      }
    });
  });
  tearDown(() async {
    player.close(force: true);
    await origin.close(force: true);
  });

  Future<PlaybackHttpSession> start(MediaFormat format) async {
    final session = await PlaybackHttpSession.start(
      format,
      client: _FixtureClient(origin.port, (uri, headers) {
        final fields = <String, List<String>>{};
        headers.forEach((name, values) => fields[name] = values);
        requests.add((url: uri, headers: fields));
      }),
    );
    addTearDown(session.close);
    return session;
  }

  Future<HttpClientResponse> get(Uri url, {String? range}) async {
    final request = await player.getUrl(url);
    if (range != null) request.headers.set('range', range);
    return request.close();
  }

  test(
    'temporary upstream errors are consumable and access errors are not retry hints',
    () async {
      var status = 503;
      respond = (request) async {
        request.response.statusCode = status;
      };
      final session = await start(_format('$_origin/media/song.aac'));
      for (final code in [502, 503, 504, 401, 403, 429, 404]) {
        status = code;
        final response = await get(session.playerUrl);
        expect(response.statusCode, code);
        await response.drain<void>();
        expect(
          session.takeTransientUpstream(),
          const {502, 503, 504}.contains(code),
        );
        expect(session.takeTransientUpstream(), isFalse);
      }
    },
  );

  test('streams a signed direct file with merged headers and ranges', () async {
    final continueBody = Completer<void>();
    respond = (request) async {
      request.response
        ..statusCode = 206
        ..bufferOutput = false
        ..headers.set('content-range', 'bytes 10-34/35')
        ..headers.set('accept-ranges', 'bytes')
        ..contentLength = 25
        ..write('initial bytes');
      await request.response.flush();
      await continueBody.future;
      request.response.write(' and the end');
    };
    addTearDown(() {
      if (!continueBody.isCompleted) continueBody.complete();
    });
    final session = await start(
      _format('$_origin/media/song.aac?sig=signed-secret'),
    );
    expect(session.playerUrl.toString(), isNot(contains('signed-secret')));
    expect(session.playerUrl.query, isEmpty);
    final response = await get(session.playerUrl, range: 'bytes=10-');
    expect(response.statusCode, 206);
    expect(response.headers.value('content-range'), 'bytes 10-34/35');
    final chunks = StreamIterator(response);
    try {
      expect(await chunks.moveNext(), isTrue);
      final bytes = <int>[...chunks.current];
      continueBody.complete();
      while (await chunks.moveNext()) {
        bytes.addAll(chunks.current);
      }
      expect(utf8.decode(bytes), 'initial bytes and the end');
    } finally {
      await chunks.cancel();
    }

    final request = requests.single;
    expect(request.url.query, 'sig=signed-secret');
    expect(request.headers, containsPair('range', ['bytes=10-']));
    expect(request.headers, containsPair('user-agent', ['format-agent']));
    expect(request.headers, containsPair('accept', ['audio/*']));
    expect(request.headers, containsPair('accept-language', ['en']));
    expect(
      request.headers,
      containsPair('origin', ['https://source.example.test']),
    );
    expect(
      request.headers,
      containsPair('referer', [
        'https://source.example.test/?ticket=ref-secret',
      ]),
    );
    expect(request.headers, containsPair('sec-fetch-mode', ['cors']));
    expect(
      request.headers,
      containsPair('cookie', ['shared=format; host=only']),
    );
    expect(request.headers, isNot(contains('authorization')));
    expect(request.headers, isNot(contains('x-access-token')));
    expect(request.headers['host'], isNot(['injected.example.test']));
  });

  test(
    'rechecks context on HLS redirects, variants, init and media requests',
    () async {
      respond = (request) async {
        final response = request.response;
        switch (request.uri.path) {
          case '/media/start.m3u8':
            response.statusCode = 302;
            response.headers.set('location', '$_origin/media/sub/master');
            response.headers.add(
              'set-cookie',
              'rotated=next; Path=/media/sub; Secure',
            );
          case '/media/sub/master':
            response.write(
              '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=12000\nvariant?sig=variant-secret\n',
            );
          case '/media/sub/variant':
            response.write(
              '#EXTM3U\n#EXT-X-MAP:URI="init.mp4?sig=init-secret"\n'
              '#EXTINF:1,\nseg.m4s?sig=segment-secret\n'
              '#EXTINF:1,\n$_cdn/media/part.m4s?sig=cdn-secret\n'
              '#EXTINF:1,\n/media-other/part.m4s\n#EXT-X-ENDLIST\n',
            );
          case '/media/sub/seg.m4s':
            response.statusCode = 307;
            response.headers.set(
              'location',
              '$_cdn/media/part.m4s?sig=redirect-secret',
            );
          default:
            if (request.uri.query == 'sig=redirect-secret') {
              response.headers.add(
                'set-cookie',
                'edge=cdn; Path=/media; Secure',
              );
            }
            response.write('fixture bytes');
        }
      };
      final session = await start(
        _format('$_origin/media/start.m3u8', hls: true),
      );
      Future<String> read(Uri uri) async {
        final response = await get(uri);
        expect(response.statusCode, 200);
        expect(response.headers.value('set-cookie'), isNull);
        expect(response.headers.value('location'), isNull);
        return utf8.decoder.bind(response).join();
      }

      final master = await read(session.playerUrl);
      final variant = Uri.parse(const LineSplitter().convert(master).last);
      final media = await read(variant);
      expect(master + media, isNot(contains('secret')));
      expect(master + media, isNot(contains('.example.test')));
      final init = RegExp(r'URI="([^"]+)"').firstMatch(media)![1]!;
      expect(await read(Uri.parse(init)), 'fixture bytes');
      for (final uri
          in const LineSplitter()
              .convert(media)
              .where((line) => line.startsWith('http:'))) {
        expect(await read(Uri.parse(uri)), 'fixture bytes');
      }
      expect(requests.map((request) => request.url.path), [
        '/media/start.m3u8',
        '/media/sub/master',
        '/media/sub/variant',
        '/media/sub/init.mp4',
        '/media/sub/seg.m4s',
        '/media/part.m4s',
        '/media/part.m4s',
        '/media-other/part.m4s',
      ]);
      expect(requests[1].headers['cookie'], [
        'rotated=next; shared=format; host=only',
      ]);
      expect(requests[3].headers['referer'], isNotNull);
      expect(requests[4].headers['cookie'], [
        'rotated=next; shared=format; host=only',
      ]);
      expect(requests[5].headers['cookie'], isNull);
      expect(requests[6].headers['cookie'], ['edge=cdn']);
      expect(requests[7].headers['cookie'], ['host=only']);
      for (final request in requests.where(
        (request) => request.url.origin == _cdn,
      )) {
        expect(request.headers['referer'], isNull);
        expect(request.headers['origin'], isNull);
        expect(request.headers['user-agent'], isNot(['format-agent']));
      }
    },
  );

  test(
    'rejects insecure redirects and closes the URL without leaking errors',
    () async {
      respond = (request) async {
        request.response
          ..statusCode = 302
          ..headers.set(
            'location',
            'http://audio.example.test/media?sig=private',
          )
          ..write('provider body with cookie and URL');
      };
      final session = await start(_format('$_origin/media/audio.aac'));
      final unknown = await get(
        session.playerUrl.replace(path: '/wrong/audio.aac'),
      );
      expect(unknown.statusCode, 404);
      await unknown.drain<void>();
      final response = await get(session.playerUrl);
      expect(response.statusCode, 502);
      expect(await utf8.decoder.bind(response).join(), isEmpty);
      expect(response.headers.value('location'), isNull);
      expect(requests, hasLength(1));
      await session.close();
      await expectLater(
        get(session.playerUrl),
        throwsA(anyOf(isA<SocketException>(), isA<HttpException>())),
      );
    },
  );

  test(
    'logs HLS segment HTTP failures and relay manifest errors safely',
    () async {
      final messages = <String>[];
      final original = debugPrint;
      debugPrint = (message, {wrapWidth}) => messages.add(message ?? '');
      addTearDown(() => debugPrint = original);

      respond = (request) async {
        switch (request.uri.path) {
          case '/media/start.m3u8':
            request.response
              ..statusCode = 302
              ..headers.set(
                'location',
                '/media/index.m3u8?sig=redirect-secret',
              );
          case '/media/index.m3u8':
            request.response.write(
              '#EXTM3U\n#EXTINF:1,\nsegment?sig=segment-secret\n',
            );
          case '/media/segment':
            request.response
              ..statusCode = 403
              ..headers.set(
                'set-cookie',
                'sid=response-secret; Path=/; Secure',
              );
          case '/media/broken.m3u8':
            request.response.write('Invalid playlist containing body-secret');
        }
      };

      final session = await start(
        _format('$_origin/media/start.m3u8?sig=manifest-secret', hls: true),
      );
      final manifest = await get(session.playerUrl);
      expect(manifest.statusCode, 200);
      final body = await utf8.decoder.bind(manifest).join();
      final segmentUrl = Uri.parse(const LineSplitter().convert(body).last);
      final segment = await get(segmentUrl, range: 'bytes=0-9');
      expect(segment.statusCode, 403);
      await segment.drain<void>();
      expect(session.initialFormatForbidden, isFalse);

      final broken = await start(
        _format('$_origin/media/broken.m3u8', hls: true),
      );
      final badManifest = await get(broken.playerUrl);
      expect(badManifest.statusCode, 502);
      await badManifest.drain<void>();

      final output = messages.join('\n');
      expect(output, contains('relay.session created'));
      expect(
        output,
        contains(
          'relay.redirect resource=hls_manifest hop=0 status=302 decision=follow',
        ),
      );
      expect(output, contains('relay.hls_manifest received'));
      expect(output, contains('method=GET resource=hls_segment range=true'));
      expect(
        output,
        contains('failure=upstream_http_error resource=hls_segment status=403'),
      );
      expect(output, contains('set_cookies=1'));
      expect(
        output,
        contains(
          'relay.hls_manifest_rewrite resource=hls_manifest failure=relay_error',
        ),
      );
      expect(output, contains('PlaybackHttpSession._rewriteManifest'));
      expect(output, isNot(contains('secret')));
      expect(output, isNot(contains(session.playerUrl.path)));
      expect(output, isNot(contains('shared=format')));
      expect(output, isNot(contains('format-agent')));
    },
  );

  test('scoped cookies apply domain, expiry, secure and slash boundaries', () {
    final cookies = _format('$_origin/media/song.aac').cookies;
    final now = DateTime.utc(2026);
    final shared = cookies.firstWhere((cookie) => cookie.name == 'shared');
    final host = cookies.firstWhere((cookie) => cookie.name == 'host');
    final old = cookies.firstWhere((cookie) => cookie.name == 'old');
    expect(shared.matches(Uri.parse('$_cdn/media/part.aac'), now), isTrue);
    expect(
      shared.matches(Uri.parse('$_cdn/media-other/part.aac'), now),
      isFalse,
    );
    expect(
      shared.matches(Uri.parse('https://notexample.test/media/part.aac'), now),
      isFalse,
    );
    expect(
      shared.matches(
        Uri.parse('http://audio.example.test/media/part.aac'),
        now,
      ),
      isFalse,
    );
    expect(
      host.matches(Uri.parse('https://child.audio.example.test/media'), now),
      isFalse,
    );
    expect(old.matches(Uri.parse('$_origin/media/song.aac'), now), isFalse);
    expect(cookies.map((cookie) => cookie.name), ['shared', 'host', 'old']);
    expect(shared.toString(), isNot(contains('format')));
  });

  test(
    'only an explicitly expired primary media 403 marks the initial format forbidden',
    () async {
      respond = (request) async {
        request.response.statusCode = HttpStatus.forbidden;
        if (request.method == 'GET') {
          request.response.write('The signed URL has expired');
        }
      };
      final session = await start(_format('$_origin/media/song.aac'));
      final request = await player.headUrl(session.playerUrl);
      final head = await request.close();
      await head.drain<void>();
      expect(head.statusCode, HttpStatus.forbidden);
      expect(session.initialFormatForbidden, isFalse);
      final response = await get(session.playerUrl, range: 'bytes=0-');
      expect(response.statusCode, HttpStatus.forbidden);
      await response.drain<void>();
      expect(session.initialFormatForbidden, isTrue);
    },
  );

  for (final challenge in [
    'header',
    'body',
    'hls',
    'login',
    'unknown',
    'blank',
  ]) {
    test(
      '403 challenge or HLS denial is not classified as refreshable ($challenge)',
      () async {
        respond = (request) async {
          request.response.statusCode = HttpStatus.forbidden;
          if (challenge == 'header') {
            request.response.headers.set('cf-mitigated', 'challenge');
          } else if (challenge == 'body') {
            request.response.headers.contentType = ContentType.html;
            request.response.write(
              '<html>Sign in to confirm you are not a bot</html>',
            );
          } else if (challenge == 'login') {
            request.response.write('Access denied. Please log in.');
          } else if (challenge == 'unknown') {
            request.response.write('Unexpected denial');
          } else if (challenge == 'hls') {
            request.response.write('The signed URL has expired');
          }
        };
        final session = await start(
          _format('$_origin/media/song.aac', hls: challenge == 'hls'),
        );
        final response = await get(session.playerUrl, range: 'bytes=0-');
        await response.drain<void>();
        expect(response.statusCode, HttpStatus.forbidden);
        expect(session.initialFormatForbidden, isFalse);
        expect(session.upstreamAccessDenied, isTrue);
      },
    );
  }

  test(
    'bare rejection on an identified signed Google media endpoint permits one refresh',
    () async {
      respond = (request) async {
        request.response.statusCode = HttpStatus.forbidden;
      };
      final session = await start(
        _format(
          'https://rr1.googlevideo.com/videoplayback?expire=2000000000&sig=synthetic',
        ),
      );
      final response = await get(session.playerUrl);
      await response.drain<void>();
      expect(session.initialFormatForbidden, isTrue);
    },
  );

  test('closing a session cancels an in-flight upstream body', () async {
    final finish = Completer<void>();
    addTearDown(() {
      if (!finish.isCompleted) finish.complete();
    });
    respond = (request) async {
      request.response
        ..bufferOutput = false
        ..contentLength = 26
        ..write('first response bytes');
      await request.response.flush();
      await finish.future;
      request.response.write('finish');
    };
    final session = await start(_format('$_origin/media/song.aac'));
    final response = await get(session.playerUrl);
    final receivedPrefix = Completer<void>();
    final receivedEnd = Completer<void>();
    final subscription = response.listen(
      (_) {
        if (!receivedPrefix.isCompleted) receivedPrefix.complete();
      },
      onError: (Object _) => receivedEnd.complete(),
      onDone: () {
        if (!receivedEnd.isCompleted) receivedEnd.complete();
      },
    );
    addTearDown(subscription.cancel);
    await receivedPrefix.future;
    await session.close();
    finish.complete();
    await receivedEnd.future;
  });

  test('the default upstream transport rejects loopback targets', () async {
    final session = await PlaybackHttpSession.start(
      _format('https://127.0.0.1/audio.aac?sig=private'),
    );
    addTearDown(session.close);
    final response = await get(session.playerUrl);
    expect(response.statusCode, 502);
    expect(await utf8.decoder.bind(response).join(), isEmpty);
  });

  test(
    'the upstream socket uses TLS and verifies the DNS lookup hostname',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'tunehub-relay-tls-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final certificate = '${directory.path}/cert.pem';
      final key = '${directory.path}/key.pem';
      final ca = '${directory.path}/ca.pem';
      final caKey = '${directory.path}/ca-key.pem';
      final csr = '${directory.path}/server.csr';
      final extensions = '${directory.path}/extensions.cnf';
      // Separate the trust anchor from the server leaf and explicitly
      // declare TLS server usage for platform certificate verification.
      final caConfig = '${directory.path}/ca.cnf';
      await File(caConfig).writeAsString('''
[req]
distinguished_name = dn
prompt = no
x509_extensions = ca
[dn]
CN = TuneHub ephemeral test CA
[ca]
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
''');
      await File(extensions).writeAsString('''
[server]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = DNS:localhost
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
''');
      Future<void> openssl(List<String> args) async {
        final result = await Process.run('openssl', args);
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      await openssl([
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-sha256',
        '-days',
        '2',
        '-config',
        caConfig,
        '-out',
        ca,
        '-keyout',
        caKey,
      ]);
      await openssl([
        'req',
        '-new',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-sha256',
        '-subj',
        '/CN=localhost',
        '-out',
        csr,
        '-keyout',
        key,
      ]);
      await openssl([
        'x509',
        '-req',
        '-in',
        csr,
        '-CA',
        ca,
        '-CAkey',
        caKey,
        '-set_serial',
        '1',
        '-days',
        '2',
        '-sha256',
        '-extfile',
        extensions,
        '-extensions',
        'server',
        '-out',
        certificate,
      ]);
      await openssl([
        'verify',
        '-CAfile',
        ca,
        '-purpose',
        'sslserver',
        certificate,
      ]);
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChain(certificate)
          ..usePrivateKey(key),
      );
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        expect(request.headers.value('range'), 'bytes=0-3');
        request.response
          ..statusCode = HttpStatus.partialContent
          ..write('test');
        await request.response.close();
      });

      final address = (await InternetAddress.lookup(
        'localhost',
        type: InternetAddressType.IPv4,
      )).single;
      final trust = SecurityContext()..setTrustedCertificates(ca);
      final client = HttpClient()
        ..connectionFactory = (_, _, _) =>
            PlaybackHttpSession.connectUpstreamTls(
              address,
              server.port,
              context: trust,
            );
      addTearDown(() => client.close(force: true));
      final request = await client.getUrl(Uri.https('localhost', '/audio.m4a'));
      request.headers.set('range', 'bytes=0-3');
      final response = await request.close();
      expect(response.statusCode, HttpStatus.partialContent);
      expect(await utf8.decoder.bind(response).join(), 'test');

      // A matching hostname alone must not authorize an untrusted chain.
      final untrusted = await PlaybackHttpSession.connectUpstreamTls(
        address,
        server.port,
        context: SecurityContext(withTrustedRoots: false),
      );
      await expectLater(untrusted.socket, throwsA(isA<HandshakeException>()));

      // Same IP, same trusted certificate, but the certificate has no IP SAN.
      final wrongHostname = await PlaybackHttpSession.connectUpstreamTls(
        InternetAddress(address.address),
        server.port,
        context: trust,
      );
      await expectLater(
        wrongHostname.socket,
        throwsA(isA<HandshakeException>()),
      );
    },
  );

  test(
    'keeps the selected format context away from a different format origin',
    () {
      final media = ExtractedMedia.fromJson({
        'url': '$_origin/audio.aac',
        'http_headers': {'Referer': 'origin-bound'},
        'cookies': 'session=value; Domain=.example.test; Path=/; Secure',
        'formats': [
          {
            'url': '$_cdn/audio.aac',
            'http_headers': {'User-Agent': 'cdn'},
          },
        ],
      }, extractedAt: DateTime.utc(2026));
      expect(media.formats.single.httpHeaders, {'user-agent': 'cdn'});
      expect(media.formats.single.cookies, isEmpty);
    },
  );
}

/// Uses real HTTP requests and responses without DNS, TLS or external traffic.
/// The session still sees the fixture's original HTTPS URL and origin.
class _FixtureClient implements HttpClient {
  final HttpClient _client = HttpClient();
  final int port;
  final void Function(Uri, HttpHeaders) record;
  _FixtureClient(this.port, this.record);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final request = await _client.openUrl(
      method,
      Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: port,
        path: url.path,
        query: url.hasQuery ? url.query : null,
      ),
    );
    return _FixtureRequest(request, () => record(url, request.headers));
  }

  @override
  set findProxy(String Function(Uri)? value) => _client.findProxy = value;
  @override
  set connectionTimeout(Duration? value) => _client.connectionTimeout = value;
  @override
  set maxConnectionsPerHost(int? value) =>
      _client.maxConnectionsPerHost = value;
  @override
  void close({bool force = false}) => _client.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FixtureRequest implements HttpClientRequest {
  final HttpClientRequest _request;
  final void Function() _record;
  _FixtureRequest(this._request, this._record);

  @override
  HttpHeaders get headers => _request.headers;
  @override
  set followRedirects(bool follow) => _request.followRedirects = follow;
  @override
  Future<HttpClientResponse> close() {
    _record();
    return _request.close();
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) =>
      _request.abort(exception, stackTrace);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
