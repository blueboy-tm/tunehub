import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import 'bundled_runtime.dart';
import 'runtime_inventory.dart';

const _channel = 'desktop-stable';
const _protocol = 'desktop-cli-v1';
typedef DesktopRuntimeArchive = ({int bytes, String sha256});
final _digest = RegExp(r'^[a-f0-9]{64}$');
const _manifestSchemas = {
  'linux-x64': 1,
  'linux-arm64': 1,
  'windows-x64': 2,
  'windows-arm64': 2,
  'macos-x64': 2,
  'macos-arm64': 2,
  'macos-universal': 2,
};

/// Application-owned trust policy. The build configuration and explicit
/// constructor are for composition and tests, never for update feeds.
class DesktopRuntimeTrust {
  DesktopRuntimeTrust({
    Iterable<String> publicKeys = const [],
    Iterable<String> revokedKeys = const [],
    Iterable<String> revokedDigests = const [],
    this.minimumSequence = 1,
  }) : _keys = Map.unmodifiable(_parseKeys(publicKeys)),
       _revokedKeys = Set.unmodifiable(revokedKeys),
       _revokedDigests = Set.unmodifiable(revokedDigests) {
    if (minimumSequence < 1 ||
        minimumSequence > maxSequence ||
        !_revokedKeys.every(_isDigest) ||
        !_revokedDigests.every(_isDigest)) {
      throw const RuntimeException('runtime_trust_invalid');
    }
  }

  factory DesktopRuntimeTrust.fromBuild() {
    List<String> entries(String setting) =>
        setting.isEmpty ? const [] : setting.split(',');
    final minimumSequence = int.tryParse(
      const String.fromEnvironment(
        'TUNEHUB_DESKTOP_ENGINE_MIN_SEQUENCE',
        defaultValue: '1',
      ),
    );
    if (minimumSequence == null) {
      throw const RuntimeException('runtime_trust_invalid');
    }
    return DesktopRuntimeTrust(
      publicKeys: entries(
        const String.fromEnvironment('TUNEHUB_DESKTOP_ENGINE_KEYS'),
      ),
      revokedKeys: entries(
        const String.fromEnvironment('TUNEHUB_DESKTOP_ENGINE_REVOKED_KEYS'),
      ),
      revokedDigests: entries(
        const String.fromEnvironment('TUNEHUB_DESKTOP_ENGINE_REVOKED_DIGESTS'),
      ),
      minimumSequence: minimumSequence,
    );
  }

  static const maxApprovalBytes = 4096;
  static const signatureBytes = 64;
  static const maxSequence = 9007199254740991;
  static const maxArchiveBytes =
      BundledRuntime.maxManagedBytes + 8 * 1024 * 1024;
  final int minimumSequence;
  final Map<String, SimplePublicKey> _keys;
  final Set<String> _revokedKeys;
  final Set<String> _revokedDigests;

  static bool _isDigest(Object? value) =>
      value is String && value.length == 64 && _digest.hasMatch(value);

  static Map<String, SimplePublicKey> _parseKeys(Iterable<String> configured) {
    final keys = <String, SimplePublicKey>{};
    try {
      for (final encoded in configured) {
        final raw = base64Decode(encoded);
        if (raw.length != 32 || base64Encode(raw) != encoded) {
          throw const FormatException();
        }
        final id = crypto.sha256.convert(raw).toString();
        keys[id] = SimplePublicKey(raw, type: KeyPairType.ed25519);
      }
      return keys;
    } on FormatException {
      throw const RuntimeException('runtime_trust_invalid');
    }
  }

  bool isDigestRevoked(String digest) => _revokedDigests.contains(digest);
  bool get canVerify => _keys.keys.any((key) => !_revokedKeys.contains(key));

