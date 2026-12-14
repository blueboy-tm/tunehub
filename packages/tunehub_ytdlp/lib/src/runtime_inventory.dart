import 'dart:convert';

import 'bundled_runtime.dart';

typedef RuntimeVersions =
    ({
      String ytDlp,
      String? python,
      String? deno,
      String? quickJs,
      String? ejs,
    });

enum RuntimeIntegrity { verified, appPackaged, recovered, unavailable }

enum UpdateStrategy { reviewedDesktopBundle, signedApplication }

enum UpdateCompatibility {
  unknown,
  current,
  reviewRequired,
  approved,
  appUpdateRequired,
}

class RuntimeInventory {
  const RuntimeInventory({
    required this.platform,
    required this.architecture,
    required this.bundled,
    required this.active,
    required this.integrity,
    required this.strategy,
    this.applicationBuild,
    this.javetVersion,
    this.jscAdapterVersion,
  });

  final String platform;
  final String architecture;
  final RuntimeVersions bundled;
  final RuntimeVersions? active;
  final RuntimeIntegrity integrity;
  final UpdateStrategy strategy;
  final String? applicationBuild;
  final String? javetVersion;
  final String? jscAdapterVersion;
}

final _version = RegExp(r'^\d{1,4}\.\d{1,3}\.\d{1,3}(?:\.\d{1,3})?$');
final _digest = RegExp(r'^[a-f0-9]{64}$');

bool isRuntimeVersion(Object? value) =>
    value is String && value.length <= 18 && _version.hasMatch(value);

int compareRuntimeVersions(String a, String b) {
  List<int> parts(String version) =>
      (version.split('.').map(int.parse).toList()..add(0)).take(4).toList();

  final left = parts(a);
  final right = parts(b);
  for (var i = 0; i < 4; i++) {
    final comparison = left[i].compareTo(right[i]);
    if (comparison != 0) return comparison;
  }
  return 0;
}

class ApprovedRuntime {
  const ApprovedRuntime._(this.target, this.manifestDigest, this.versions);

  final String target;
  final String manifestDigest;
  final RuntimeVersions versions;
}

/// Read from the application bundle. Remote release data must never extend
/// this allowlist of exact, integration-tested component combinations.
class RuntimeCatalog {
  RuntimeCatalog._(this.desktop, this.mobile, this.androidJavetVersion,
      this.iosJscAdapterVersion, this.approved);

  final RuntimeVersions desktop;
  final RuntimeVersions mobile;
  final String? androidJavetVersion;
  final String iosJscAdapterVersion;

  RuntimeVersions get android => (
    ytDlp: mobile.ytDlp,
    python: mobile.python,
    deno: null,
    quickJs: null,
    ejs: mobile.ejs,
  );
  final Map<String, ApprovedRuntime> approved;

  factory RuntimeCatalog.parse(String source) {
    try {
      if (source.length > 128 * 1024) throw const FormatException();
      final data = jsonDecode(source);
      if (data is! Map<String, dynamic> || data['schema'] != 1) {
        throw const FormatException();
      }
      final targets = data['targets'];
      final mobile = data['mobile'];
      final approvals = data['desktop_updates'];
      if (targets is! Map<String, dynamic> ||
          mobile is! Map<String, dynamic> ||
          approvals is! List ||
          approvals.length > 64) {
        throw const FormatException();
      }
      String version(Object? value) {
        if (!isRuntimeVersion(value)) throw const FormatException();
        return value as String;
      }

      final desktop = (
        ytDlp: version(data['yt_dlp_version']),
        python: null,
        quickJs: null,
        deno: version(data['deno_version']),
        ejs: version(data['ejs_version']),
      );
      final trusted = <String, ApprovedRuntime>{};
      for (final entry in approvals) {
        if (entry is! Map<String, dynamic>) throw const FormatException();
        final target = entry['target'];
        final digest = entry['manifest_sha256'];
        if (target is! String ||
            !targets.containsKey(target) ||
            digest is! String ||
            !_digest.hasMatch(digest) ||
            trusted.containsKey(digest)) {
          throw const FormatException();
        }
        final versions = (
          ytDlp: version(entry['yt_dlp_version']),
          python: null,
          quickJs: null,
          deno: version(entry['deno_version']),
          ejs: version(entry['ejs_version']),
        );
        if (compareRuntimeVersions(versions.ytDlp, desktop.ytDlp) <= 0) {
          throw const FormatException();
        }
        trusted[digest] = ApprovedRuntime._(target, digest, versions);
      }
      return RuntimeCatalog._(desktop, (
        ytDlp: desktop.ytDlp,
        python: version(mobile['python_version']),
        quickJs: null,
        deno: null,
        ejs: desktop.ejs,
      ), mobile['android_javet_version'] == null
          ? null : version(mobile['android_javet_version']),
          version(mobile['ios_jsc_adapter_version']), Map.unmodifiable(trusted));
    } on FormatException {
      throw const RuntimeException('runtime_catalog_invalid');
    }
  }
}

extension RuntimeComponents on BundledRuntime {
  RuntimeVersions get versions => (
    ytDlp: ytDlpVersion,
    python: null,
    deno: denoVersion,
    quickJs: null,
    ejs: ejsVersion,
  );
}
