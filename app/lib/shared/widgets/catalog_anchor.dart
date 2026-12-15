import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// A bounded, presentation-only anchor over mounted lazy rows. Captures
/// identity and viewport-relative pixel offset, never a guessed row height.
class CatalogAnchor {
  final _rows = <_CatalogAnchorRowState>{};
  Object? _scope;
  int _generation = 0;
  bool _disposed = false;

  void capture(Object scope) {
    if (_disposed) return;
    if (_scope != scope) {
      _scope = scope;
      _generation++;
      return;
    }
    final candidates = <_AnchorSample>[];
    for (final row in _rows) {
      final sample = row.sample();
      if (sample == null) continue;
      final position = sample.position;
      if (!position.hasContentDimensions ||
          position.isScrollingNotifier.value ||
          position.pixels <= position.minScrollExtent + 1) {
        continue;
      }
      final relative = sample.offset - position.pixels;
      if (relative < position.viewportDimension && relative + sample.height > 0) {
        candidates.add(sample);
      }
    }
    if (candidates.isEmpty) return;
    candidates.sort((a, b) => a.offset.compareTo(b.offset));
    final first = candidates.first;
    final oldPixels = first.position.pixels;
    final generation = ++_generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || generation != _generation) return;
      // Don't interrupt the user's drag, wheel, or a navigation scroll.
      final position = first.position;
      final current = [
        for (final row in _rows)
          if (row.sample() case final _AnchorSample sample)
            if (identical(sample.position, position)) sample,
      ];
      if (current.isEmpty || !position.hasContentDimensions ||
          position.isScrollingNotifier.value ||
          (position.pixels - oldPixels).abs() > 1) {
        return;
      }
      for (final old in candidates) {
        final exact = current.where((next) =>
            next.section == old.section && next.identity == old.identity).toList();
        // If a reconciliation removed the old slot, a single exact provider
        // URL overlap in the same section can identify the surviving row.
        final matches = exact.isNotEmpty ? exact : current.where((next) =>
            next.section == old.section &&
            next.aliases.intersection(old.aliases).isNotEmpty).toList();
        if (matches.length != 1) continue;
        final target = (oldPixels + matches.single.offset - old.offset)
            .clamp(position.minScrollExtent, position.maxScrollExtent).toDouble();
        if ((target - position.pixels).abs() > .5) position.jumpTo(target);
        break;
      }
    });
  }

  void dispose() {
    _disposed = true;
    _generation++;
    _rows.clear();
  }
}

class _AnchorSample {
  const _AnchorSample(this.position, this.section, this.identity, this.aliases,
      this.offset, this.height);
  final ScrollPosition position;
  final Object section, identity;
  final Set<String> aliases;
  final double offset, height;
}

/// Register only mounted rows (including the bounded sliver cache).
class CatalogAnchorRow extends StatefulWidget {
  const CatalogAnchorRow({super.key, required this.anchor, required this.section,
    required this.identity, required this.aliases, required this.child});
  final CatalogAnchor anchor;
  final Object section, identity;
  final Set<String> aliases;
  final Widget child;

  @override
  State<CatalogAnchorRow> createState() => _CatalogAnchorRowState();
}

class _CatalogAnchorRowState extends State<CatalogAnchorRow> {
  @override
  void initState() {
    super.initState();
    widget.anchor._rows.add(this);
  }

  ScrollPosition? _position;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _position = Scrollable.maybeOf(context)?.position;
  }

  @override
  void deactivate() {
    widget.anchor._rows.remove(this);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    widget.anchor._rows.add(this);
  }

  @override
  void didUpdateWidget(CatalogAnchorRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.anchor != widget.anchor) {
      oldWidget.anchor._rows.remove(this);
      widget.anchor._rows.add(this);
    }
  }

  @override
  void dispose() {
    widget.anchor._rows.remove(this);
    super.dispose();
  }

  _AnchorSample? sample() {
    if (!mounted) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final viewport = RenderAbstractViewport.maybeOf(box);
    final position = _position;
    if (viewport == null || position == null || !position.hasPixels ||
        !position.hasViewportDimension) {
      return null;
    }
    return _AnchorSample(
      position, widget.section, widget.identity, widget.aliases,
      viewport.getOffsetToReveal(box, 0).offset, box.size.height,
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
