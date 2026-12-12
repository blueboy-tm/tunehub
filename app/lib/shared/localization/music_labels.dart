import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';

String tr(BuildContext context, String english, String persian) =>
    Localizations.localeOf(context).languageCode == 'fa' ? persian : english;

String kindName(BuildContext context, MusicKind kind) => switch (kind) {
  MusicKind.artist => tr(context, 'Artists', 'هنرمندان'),
  MusicKind.album => tr(context, 'Releases', 'آثار منتشرشده'),
  MusicKind.track => tr(context, 'Tracks', 'قطعه‌ها'),
};

const releaseSections = [
  ReleaseType.album,
  ReleaseType.ep,
  ReleaseType.single,
  ReleaseType.compilation,
  ReleaseType.playlist,
  ReleaseType.unknown,
];

String releaseName(BuildContext context, ReleaseType type) => switch (type) {
  ReleaseType.album => tr(context, 'Albums', 'آلبوم‌ها'),
  ReleaseType.ep => tr(context, 'EPs', 'آلبوم‌های کوتاه'),
  ReleaseType.single => tr(context, 'Singles', 'تک‌آهنگ‌ها'),
  ReleaseType.compilation => tr(context, 'Compilations', 'مجموعه‌ها'),
  ReleaseType.playlist => tr(context, 'Playlists', 'فهرست‌ها'),
  ReleaseType.track => kindName(context, MusicKind.track),
  ReleaseType.unknown => tr(
    context,
    'Unclassified releases',
    'آثار دسته‌بندی‌نشده',
  ),
};

IconData kindIcon(MusicKind kind) => switch (kind) {
  MusicKind.artist => Icons.person_outline,
  MusicKind.album => Icons.album_outlined,
  MusicKind.track => Icons.music_note_outlined,
};
