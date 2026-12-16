import 'package:flutter/material.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

/// Central icon vocabulary; constants preserve release icon tree shaking.
abstract final class AppIcons {
  static const IconData priorityUp = Icons.keyboard_arrow_up;
  static const IconData priorityDown = Icons.keyboard_arrow_down;
  static const IconData dragHandle = Icons.drag_handle;
  static const IconData fullscreen = Icons.fullscreen;
  static const IconData fullscreenExit = Icons.fullscreen_exit;
  static const IconData imageBroken = PhosphorIconsRegular.imageBroken;
  static const IconData caretLeft = PhosphorIconsRegular.caretLeft;
  static const IconData caretRight = PhosphorIconsRegular.caretRight;
  static const IconData downloadSimple = PhosphorIconsRegular.downloadSimple;
  static const IconData copy = PhosphorIconsRegular.copy;
  static const IconData arrowClockwise = PhosphorIconsRegular.arrowClockwise;
  static const IconData checkCircle = PhosphorIconsRegular.checkCircle;
  static const IconData info = PhosphorIconsRegular.info;
  static const IconData play = PhosphorIconsFill.play;
  static const IconData arrowSquareOut = PhosphorIconsRegular.arrowSquareOut;
  static const IconData warning = PhosphorIconsRegular.warning;
  static const IconData arrowCounterClockwise = PhosphorIconsRegular.arrowCounterClockwise;
  static const IconData hourglassHigh = PhosphorIconsRegular.hourglassHigh;
  static const IconData arrowsClockwise = PhosphorIconsRegular.arrowsClockwise;
  static const IconData clock = PhosphorIconsRegular.clock;
  static const IconData sealCheck = PhosphorIconsRegular.sealCheck;
  static const IconData shield = PhosphorIconsRegular.shield;
  static const IconData arrowsOutSimple = PhosphorIconsRegular.arrowsOutSimple;
  static const IconData headphones = PhosphorIconsRegular.headphones;
  static const IconData videoCamera = PhosphorIconsRegular.videoCamera;
  static const IconData pause = PhosphorIconsFill.pause;
  static const IconData stop = PhosphorIconsFill.stop;
  static const IconData history = PhosphorIconsRegular.clockCounterClockwise;
  static const IconData search = PhosphorIconsRegular.magnifyingGlass;
  static const IconData x = PhosphorIconsRegular.x;
  static const IconData database = PhosphorIconsRegular.database;
  static const IconData bookmark = PhosphorIconsRegular.bookmark;
  static const IconData bookmarkActive = Icons.bookmark;
  static const IconData favorite = Icons.favorite_border;
  static const IconData favoriteActive = Icons.favorite;
  static const IconData followArtist = Icons.person_add_alt_1_outlined;
  static const IconData unfollowArtist = Icons.person_remove_outlined;
  static const IconData heartbeat = PhosphorIconsRegular.heartbeat;
  static const IconData settings = PhosphorIconsRegular.gearSix;
  static const IconData musicNote = PhosphorIconsRegular.musicNote;
  static const IconData user = PhosphorIconsRegular.user;
  static const IconData disc = PhosphorIconsRegular.disc;
  static const IconData dotsThree = PhosphorIconsRegular.dotsThree;
  static const IconData minusCircle = PhosphorIconsRegular.minusCircle;
  static const IconData sortAscending = PhosphorIconsRegular.sortAscending;
  static const IconData searchActive = PhosphorIconsFill.magnifyingGlass;
  static const IconData historyActive = PhosphorIconsFill.clockCounterClockwise;
  static const IconData settingsActive = PhosphorIconsFill.gearSix;
  static IconData forward(BuildContext context) =>
      Directionality.of(context) == TextDirection.rtl ? caretLeft : caretRight;
}