  /// Authenticate a detached approval and validate its desktop contract.
  /// Installation also checks stored sequence, version and full payload.
  Future<SignedDesktopRuntimeApproval> verify(
    List<int> approvalBytes,
    List<int> signature, {
    required String hostTarget,
  }) async {
    const invalid = RuntimeException('runtime_approval_invalid');
    const untrusted = RuntimeException('runtime_approval_untrusted');
    if (approvalBytes.isEmpty ||
        approvalBytes.length > maxApprovalBytes ||
        approvalBytes.first != 0x7b ||
        signature.length != signatureBytes ||
        approvalBytes.any((byte) => byte < 0 || byte > 255) ||
        signature.any((byte) => byte < 0 || byte > 255)) {
      throw invalid;
    }
    // Own these bytes across asynchronous verification and staging.
    final raw = List<int>.unmodifiable(approvalBytes);
    final detached = List<int>.unmodifiable(signature);
    final String source;
    final Object? parsed;
    try {
      source = utf8.decode(raw);
      parsed = jsonDecode(source);
    } on FormatException {
      throw invalid;
    }
    final decoded = parsed;
    if (decoded is! Map<String, dynamic>) throw invalid;
    final schema = decoded['schema'];
    final fields = [
      if (schema == 2) ...['archive_bytes', 'archive_sha256'],
      'channel',
      'deno_version',
      'ejs_version',
      'key_id',
      'kind',
      'manifest_schema',
      'manifest_sha256',
      'runtime_protocol',
      'schema',
      'sequence',
      'target',
      'yt_dlp_version',
    ];
    final keyId = decoded['key_id'];
    final digest = decoded['manifest_sha256'];
    final sequence = decoded['sequence'];
    final target = decoded['target'];
    final manifestSchema = decoded['manifest_schema'];
    final ytDlp = decoded['yt_dlp_version'];
    final deno = decoded['deno_version'];
    final ejs = decoded['ejs_version'];
    if (decoded.length != fields.length ||
        fields.any((field) => !decoded.containsKey(field)) ||
        decoded['kind'] != 'tunehub.desktop-runtime-approval' ||
        decoded['channel'] != _channel ||
        decoded['runtime_protocol'] is! String ||
        schema is! int ||
        (schema != 1 && schema != 2) ||
        !_isDigest(keyId) ||
        digest is! String ||
        !_isDigest(digest) ||
        sequence is! int ||
        sequence < 1 ||
        sequence > maxSequence ||
        target is! String ||
        manifestSchema is! int ||
        !isRuntimeVersion(ytDlp) ||
        !isRuntimeVersion(deno) ||
        !isRuntimeVersion(ejs)) {
      throw invalid;
    }
    DesktopRuntimeArchive? archive;
    if (schema == 2) {
      final bytes = decoded['archive_bytes'];
      final sha256 = decoded['archive_sha256'];
      if (bytes is! int ||
          bytes < 2048 ||
          bytes > maxArchiveBytes ||
          bytes % 512 != 0 ||
          sha256 is! String ||
          !_isDigest(sha256)) {
        throw invalid;
      }
      archive = (bytes: bytes, sha256: sha256);
    }
    if (source !=
        '${jsonEncode({for (final field in fields) field: decoded[field]})}\n') {
      throw invalid;
    }
    final key = _keys[keyId];
    if (key == null ||
        _revokedKeys.contains(keyId) ||
        isDigestRevoked(digest) ||
        (archive != null && isDigestRevoked(archive.sha256)) ||
        isDigestRevoked(crypto.sha256.convert(raw).toString())) {
      throw untrusted;
    }
    if (!await Ed25519().verify(
      raw,
      signature: Signature(detached, publicKey: key),
    )) {
      throw untrusted;
    }
    final compatibleTarget =
        _manifestSchemas.containsKey(hostTarget) &&
        (target == hostTarget ||
            (target == 'macos-universal' && hostTarget.startsWith('macos-')));
    if (!compatibleTarget ||
        manifestSchema != _manifestSchemas[target] ||
        decoded['runtime_protocol'] != _protocol) {
      throw const RuntimeException('runtime_incompatible');
    }
    if (sequence < minimumSequence) {
      throw const RuntimeException('runtime_release_obsolete');
    }
    return SignedDesktopRuntimeApproval._(
      target: target,
      manifestDigest: digest,
      sequence: sequence,
      versions: (
        ytDlp: ytDlp as String,
        deno: deno as String,
        ejs: ejs as String,
        python: null,
        quickJs: null,
      ),
      bytes: raw,
      signature: detached,
      archive: archive,
    );
  }
}

class SignedDesktopRuntimeApproval {
  const SignedDesktopRuntimeApproval._({
    required this.target,
    required this.manifestDigest,
    required this.sequence,
    required this.versions,
    required this.bytes,
    required this.signature,
    required this.archive,
  });

  final String target;
  final String manifestDigest;
  final int sequence;
  final RuntimeVersions versions;
  final List<int> bytes;
  final List<int> signature;
  final DesktopRuntimeArchive? archive;
}
