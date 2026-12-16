import 'package:flutter/material.dart';

import '../../l10n/generated/app_localizations.dart';
import '../theme/app_icons.dart';
import '../theme/brand.dart';

/// Shared action definitions for both input modes. A group opens another
/// level of the same menu, and only a leaf invokes a command.
class ItemMenuAction {
  const ItemMenuAction(
    this.label,
    this.icon,
    this.invoke, {
    this.destructive = false,
  }) : children = const [];

  const ItemMenuAction.group(this.label, this.icon, this.children)
    : invoke = null,
      destructive = false;

  final String label;
  final IconData icon;
  final VoidCallback? invoke;
  final bool destructive;
  final List<ItemMenuAction> children;
}

class ContextActionsButton extends StatefulWidget {
  const ContextActionsButton({
    super.key,
    required this.title,
    this.subtitle,
    required this.artwork,
    required this.actions,
  });

  final String title;
  final String? subtitle;
  final Widget artwork;
  final List<ItemMenuAction> actions;

  @override
  State<ContextActionsButton> createState() => ContextActionsButtonState();
}

class ContextActionsButtonState extends State<ContextActionsButton> {
  final _menu = MenuController();
  final _focus = FocusNode();
  bool _sheetOpen = false;

  bool get _desktop => switch (Theme.of(context).platform) {
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    _ => false,
  };

  Future<void> open() async {
    if (widget.actions.isEmpty || _sheetOpen) return;
    if (_desktop) {
      if (!_menu.isOpen) _menu.open();
      return;
    }
    _sheetOpen = true;
    final action = await showModalBottomSheet<ItemMenuAction>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      constraints: const BoxConstraints(maxWidth: 480),
      builder: (_) => _ActionSheet(
        title: widget.title,
        subtitle: widget.subtitle,
        artwork: widget.artwork,
        actions: widget.actions,
      ),
    );
    _sheetOpen = false;
    if (mounted) action?.invoke?.call();
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Iterable<Widget> _desktopEntries(List<ItemMenuAction> actions) sync* {
    var destructive = false;
    final colors = Theme.of(context).colorScheme;
    for (final action in actions) {
      if (action.destructive && !destructive) {
        destructive = true;
        yield const Divider(height: 8);
      }
      final label = ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 276),
        child: Text(action.label),
      );
      final icon = Icon(
        action.icon,
        size: 18,
        color: action.destructive ? colors.error : null,
      );
      yield action.children.isNotEmpty
          ? SubmenuButton(
              leadingIcon: icon,
              menuChildren: _desktopEntries(action.children).toList(),
              child: label,
            )
          : MenuItemButton(
              leadingIcon: icon,
              onPressed: action.invoke,
              style: action.destructive
                  ? ButtonStyle(
                      foregroundColor: WidgetStatePropertyAll(colors.error),
                    )
                  : null,
              child: label,
            );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.actions.isEmpty) return const SizedBox.shrink();
    final button = IconButton(
      focusNode: _focus,
      tooltip: AppLocalizations.of(context)!.itemActions,
      icon: const Icon(AppIcons.dotsThree),
      onPressed: () => _menu.isOpen ? _menu.close() : open(),
    );
    return _desktop
        ? MenuAnchor(
            controller: _menu,
            childFocusNode: _focus,
            menuChildren: _desktopEntries(widget.actions).toList(),
            style: MenuStyle(
              backgroundColor: WidgetStatePropertyAll(
                Theme.of(context).colorScheme.surfaceContainerHigh,
              ),
              side: WidgetStatePropertyAll(
                BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
              ),
              elevation: const WidgetStatePropertyAll(4),
              shape: WidgetStatePropertyAll(
                RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(BrandRadius.control),
                ),
              ),
            ),
            child: GestureDetector(onSecondaryTap: open, child: button),
          )
        : button;
  }
}

class _ActionSheet extends StatefulWidget {
  const _ActionSheet({
    required this.title,
    this.subtitle,
    required this.artwork,
    required this.actions,
  });

  final String title;
  final String? subtitle;
  final Widget artwork;
  final List<ItemMenuAction> actions;

  @override
  State<_ActionSheet> createState() => _ActionSheetState();
}

class _ActionSheetState extends State<_ActionSheet> {
  final _groups = <ItemMenuAction>[];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final group = _groups.lastOrNull;
    final actions = group?.children ?? widget.actions;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .76,
        ),
        child: ListView(
          key: ValueKey(group),
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: widget.artwork,
              title: Text(
                widget.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium,
              ),
              subtitle: widget.subtitle == null || widget.subtitle!.isEmpty
                  ? null
                  : Text(
                      widget.subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
            ),
            const Divider(),
            if (group != null)
              ListTile(
                leading: const BackButtonIcon(),
                title: Text(group.label, style: theme.textTheme.titleSmall),
                onTap: () => setState(_groups.removeLast),
              ),
            for (final (index, action) in actions.indexed) ...[
              if (action.destructive &&
                  (index == 0 || !actions[index - 1].destructive))
                const Divider(),
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(BrandRadius.control),
                ),
                leading: Icon(
                  action.icon,
                  color: action.destructive ? theme.colorScheme.error : null,
                ),
                title: Text(
                  action.label,
                  style: action.destructive
                      ? TextStyle(color: theme.colorScheme.error)
                      : null,
                ),
                trailing: action.children.isEmpty
                    ? null
                    : Icon(AppIcons.forward(context), size: 18),
                onTap: action.children.isNotEmpty
                    ? () => setState(() => _groups.add(action))
                    : action.invoke == null
                    ? null
                    : () => Navigator.pop(context, action),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
