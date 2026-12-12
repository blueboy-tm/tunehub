import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:url_launcher/url_launcher.dart';

import '../application/discovery.dart';
import 'dart:convert';
import '../../../core/storage/local_repository.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/features/search/application/search_controller.dart';

part '../../cache/presentation/cache_screens.dart';
part '../../artwork/presentation/artwork_view.dart';

part '../../search/presentation/search_page.dart';
part '../../../shared/widgets/music_tiles.dart';
part 'detail_page.dart';
part '../../settings/presentation/settings_page.dart';
part '../../diagnostics/presentation/diagnostics_page.dart';
part '../../history/presentation/recently_viewed_page.dart';

void showDetail(BuildContext context, Discovery discovery, MusicItem item) {
  final entry = discovery.open(item);
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => DetailScreen(discovery: discovery, entry: entry),
    ),
  );
}
