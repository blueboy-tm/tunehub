import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tunehub_core/identity_file_store.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'tunehub_app.dart';
import '../features/offline_media/data/offline_media_store.dart';
import '../features/library/data/file_library_repository.dart';
import '../features/library/data/file_playlist_repository.dart';
import '../features/history/data/file_listening_history_repository.dart';
import '../features/library/application/library_identity_bridge.dart';
import '../features/playback/application/background_playback.dart';
import '../features/artwork/application/artwork_access.dart';
import '../core/diagnostics/debug_diagnostics.dart';

Future<void> bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();
  final directory = await getApplicationSupportDirectory();
  late final Discovery discovery;
  final library = FileLibraryRepository(
    File('${directory.path}/personal-library.json'),
    identityFor: (reference) => libraryIdentityFromVerifiedRow(
      discovery.verifiedIdentityRow(reference.kind, reference.provider, reference.url),
    ),
  );
  final playlists = FilePlaylistRepository(
    File('${directory.path}/personal-playlists.json'),
    identityFor: (reference) => libraryIdentityFromVerifiedRow(
      discovery.verifiedIdentityRow(reference.kind, reference.provider, reference.url),
    ),
  );
  final listeningHistory = FileListeningHistoryRepository(
    File('${directory.path}/listening-history.json'),
  );
  void observeLibraryWrite(Future<void> operation) {
    unawaited(operation.catchError((Object error, StackTrace stack) {
      debugDiagnosticError('library.identity', error, stack,
          category: 'library_storage_error');
    }));
  }
  discovery = Discovery(
    LocalRepository.file('${directory.path}/library.json'),
    FileIdentityCacheStore('${directory.path}/identity.json'),
    [
      YouTubeMusicProvider(),
      YouTubeProvider(),
      SpotifyProvider(),
      SoundCloudProvider(),
    ],
    onVerifiedIdentity: (row) {
      final identity = libraryIdentityFromVerifiedRow(row);
      if (identity != null) {
        observeLibraryWrite(library.reconcileIdentity(identity));
        observeLibraryWrite(playlists.reconcileIdentity(identity));
      }
    },
    onIdentityContradiction: (kind, valid, rejected) {
      observeLibraryWrite(library.invalidateIdentity(kind, valid, rejected));
      observeLibraryWrite(playlists.invalidateIdentity(kind, valid, rejected));
    },
    saveReport: (json) async {
      final reports = Directory('${directory.path}/diagnostics');
      await reports.create(recursive: true);
      final file = File(
        '${reports.path}/discovery-${DateTime.now().millisecondsSinceEpoch}.json',
      );
      await file.writeAsString(json, flush: true);
      return file.path;
    },
  );
  await discovery.restore();
  BackgroundPlayback? background;
  if (Platform.isAndroid || Platform.isIOS) {
    try {
      background = await BackgroundPlayback.initialize(
        artwork: ArtworkAccess.forSession(discovery),
      );
    } catch (error, stack) {
      // A system media-session failure must not prevent foreground playback.
      if (Platform.isAndroid) {
        debugPrint('[TuneHubMedia] initialization_failed ${androidMediaFailureKind(error)}');
      }
      debugDiagnosticError(
        'playback.background_init', error, stack,
        category: 'player_initialization_error',
      );
    }
  }
  runApp(MusicApp(
    discovery: discovery,
    offlineMediaStore: OfflineMediaStore(Directory('${directory.path}/offline-media')),
    backgroundPlayback: background,
    libraryRepository: library,
    playlistRepository: playlists,
    listeningHistoryRepository: listeningHistory,
  ));
}
