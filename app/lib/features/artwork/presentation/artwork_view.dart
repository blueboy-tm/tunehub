import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:flutter/services.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/discovery/application/detail_entry.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';

class Artwork extends StatefulWidget {
  const Artwork({
    super.key,
    required this.access,
    required this.item,
    required this.size,
    this.presentation = ArtworkContext.thumbnail,
    this.gallery = false,
    this.variants,
    this.entry,
    this.cornerRadius,
    this.missing,
  });
  final ArtworkAccess access;
  final MusicItem item;
  final double size;
  final double? cornerRadius;
  final ArtworkContext presentation;
  final bool gallery;
  final List<Json>? variants;
  final DetailEntry? entry;
  final Widget? missing;

  @override
  State<Artwork> createState() => _ArtworkState();
}

class _ArtworkState extends State<Artwork> {
  final _failed = <String>{};
  String? _displayed;
  (String, int, int)? _reported;
  final _observed = <String, (int, int)?>{};
  bool _refreshScheduled = false;

  Listenable? _measurementRevision;

  void _observeMeasurements(Listenable? revision) {
    if (identical(_measurementRevision, revision)) return;
    _measurementRevision?.removeListener(_measurementsChanged);
    _measurementRevision = revision;
    _measurementRevision?.addListener(_measurementsChanged);
  }

  void _measurementsChanged() {
    if (widget.presentation != ArtworkContext.thumbnail ||
        widget.access.artwork.clearing || _refreshScheduled ||
        !_observed.entries.any((e) =>
            widget.access.artwork.dimensions(e.key) != e.value)) {
      return;
    }
    _refreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _observeMeasurements(null);
    super.dispose();
  }

  @override
  void didUpdateWidget(Artwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.access != widget.access) {
      _observeMeasurements(null);
      _failed.clear();
      _displayed = null;
      _reported = null;
      _observed.clear();
    }
    if (oldWidget.item.links.values
        .toSet()
        .intersection(widget.item.links.values.toSet())
        .isEmpty) {
      _failed.clear();
      _displayed = null;
      _reported = null;
      _observed.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.devicePixelRatioOf(context);
    final target = artworkSourceTarget(widget.size, scale, widget.presentation);
    final visible = widget.presentation == ArtworkContext.thumbnail
        ? widget.access.projectItem(widget.item)
        : widget.item;
    final sources = visible?.source['artwork'] as Map? ?? {};
    final observe = widget.presentation == ArtworkContext.thumbnail &&
        widget.access.enabled.any((provider) =>
            artworkList(sources[provider]).isNotEmpty);
    _observeMeasurements(observe ? widget.access.artwork.revision : null);
    final all = widget.variants ?? (visible == null ? <Json>[] : selectArtwork(
      visible,
      widget.access.priority,
      widget.access.enabled,
      target,
      widget.presentation,
      measuredDimensions: observe ? widget.access.artwork.dimensions : null,
    ));
    final candidates = all
        .where((image) => widget.access.enabled.contains(image['provider']))
        .toList();
    _observed.clear();
    if (widget.presentation == ArtworkContext.thumbnail) {
      for (final candidate in candidates) {
        final url = candidate['url'] as String;
        _observed[url] = widget.access.artwork.dimensions(url);
      }
      // Also observe original files already loaded by another surface. Merely
      // watching their measurements does not schedule an image request.
      for (final provider in widget.access.enabled) {
        for (final candidate in artworkList(sources[provider])) {
          final url = candidate['url'];
          if (url is String) {
            _observed[url] = widget.access.artwork.dimensions(url);
          }
        }
      }
    }
    (int, int) bounds(Json? candidate) {
      final url = candidate?['url'];
      final measured = url is String
          ? widget.access.artwork.dimensions(url) : null;
      return artworkDecodeBounds(widget.size, scale, widget.presentation,
          measured == null ? candidate : {
            ...?candidate, 'width': measured.$1, 'height': measured.$2,
          });
    }
    final image = candidates
        .where((i) => !_failed.contains(i['url']))
        .firstOrNull;
    final url = image?['url'] as String?;
    final pixels = bounds(image);
    final fallback = widget.missing ?? ColoredBox(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: Center(
        child: Icon(
          kindIcon(widget.item.kind),
          size: widget.size.clamp(32, 96) * .45,
        ),
      ),
    );
    final previous = candidates
        .where((i) => i['url'] == _displayed && !_failed.contains(_displayed))
        .firstOrNull;
    Widget fallbackContent() {
      if (previous == null || previous['url'] == url) return fallback;
      return Image(
        image: widget.access.artwork.image(
          previous['url'] as String,
          previous['provider'] as String,
          bounds(previous).$1,
          height: bounds(previous).$2,
          enabled: widget.access.artworkAllowed,
        ),
        fit: widget.presentation == ArtworkContext.gallery
            ? BoxFit.contain
            : BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      );
    }

    final allowPrevious = candidates.any((i) => i['url'] == _displayed);
    Widget content = url == null
        ? fallback
        : Image(
            // Flutter retains the old Image error until a frame succeeds.
            // Remount after a failed URL so that error cannot reject the fallback.
            key: ValueKey((
              (widget.access.enabled.toList()..sort()).join(','),
              _failed.length,
            )),
            image: widget.access.artwork.image(
              url,
              image!['provider'] as String,
              pixels.$1,
              height: pixels.$2,
              enabled: widget.access.artworkAllowed,
            ),
            gaplessPlayback: allowPrevious,
            fit: widget.presentation == ArtworkContext.gallery
                ? BoxFit.contain
                : BoxFit.cover,
            frameBuilder: (_, child, frame, sync) {
              if (sync || frame != null) {
                _displayed = url;
                final selection = (url, pixels.$1, pixels.$2);
                if (_reported != selection) {
                  _reported = selection;
                  widget.access.record('artwork_selected', {
                    'url': url,
                    'provider': image['provider'],
                    'role': image['role'],
                    'context': widget.presentation.name,
                    'target_pixels': target,
                    'decode_width': pixels.$1,
                    'decode_height': pixels.$2,
                    'metadata_width': image['width'],
                    'metadata_height': image['height'],
                    'decoded_source': widget.access.artwork
                        .dimensions(url)
                        ?.toString(),
                    'source_width': widget.access.artwork.dimensions(url)?.$1,
                    'source_height': widget.access.artwork.dimensions(url)?.$2,
                    'reason': 'highest ranked available role and resolution',
                  });
                }
                return child;
              }
              return allowPrevious ? child : fallback;
            },
            errorBuilder: (_, _, _) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted &&
                    widget.access.artworkAllowed(image['provider'] as String) &&
                    !widget.access.artwork.clearing &&
                    _failed.add(url)) {
                  widget.access.artwork
                      .reject(url, image['provider'] as String)
                      .ignore();
                  setState(() {});
                }
              });
              return fallbackContent();
            },
          );
    if (widget.gallery && candidates.isNotEmpty) {
      content = Semantics(
        button: true,
        label: AppLocalizations.of(context)!.openArtistArtwork,
        child: GestureDetector(
          key: const Key('open-artwork-gallery'),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => _ArtworkGallery(
                access: widget.access,
                item: widget.item,
                entry: widget.entry,
              ),
            ),
          ),
          child: content,
        ),
      );
    }
    return widget.presentation == ArtworkContext.gallery
        ? content
        : ClipRRect(
            borderRadius: BorderRadius.circular(
              widget.cornerRadius ?? (widget.presentation == ArtworkContext.thumbnail
                  ? BrandRadius.control
                  : widget.size >= 160 ? BrandRadius.hero : BrandRadius.card),
            ),
            child: SizedBox.square(dimension: widget.size, child: content),
          );
  }
}

