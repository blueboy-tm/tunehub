import 'dart:convert';
import 'dart:typed_data';

import 'package:tunehub_core/tunehub_core.dart';

import 'library_entry.dart';

/// Each occurrence has its own stable slot ID and independent save intent.
/// A playlist may intentionally contain the same recording more than once.
class PlaylistTrack {
  final LibrarySnapshot recording;

  PlaylistTrack(this.recording) {
    if (recording.savedEntries.length != 1 ||
        recording.savedEntries.single.reference.kind != MusicKind.track) {
      throw const FormatException('Invalid playlist track');
    }
  }

  LibraryEntry get entry => recording.entries.single;
  int get id => entry.id;

  PlaylistTrack reconcile(LibraryIdentity proof) =>
      PlaylistTrack(recording.reconcile(proof));

  PlaylistTrack invalidate(MusicKind kind, Set<String> valid,
      Set<String> contradicted) =>
      PlaylistTrack(recording.invalidate(kind, valid, contradicted));

  Json toJson() => recording.toJson();
  factory PlaylistTrack.fromJson(Json json) =>
      PlaylistTrack(LibrarySnapshot.fromJson(json));
}

/// A small normalized PNG is kept inside the independent atomic document.
/// Never retain the original external path, filename or EXIF metadata.
class PersonalPlaylist {
  static const maxCoverBytes = 2 * 1024 * 1024;
  final int id;
  final String name;
  final DateTime createdAt;
  final List<PlaylistTrack> tracks;
  final String? cover;

  PersonalPlaylist({required this.id, required String name,
      required DateTime createdAt, List<PlaylistTrack> tracks = const [],
      this.cover}) : name = normalizeName(name), createdAt = createdAt.toUtc(),
      tracks = List.unmodifiable(tracks) {
    if (id <= 0 || tracks.map((t) => t.id).toSet().length != tracks.length) {
      throw const FormatException('Invalid playlist');
    }
    if (cover != null) {
      if (cover!.length > ((maxCoverBytes + 2) ~/ 3) * 4) {
        throw const FormatException('Playlist cover too large');
      }
      validatePng(base64Decode(cover!));
    }
  }

  static String normalizeName(String input) {
    final name = input.trim();
    if (name.isEmpty || name.runes.length > 100) {
      throw const FormatException('Invalid playlist name');
    }
    return name;
  }

  /// The importer produces a bounded PNG. Validate again at the store boundary.
  static void validatePng(Uint8List bytes) {
    const signature = [137, 80, 78, 71, 13, 10, 26, 10];
    if (bytes.length < 33 || bytes.length > maxCoverBytes ||
        !List.generate(8, (i) => bytes[i] == signature[i]).every((v) => v) ||
        String.fromCharCodes(bytes.sublist(12, 16)) != 'IHDR') {
      throw const FormatException('Invalid playlist cover');
    }
    final header = ByteData.sublistView(bytes);
    final width = header.getUint32(16), height = header.getUint32(20);
    if (width < 1 || height < 1 || width > 512 || height > 512) {
      throw const FormatException('Invalid playlist cover dimensions');
    }
  }

  Uint8List? get coverBytes => cover == null ? null : base64Decode(cover!);

  PersonalPlaylist copy({String? name, List<PlaylistTrack>? tracks,
      String? cover, bool removeCover = false}) => PersonalPlaylist(
    id: id, name: name ?? this.name, createdAt: createdAt,
    tracks: tracks ?? this.tracks, cover: removeCover ? null : cover ?? this.cover,
  );

  Json toJson() => {
    'id': id, 'name': name, 'created_at': createdAt.toIso8601String(),
    'tracks': tracks.map((t) => t.toJson()).toList(),
    if (cover != null) 'cover_png': cover,
  };

  static String? _readCover(Object? value) {
    if (value is! String || value.length > ((maxCoverBytes + 2) ~/ 3) * 4) return null;
    try {
      validatePng(base64Decode(value));
      return value;
    } on FormatException {
      return null;
    }
  }

  factory PersonalPlaylist.fromJson(Json json) => PersonalPlaylist(
    id: json['id'] as int, name: json['name'] as String,
    createdAt: DateTime.parse(json['created_at'] as String),
    tracks: (json['tracks'] as List).map((t) =>
        PlaylistTrack.fromJson(Json.from(t as Map))).toList(),
    cover: _readCover(json['cover_png']),
  );
}

class PlaylistSnapshot {
  final int nextId;
  final List<PersonalPlaylist> playlists;

  PlaylistSnapshot({this.nextId = 1, List<PersonalPlaylist> playlists = const []})
      : playlists = List.unmodifiable(playlists) {
    final ids = [for (final p in playlists) ...[p.id, ...p.tracks.map((t) => t.id)]];
    if (nextId <= 0 || ids.any((id) => id <= 0 || id >= nextId) ||
        ids.toSet().length != ids.length) {
      throw const FormatException('Invalid playlists snapshot');
    }
  }

  PersonalPlaylist? find(int id) => playlists.where((p) => p.id == id).firstOrNull;

  Json toJson() => {'schema': 1, 'next_id': nextId,
    'playlists': playlists.map((p) => p.toJson()).toList()};

  factory PlaylistSnapshot.fromJson(Json json) {
    if (json['schema'] != 1) throw const FormatException('Unknown playlists schema');
    return PlaylistSnapshot(nextId: json['next_id'] as int,
      playlists: (json['playlists'] as List).map((p) =>
          PersonalPlaylist.fromJson(Json.from(p as Map))).toList());
  }
}
