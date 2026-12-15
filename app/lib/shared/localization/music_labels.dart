import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_core/tunehub_core.dart';

String kindName(BuildContext context, MusicKind kind) => switch (kind) {
  MusicKind.artist => AppLocalizations.of(context)!.artists,
  MusicKind.album => AppLocalizations.of(context)!.releases,
  MusicKind.track => AppLocalizations.of(context)!.tracks,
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
  ReleaseType.album => AppLocalizations.of(context)!.albums,
  ReleaseType.ep => AppLocalizations.of(context)!.eps,
  ReleaseType.single => AppLocalizations.of(context)!.singles,
  ReleaseType.compilation => AppLocalizations.of(context)!.compilations,
  ReleaseType.playlist => AppLocalizations.of(context)!.playlists,
  ReleaseType.track => kindName(context, MusicKind.track),
  ReleaseType.unknown => AppLocalizations.of(context)!.unclassifiedReleases,
};

IconData kindIcon(MusicKind kind) => switch (kind) {
  MusicKind.artist => AppIcons.user,
  MusicKind.album => AppIcons.disc,
  MusicKind.track => AppIcons.musicNote,
};
