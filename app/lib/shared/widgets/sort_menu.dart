import 'package:flutter/material.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/domain/catalog_sort.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';

String sortLabel(AppLocalizations l, MusicSort sort, {String? defaultLabel}) =>
    switch (sort) {
      MusicSort.original => defaultLabel ?? l.sortDefault,
      MusicSort.titleAsc => l.sortTitleAsc,
      MusicSort.titleDesc => l.sortTitleDesc,
      MusicSort.artistAsc => l.sortArtistAsc,
      MusicSort.artistDesc => l.sortArtistDesc,
      MusicSort.dateAsc => l.sortOldest,
      MusicSort.dateDesc => l.sortNewest,
      MusicSort.durationAsc => l.sortShortest,
      MusicSort.durationDesc => l.sortLongest,
      MusicSort.albumAsc => l.sortAlbumAsc,
      MusicSort.albumDesc => l.sortAlbumDesc,
      MusicSort.countAsc => l.sortFewestTracks,
      MusicSort.countDesc => l.sortMostTracks,
    };

class SortMenu extends StatelessWidget {
  const SortMenu({super.key, required this.options, required this.selected,
    required this.onSelected, this.defaultLabel});
  final List<MusicSort> options;
  final MusicSort selected;
  final ValueChanged<MusicSort> onSelected;
  final String? defaultLabel;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final label = l.sortBy(sortLabel(l, selected, defaultLabel: defaultLabel));
    return PopupMenuButton<MusicSort>(
      enabled: options.length > 1,
      tooltip: label,
      initialValue: selected,
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final option in options)
          CheckedPopupMenuItem(
            value: option,
            checked: option == selected,
            child: Text(sortLabel(l, option, defaultLabel: defaultLabel)),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48, maxWidth: 200),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(AppIcons.sortAscending, size: 20),
          const SizedBox(width: 8),
          Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
        ]),
      ),
    );
  }
}

/// Track pointer and scroll activity without intercepting gestures. Idle
/// callback runs after the frame; stale callbacks cannot release a new drag.
class SortInteraction extends StatefulWidget {
  const SortInteraction({super.key, required this.onActivity, required this.child});
  final ValueChanged<bool> onActivity;
  final Widget child;

  @override
  State<SortInteraction> createState() => _SortInteractionState();
}

class _SortInteractionState extends State<SortInteraction> {
  final _pointers = <int>{};
  bool _scrolling = false;
  bool _keyboardFocus = false;
  bool _active = false;
  int _epoch = 0;

  void _sync() {
    final next = _scrolling || _pointers.isNotEmpty || _keyboardFocus;
    final epoch = ++_epoch;
    if (next) {
      if (!_active) {
        _active = true;
        widget.onActivity(true);
      }
    } else if (_active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || epoch != _epoch) return;
        _active = false;
        widget.onActivity(false);
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (focused) {
      _keyboardFocus = focused &&
          FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
      _sync();
    },
    child: Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (event) { _pointers.add(event.pointer); _sync(); },
    onPointerUp: (event) { _pointers.remove(event.pointer); _sync(); },
    onPointerCancel: (event) { _pointers.remove(event.pointer); _sync(); },
    child: NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) {
          if (notification is ScrollStartNotification) {
            _scrolling = true;
            _sync();
          } else if (notification is ScrollEndNotification) {
            _scrolling = false;
            _sync();
          }
        }
        return false;
      },
      child: widget.child,
    ),
    ),
  );
}
