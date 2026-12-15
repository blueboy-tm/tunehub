import 'package:flutter/material.dart';
import '../theme/app_icons.dart';
import '../theme/brand.dart';

/// The shared settings-style selector and responsive label layout.
class BrandChoiceSetting extends StatelessWidget {
  const BrandChoiceSetting({super.key, required this.title, required this.child, this.subtitle});
  final String title;
  final String? subtitle;
  final Widget child;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(BrandSpace.md),
    child: LayoutBuilder(builder: (context, constraints) {
      final label = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        if (subtitle != null) Text(subtitle!),
      ]);
      if (constraints.maxWidth < 480 || MediaQuery.textScalerOf(context).scale(14) > 21) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          label, const SizedBox(height: BrandSpace.sm), child,
        ]);
      }
      return Row(children: [Expanded(child: label), const SizedBox(width: BrandSpace.md),
        SizedBox(width: 220, child: child)]);
    }),
  );
}

class BrandDropdown<T> extends StatelessWidget {
  const BrandDropdown({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final String label;
  final T value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      label: label,
      child: DropdownButtonFormField<T>(
        key: ValueKey<T>(value),
        initialValue: value,
        isExpanded: true,
        isDense: false,
        decoration: const InputDecoration(
          contentPadding: EdgeInsetsDirectional.symmetric(horizontal: BrandSpace.md),
        ),
        dropdownColor: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(BrandRadius.control),
        icon: const Icon(AppIcons.priorityDown),
        iconEnabledColor: theme.colorScheme.onSurfaceVariant,
        style: theme.textTheme.bodyMedium,
        items: items,
        onChanged: onChanged,
      ),
    );
  }
}

