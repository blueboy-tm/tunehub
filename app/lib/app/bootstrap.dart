import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tunehub_core/identity_file_store.dart';
import 'package:tunehub_core/tunehub_core.dart';

import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'tunehub_app.dart';

Future<void> bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();
  final directory = await getApplicationSupportDirectory();
  final discovery = Discovery(
    LocalRepository.file('${directory.path}/library.json'),
    FileIdentityCacheStore('${directory.path}/identity.json'),
    [
      YouTubeMusicProvider(),
      YouTubeProvider(),
      SpotifyProvider(),
      SoundCloudProvider(),
    ],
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
  runApp(MusicApp(discovery: discovery));
}
