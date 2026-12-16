import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../settings/application/provider_policy_controller.dart';

const _publicHosts = {
  'YM': 'music.youtube.com',
  'Y': 'www.youtube.com',
  'SC': 'soundcloud.com',
  'Spotify': 'open.spotify.com',
};

/// A missing interface is conclusive. With an interface, two failed rounds
/// across enabled public provider hosts are required before offline navigation.
/// Any authenticated HTTPS response proves reachability, regardless of status.
final offlineNavigationProvider = StreamProvider<bool>((ref) {
  final policy = ref.watch(providerPolicyControllerProvider);
  final hosts = {
    for (final provider in policy.priority)
      if (policy.enabled.contains(provider) && _publicHosts[provider] != null)
        _publicHosts[provider]!,
  };
  var checking = false;
  var disposed = false;
  var misses = 0;
  bool? previous;
  HttpClient? probe;
  final changes = StreamController<bool>();

  void publish(bool offline) {
    if (!disposed && previous != offline) {
      previous = offline;
      changes.add(offline);
    }
  }

  Future<bool> reachable(String host) async {
    final client = probe = HttpClient()
      ..connectionTimeout = const Duration(seconds: 2);
    try {
      await (() async {
        final request = await client.headUrl(Uri.https(host));
        request.followRedirects = false;
        await request.close();
      })().timeout(const Duration(seconds: 3));
      return true;
    } on SocketException {
      return false;
    } on TimeoutException {
      return false;
    } on HttpException {
      return false;
    } on TlsException {
      return false;
    } finally {
      client.close(force: true);
      if (identical(probe, client)) probe = null;
    }
  }

  Future<void> check() async {
    if (disposed || checking) return;
    checking = true;
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false, includeLinkLocal: false,
      );
      if (disposed) return;
      if (!interfaces.any((interface) => interface.addresses.isNotEmpty)) {
        publish(true);
        return;
      }
      if (hosts.isEmpty) {
        publish(false);
        return;
      }
      for (final host in hosts) {
        if (disposed) return;
        if (await reachable(host)) {
          misses = 0;
          publish(false);
          return;
        }
      }
      if (++misses >= 2) publish(true);
    } on SocketException {
      // Unknown is not evidence that the device is offline.
    } on UnsupportedError {
      // Keep normal navigation on targets without interface enumeration.
    } finally {
      checking = false;
    }
  }

  final timer = Timer.periodic(const Duration(seconds: 12), (_) => unawaited(check()));
  ref.onDispose(() {
    disposed = true;
    timer.cancel();
    probe?.close(force: true);
    unawaited(changes.close());
  });
  unawaited(check());
  return changes.stream;
});
