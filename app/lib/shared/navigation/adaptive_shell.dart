import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';

/// Presentation-only navigation. One lazily mounted Navigator per real
/// destination; resizing never changes the Navigator's parent or key.
class AdaptiveShell extends StatefulWidget {
  const AdaptiveShell({
    super.key,
    required this.search,
    required this.recent,
    required this.settings,
    this.playlists,
    this.library,
    required this.player,
  });

  final WidgetBuilder search;
  final WidgetBuilder recent;
  final WidgetBuilder settings;
  final WidgetBuilder? playlists;
  final WidgetBuilder? library;
  final Widget player;

  static const compactBreakpoint = 600.0;
  static const expandedBreakpoint = 1024.0;

  @override
  State<AdaptiveShell> createState() => _AdaptiveShellState();
}

class _AdaptiveShellState extends State<AdaptiveShell> {
  final _navigators = List.generate(4, (_) => GlobalKey<NavigatorState>());
  final _visited = <int>{0};
  int _selected = 0;

  @override
  void didUpdateWidget(AdaptiveShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.library == null && widget.playlists == null && _selected == 3) {
      _selected = 0;
    }
  }

  void _select(int index) {
    if (_selected == index) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _visited.add(index);
      _selected = index;
    });
  }

  Widget _destination(int index) {
    if (!_visited.contains(index)) return const SizedBox.shrink();
    final personal = widget.library ?? widget.playlists;
    final builder = [widget.search, widget.recent, widget.settings,
      ?personal][index];
    final active = index == _selected;
    return TickerMode(
      enabled: active,
      child: ExcludeFocus(
        excluding: !active,
        child: NavigatorPopHandler<Object?>(
          enabled: active,
          onPopWithResult: (result) {
            if (active) _navigators[index].currentState?.maybePop(result);
          },
          child: HeroControllerScope.none(
            child: Navigator(
              key: _navigators[index],
              onGenerateRoute: (_) => MaterialPageRoute<void>(builder: builder),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final keyboardVisible = keyboardInset > 0;
    final destinations = [
      (0, AppIcons.search, AppIcons.searchActive, l10n.search),
      if (widget.library != null)
        (3, AppIcons.library, AppIcons.libraryActive, l10n.libraryTitle)
      else if (widget.playlists != null)
        (3, AppIcons.queue, AppIcons.queue, l10n.playlists),
      (1, AppIcons.history, AppIcons.historyActive, l10n.recentlyViewed),
      (2, AppIcons.settings, AppIcons.settingsActive, l10n.settings),
    ];
    final selectedDestination = destinations.indexWhere((entry) => entry.$1 == _selected);
    void selectDestination(int index) => _select(destinations[index].$1);

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < AdaptiveShell.compactBreakpoint;
        final extended = constraints.maxWidth >= AdaptiveShell.expandedBreakpoint &&
            MediaQuery.textScalerOf(context).scale(14) <= 21;
        final colors = Theme.of(context).colorScheme;
        return Material(
          color: Theme.of(context).scaffoldBackgroundColor,
          // The shell owns the keyboard inset exactly once. Its nested
          // destination Scaffolds must not subtract the same inset again.
          child: Padding(
            padding: EdgeInsets.only(
              bottom: keyboardInset.clamp(0.0, constraints.maxHeight).toDouble(),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      // Fixed slot keeps the content tree stable at breakpoints.
                      if (compact)
                        const SizedBox.shrink()
                      else
                        // Replace only the rail at a breakpoint, not the content stack.
                        KeyedSubtree(
                          key: ValueKey(extended),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: Brand.panelGradient(Theme.of(context)),
                            ),
                            child: SafeArea(
                              bottom: false,
                              child: SizedBox(
                                width: extended ? 232 : 80,
                                child: NavigationRail(
                                  key: const Key('shell-rail'),
                                  extended: extended,
                                  minWidth: 80,
                                  minExtendedWidth: 232,
                                  labelType: NavigationRailLabelType.none,
                                  scrollable: true,
                                  selectedIndex: selectedDestination,
                                  onDestinationSelected: selectDestination,
                                  leading: Padding(
                                    padding: const EdgeInsets.symmetric(vertical: BrandSpace.xl),
                                    child: TuneHubLogo(compact: !extended, height: 40),
                                  ),
                                  destinations: [
                                    for (final (_, icon, selected, label) in destinations)
                                      NavigationRailDestination(
                                        icon: Tooltip(message: label, excludeFromSemantics: true, child: Icon(icon)),
                                        selectedIcon: Tooltip(message: label, excludeFromSemantics: true, child: Icon(selected)),
                                        label: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      SizedBox(
                        width: compact ? 0 : 1,
                        child: ColoredBox(color: colors.outlineVariant),
                      ),
                      Expanded(
                        child: MediaQuery(
                          // On mobile the bottom bar owns the physical bottom
                          // safe area. Destination SafeAreas must not consume
                          // it again above the bar or mini player.
                          data: MediaQuery.of(context)
                              .removeViewInsets(removeBottom: true)
                              .removePadding(removeBottom: compact),
                          child: IndexedStack(
                            key: const Key('shell-content'),
                            index: _selected,
                            children: [
                              for (var i = 0; i < destinations.length; i++) _destination(i),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // Give the editing viewport all available space. Keep the
                // mini player mounted; hiding it never changes playback.
                Visibility(
                  visible: !keyboardVisible,
                  maintainState: true,
                  child: MediaQuery.removePadding(
                    context: context,
                    removeBottom: compact,
                    child: widget.player,
                  ),
                ),
                if (compact && !keyboardVisible)
                  // NavigationBar owns its own SafeArea. In this bottom
                  // Column slot, only the bottom/side insets belong to it;
                  // the status-bar inset would create a gap above the tabs.
                  MediaQuery.removePadding(
                    context: context,
                    removeTop: true,
                    child: NavigationBar(
                      key: const Key('shell-bottom-navigation'),
                      selectedIndex: selectedDestination,
                      onDestinationSelected: selectDestination,
                      labelBehavior: MediaQuery.textScalerOf(context).scale(14) > 21
                          ? NavigationDestinationLabelBehavior.alwaysHide
                          : NavigationDestinationLabelBehavior.onlyShowSelected,
                      destinations: [
                        for (final (_, icon, selected, label) in destinations)
                          NavigationDestination(
                            icon: Icon(icon),
                            selectedIcon: Icon(selected),
                            label: label,
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
