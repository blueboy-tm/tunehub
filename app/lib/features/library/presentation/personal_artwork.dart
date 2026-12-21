import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../shared/theme/brand.dart';
import '../../../shared/theme/app_icons.dart';
import '../../../shared/widgets/collection_tile.dart';
import '../application/local_track_provider.dart';
import '../domain/local_track_reference.dart';
import '../domain/local_track_attachment.dart';
import '../../artwork/application/artwork_access.dart';
import '../../artwork/presentation/artwork_view.dart';
import '../../discovery/application/detail_entry.dart';
import '../application/library_editor.dart';
import '../domain/custom_cover.dart';

/// Provider artwork is constructed only as a fallback; private PNG bytes never
/// enter Discovery, an artwork URL, network cache or the background relay.
class PersonalCoverImage extends StatelessWidget {
  final CustomCover cover;
  final Widget fallback;
  final double size, radius;
  const PersonalCoverImage({super.key, required this.cover, required this.fallback,
    required this.size, required this.radius});

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: SizedBox.square(dimension: size, child: Image.memory(
      cover.bytes, fit: BoxFit.cover, excludeFromSemantics: true,
      errorBuilder: (_, _, _) => fallback,
    )),
  );
}

/// Drop-in artwork presentation for saved tracks/albums. The current Player
/// pins its actual provider, so unverified selections cannot borrow a cover
/// from an unrelated candidate. Artist gallery and provider facts are unchanged.
class PersonalArtwork extends ConsumerWidget {
  final ArtworkAccess access;
  final MusicItem item;
  final double size;
  final ArtworkContext presentation;
  final bool gallery;
  final DetailEntry? entry;
  final String? preferredProvider;

  const PersonalArtwork({super.key, required this.access, required this.item,
    required this.size, this.presentation = ArtworkContext.thumbnail,
    this.gallery = false, this.entry, this.preferredProvider});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (item.links[localTrackProvider] case final reference?) {
      final file = ref.watch(localTrackArtworkProvider(reference)).asData?.value;
      final custom = ref.watch(personalCoverProvider((item, preferredProvider)));
      final placeholder =
          CollectionArtworkPlaceholder(size: size, icon: AppIcons.musicNote);
      final local = file == null ? placeholder : ClipRRect(
        borderRadius: BorderRadius.circular(size >= 160 ? BrandRadius.hero : BrandRadius.control),
        child: Image.file(file, width: size, height: size, fit: BoxFit.cover,
            excludeFromSemantics: true, errorBuilder: (_, _, _) => placeholder),
      );
      final online = withoutAttachedAudio(item);
      final fallback = online.links.keys.any(access.enabled.contains)
          ? Artwork(access: access, item: access.projectItem(online) ?? online,
              size: size, presentation: presentation, missing: local)
          : local;
      return custom == null ? fallback : PersonalCoverImage(
        cover: custom, fallback: fallback, size: size, radius: BrandRadius.control,
      );
    }
    final fallback = Artwork(access: access, item: item, size: size,
        presentation: presentation, gallery: gallery, entry: entry);
    if (gallery || presentation == ArtworkContext.gallery) return fallback;
    final cover = ref.watch(personalCoverProvider((item, preferredProvider)));
    if (cover == null) return fallback;
    return PersonalCoverImage(cover: cover, fallback: fallback, size: size,
      radius: presentation == ArtworkContext.thumbnail ? BrandRadius.control
          : size >= 160 ? BrandRadius.hero : BrandRadius.card);
  }
}
