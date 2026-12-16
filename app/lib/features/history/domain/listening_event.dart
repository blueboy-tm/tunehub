import 'package:tunehub_core/tunehub_core.dart';

import '../../library/domain/library_entry.dart';

/// One qualified playback session, anchored to a page actually heard. No
/// extractor payload, signed media URL, account information or guessed alias.
class ListeningEvent {
  static const minimumMs = 10000;
  final String id;
  final LibraryReference reference;
  final String title;
  final List<String> artists;
  final DateTime startedAt;
  final DateTime lastPlayedAt;
  final int listenedMs;

  ListeningEvent({required this.id, required this.reference,
    required this.title, required List<String> artists,
    required DateTime startedAt, required DateTime lastPlayedAt,
    required this.listenedMs}) : artists = List.unmodifiable(artists),
      startedAt = startedAt.toUtc(), lastPlayedAt = lastPlayedAt.toUtc() {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id) ||
        reference.kind != MusicKind.track ||
        !const {'SC', 'YM', 'Y'}.contains(reference.provider) ||
        title.trim().isEmpty || listenedMs < minimumMs ||
        this.lastPlayedAt.isBefore(this.startedAt)) {
      throw const FormatException('Invalid listening event');
    }
  }

  /// Only the actual recorded reference is projected. A later identity proof
  /// may be used by the Library view, but history never asserts equivalence.
  MusicItem? project(Set<String> enabled) => enabled.contains(reference.provider)
      ? MusicItem(kind: MusicKind.track, name: title, artists: artists,
          links: {reference.provider: reference.url}) : null;

  Json toJson() => {
    'id': id, 'reference': reference.toJson(), 'title': title,
    'artists': artists, 'started_at': startedAt.toIso8601String(),
    'last_played_at': lastPlayedAt.toIso8601String(), 'listened_ms': listenedMs,
  };

  factory ListeningEvent.fromJson(Json json) => ListeningEvent(
    id: json['id'] as String,
    reference: LibraryReference.fromJson(Json.from(json['reference'] as Map)),
    title: json['title'] as String, artists: List<String>.from(json['artists'] as List),
    startedAt: DateTime.parse(json['started_at'] as String),
    lastPlayedAt: DateTime.parse(json['last_played_at'] as String),
    listenedMs: json['listened_ms'] as int,
  );
}

class ListeningHistory {
  static const schemaVersion = 1;
  static const maxEvents = 1000;
  static const retention = Duration(days: 90);
  final List<ListeningEvent> events;

  ListeningHistory(List<ListeningEvent> events) : events = List.unmodifiable(events) {
    if (events.map((e) => e.id).toSet().length != events.length) {
      throw const FormatException('Duplicate listening event');
    }
  }

  ListeningHistory retained(DateTime now) {
    final kept = events.where((e) => !e.lastPlayedAt.isBefore(now.subtract(retention))).toList()
      ..sort((a, b) {
        final order = b.lastPlayedAt.compareTo(a.lastPlayedAt);
        return order == 0 ? a.id.compareTo(b.id) : order;
      });
    return ListeningHistory(kept.take(maxEvents).toList());
  }

  /// Exact reference only; callers can supply independently verified aliases.
  DateTime? lastPlayed(Set<String> referenceKeys) => events
      .where((e) => referenceKeys.contains(e.reference.key))
      .map((e) => e.lastPlayedAt).fold<DateTime?>(null,
          (latest, next) => latest == null || next.isAfter(latest) ? next : latest);

  int playCount(Set<String> referenceKeys) => events
      .where((e) => referenceKeys.contains(e.reference.key)).length;

  Json toJson() => {'schema': schemaVersion,
      'events': events.map((e) => e.toJson()).toList()};

  factory ListeningHistory.fromJson(Json json) {
    if (json['schema'] != schemaVersion) {
      throw const FormatException('Unsupported listening history schema');
    }
    return ListeningHistory((json['events'] as List).map((e) =>
        ListeningEvent.fromJson(Json.from(e as Map))).toList());
  }
}