class _ArtworkGallery extends StatefulWidget {
  const _ArtworkGallery({
    required this.access,
    required this.item,
    this.entry,
  });
  final DetailEntry? entry;
  final ArtworkAccess access;
  final MusicItem item;

  @override
  State<_ArtworkGallery> createState() => _ArtworkGalleryState();
}

class _ArtworkGalleryState extends State<_ArtworkGallery> {
  int _position = 0;
  double _drag = 0;
  final _zoom = TransformationController();

  void _move(int step, int count) {
    if (count == 0) return;
    _zoom.value = Matrix4.identity();
    setState(() => _position = (_position + step).clamp(0, count - 1));
  }

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.access,
      widget.entry,
      widget.access.artwork.revision,
    ]),
    builder: (context, _) {
      final visible = widget.entry == null
          ? widget.access.projectItem(widget.item)
          : widget.entry!.visibleItem;
      final groups = <String, List<Json>>{};
      if (visible != null) {
        for (final image in selectArtwork(
          visible,
          widget.access.priority,
          widget.access.enabled,
          2048,
          ArtworkContext.gallery,
        )) {
          final family = artworkFamily(image);
          final hash = widget.access.artwork.fingerprint(
            image['url'] as String,
          );
          final equal = hash == null
              ? null
              : groups.entries
                    .where(
                      (entry) => entry.value.any(
                        (variant) =>
                            widget.access.artwork.fingerprint(
                              variant['url'] as String,
                            ) ==
                            hash,
                      ),
                    )
                    .firstOrNull
                    ?.key;
          (groups[equal ?? family] ??= []).add(image);
        }
      }
      final pages = groups.values.toList();
      final index = pages.isEmpty ? 0 : _position.clamp(0, pages.length - 1);
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _move(-1, pages.length),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
              _move(1, pages.length),
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.of(context).maybePop(),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            appBar: AppBar(title: Text(widget.item.name)),
            body: pages.isEmpty
                ? const Center(child: Icon(AppIcons.imageBroken))
                : Column(
                    children: [
                      Expanded(
                        child: Listener(
                          onPointerDown: (_) => _drag = 0,
                          onPointerMove: (e) {
                            if (_zoom.value.getMaxScaleOnAxis() <= 1.01) {
                              _drag += e.delta.dx;
                            }
                          },
                          onPointerUp: (_) {
                            if (_drag.abs() > 75 &&
                                _zoom.value.getMaxScaleOnAxis() <= 1.01) {
                              _move(_drag < 0 ? 1 : -1, pages.length);
                            }
                          },
                          child: SizedBox.expand(
                            child: InteractiveViewer(
                              transformationController: _zoom,
                              maxScale: 5,
                              child: Center(
                                child: Artwork(
                                  key: ValueKey(groups.keys.elementAt(index)),
                                  access: widget.access,
                                  item: visible!,
                                  size: 64,
                                  presentation: ArtworkContext.gallery,
                                  variants: pages[index],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            tooltip: AppLocalizations.of(context)!.previousImage,
                            onPressed: index > 0
                                ? () => _move(-1, pages.length)
                                : null,
                            icon: const Icon(AppIcons.caretLeft),
                          ),
                          Text(AppLocalizations.of(context)!.galleryPosition(index + 1, pages.length)),
                          IconButton(
                            tooltip: AppLocalizations.of(context)!.nextImage,
                            onPressed: index + 1 < pages.length
                                ? () => _move(1, pages.length)
                                : null,
                            icon: const Icon(AppIcons.caretRight),
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        ),
      );
    },
  );
}
