import 'dart:math' as math;

import 'model.dart';

enum ArtworkRole {
  artistProfile,
  artistPortrait,
  artistBanner,
  albumCover,
  trackArtwork,
  videoThumbnail,
  alternativeRelease,
  inheritedCover,
}

enum ArtworkContext { thumbnail, detail, gallery }

/// Artwork remains part of Hit and MusicItem JSON. Fields are optional for
/// snapshots written before roles and source associations were recorded.
List<Json> mergeArtwork(Iterable<dynamic> candidates) {
  final images = <(Object?, Object?, Object?), Json>{};
  for (final image in candidates.whereType<Map>()) {
    final url = image['url'];
    if (url is! String || url.isEmpty) continue;
    final key = (url, image['entity_url'], image['role']);
    final old = images[key];
    images[key] = {
      ...?old,
      for (final entry in image.entries)
        if (entry.value != null && entry.value != '')
          entry.key as String: entry.value,
    };
    final oldW = old?['width'], oldH = old?['height'];
    final newW = image['width'], newH = image['height'];
    if (oldW is num &&
        oldH is num &&
        (!(newW is num && newH is num) || oldW * oldH > newW * newH)) {
      images[key]!.addAll({'width': oldW, 'height': oldH});
    }
  }
  return images.values.toList();
}

List<Json> artworkList(Object? value) =>
    value is List ? value.whereType<Map>().map(Json.from).toList() : [];

List<Json> observedArtwork(Hit hit) => [
  for (final image in hit.artwork)
    {
      'provider': hit.platform,
      'entity_id': hit.id,
      'entity_url': hit.url,
      'role': switch (hit.kind) {
        'artists' => ArtworkRole.artistProfile.name,
        'albums' => ArtworkRole.albumCover.name,
        _ =>
          hit.platform == 'Y' || hit.videoType == 'MUSIC_VIDEO_TYPE_OMV'
              ? ArtworkRole.videoThumbnail.name
              : ArtworkRole.trackArtwork.name,
      },
      'provenance': 'provider_metadata',
      'validation': 'unfetched',
      ...image,
    },
];

/// Recognized CDN URL families identify renditions of the same visual.
String artworkFamily(Json image) {
  final url = image['url'] as String;
  final uri = Uri.parse(url);
  if (uri.host == 'i.scdn.co' &&
      uri.pathSegments.length == 2 &&
      uri.pathSegments.first == 'image') {
    final match = RegExp(
      r'^(ab6761[0-9a-f]{6})[0-9a-f]{4}([0-9a-f]{24})$',
    ).firstMatch(uri.pathSegments.last);
    if (match != null)
      return 'spotify-image:${match.group(1)}:${match.group(2)}';
  }
  if (uri.host.endsWith('.sndcdn.com')) {
    return url.replaceFirst(
      RegExp(
        r'-(?:large|tiny|small|badge|crop|original|t\d+x\d+)\.(jpg|png)(?=\?|$)',
      ),
      '.image',
    );
  }
  if (const {'i.ytimg.com', 'img.youtube.com'}.contains(uri.host)) {
    final path = uri.pathSegments;
    if (path.length >= 3 &&
        const {'vi', 'vi_webp'}.contains(path.first) &&
        RegExp(
          r'^(?:maxres|hq|mq|sd)?default\.(jpg|webp)$',
        ).hasMatch(path.last)) {
      return 'youtube-video:${path[1]}';
    }
  }
  if (uri.host.endsWith('.googleusercontent.com') ||
      uri.host == 'yt3.ggpht.com') {
    return url.replaceFirst(RegExp(r'=(?:s\d+|w\d+-h\d+)[\w-]*$'), '');
  }
  if (image['family'] case final String family) return family;
  return url;
}

/// Adds an original SoundCloud resource for the same CDN asset. Its
/// dimensions remain unknown until the file service inspects the response.
List<Json> soundCloudArtworkVariants(List<Json> images) => [
  ...images,
  for (final image in images)
    if (Uri.tryParse(image['url'] as String)?.host.endsWith('.sndcdn.com') ==
            true &&
        RegExp(r'-(large|t\d+x\d+)\.jpg$').hasMatch(image['url'] as String))
      {
          ...image,
          'url': (image['url'] as String).replaceFirst(
            RegExp(r'-(large|t\d+x\d+)\.jpg$'),
            '-original.jpg',
          ),
          'derived_from': image['url'],
          'original': true,
          'provenance': 'public_cdn_variant',
          'validation': 'unfetched',
        }
        ..remove('width')
        ..remove('height'),
];

/// Common bounded Google-hosted renditions. Only the recognized size suffix
/// can change. Restrict this to verified provider media hosts and exact assets.
List<Json> googleArtworkVariants(List<Json> images) => [
  ...images,
  for (final image in images)
    if (_googleRendition(image['url']) case final base?)
      for (final (role, size) in [('detail', 512), ('gallery', 2048)])
        {
            ...image,
            'url': '$base=s$size',
            'derived_from': image['url'],
            'presentation': role,
            'provenance': 'public_cdn_variant',
            'validation': 'unfetched',
          }
          ..remove('width')
          ..remove('height'),
];

String? _googleRendition(Object? value) {
  if (value is! String) return null;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !const {
        'yt3.googleusercontent.com',
        'lh3.googleusercontent.com',
        'yt3.ggpht.com',
      }.contains(uri.host) ||
      uri.hasQuery ||
      !RegExp(r'=(?:s\d+|w\d+-h\d+)[\w-]*$').hasMatch(uri.path))
    return null;
  return value.replaceFirst(RegExp(r'=(?:s\d+|w\d+-h\d+)[\w-]*$'), '');
}

/// The SDK exposes high and max resolution thumbnails for a video ID.
List<Json> youtubeVideoArtwork(String id) {
  if (!RegExp(r'^[\w-]{11}$').hasMatch(id)) return [];
  final high = 'https://img.youtube.com/vi/$id/hqdefault.jpg';
  return [
    {'url': high, 'role': ArtworkRole.videoThumbnail.name},
    {
      'url': 'https://img.youtube.com/vi/$id/maxresdefault.jpg',
      'role': ArtworkRole.videoThumbnail.name,
      'derived_from': high,
      'provenance': 'video_thumbnail_variant',
    },
  ];
}

/// Source quality and decoded memory are separate budgets. A small display
/// slot still needs a clear source, especially when BoxFit.cover crops it.
int artworkSourceTarget(double size, double scale, ArtworkContext context) =>
    switch (context) {
      ArtworkContext.thumbnail => (size * scale * 3).ceil().clamp(256, 512),
      ArtworkContext.detail => (size * scale * 3).ceil().clamp(320, 768),
      ArtworkContext.gallery => 2048,
    };

/// Return bounded decode dimensions while preserving enough short-edge pixels
/// for a cover crop. Unknown aspect ratios get modest headroom; gallery fits
/// the entire image. ResizeImage must still forbid artificial upscaling.
(int, int) artworkDecodeBounds(
  double size,
  double scale,
  ArtworkContext context,
  Json? image,
) {
  final edge = switch (context) {
    ArtworkContext.thumbnail => (size * scale * 2).ceil().clamp(128, 512),
    ArtworkContext.detail => artworkSourceTarget(size, scale, context),
    ArtworkContext.gallery => 2048,
  };
  if (context == ArtworkContext.gallery) return (edge, edge);
  final w = image?['width'], h = image?['height'];
  if (w is! num || h is! num || w <= 0 || h <= 0) {
    return (edge * 2, edge * 2);
  }
  final short = math.min(w, h);
  final limit = edge * 3;
  return (
    (edge * w / short).ceil().clamp(edge, limit),
    (edge * h / short).ceil().clamp(edge, limit),
  );
}

/// Only recognized bounded variants of the *same* CDN asset are proposed.
/// This also upgrades pre-4.2 cached rows without a new metadata request.
/// Unknown dimensions stay unknown until a file is decoded.
List<Json> rowArtworkVariants(List<Json> images) {
  final expanded = <Json>[...images];
  for (final image in images) {
    if (image['derived_from'] != null || image['validation'] == 'broken' ||
        image['availability'] == 'unavailable') continue;
    final url = image['url'];
    if (url is! String) continue;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
      continue;
    }
    String? variant;
    if (_googleRendition(url) case final base?) {
      variant = '$base=s512';
    } else if (uri.host.endsWith('.sndcdn.com') && !uri.hasQuery &&
        RegExp(r'-(?:large|tiny|small|badge|crop|t\d+x\d+)\.jpg$')
            .hasMatch(uri.path)) {
      variant = url.replaceFirst(
        RegExp(r'-(?:large|tiny|small|badge|crop|t\d+x\d+)\.jpg$'),
        '-t500x500.jpg',
      );
    } else if (const {'i.ytimg.com', 'img.youtube.com'}.contains(uri.host) &&
        uri.pathSegments.length == 3 &&
        const {'vi', 'vi_webp'}.contains(uri.pathSegments.first) &&
        RegExp(r'^[\w-]{11}$').hasMatch(uri.pathSegments[1]) &&
        RegExp(r'^(?:maxres|hq|mq|sd)?default\.(?:jpg|webp)$')
            .hasMatch(uri.pathSegments.last)) {
      variant = 'https://img.youtube.com/vi/${uri.pathSegments[1]}/hqdefault.jpg';
    }
    if (variant == null || variant == url ||
        expanded.any((old) => old['url'] == variant &&
            old['entity_url'] == image['entity_url'] &&
            old['role'] == image['role'])) continue;
    expanded.add({...image,
      'url': variant,
      'derived_from': url,
      'presentation': 'thumbnail',
      'provenance': 'public_cdn_variant',
      'validation': 'unfetched',
    }..remove('width')..remove('height')..remove('original'));
  }
  return mergeArtwork(expanded);
}

/// Ranks only artwork attached to the selected provider entity. Provider
/// ordering is consulted after role, resolution and crop suitability.
List<Json> selectArtwork(
  MusicItem item,
  Iterable<String> priority,
  Set<String> enabled,
  int target,
  ArtworkContext context, {
  (int, int)? Function(String url)? measuredDimensions,
}) {
  final order = priority.toList();
  final artwork = item.source['artwork'] as Map? ?? {};
  int? roleRank(String? role) => switch (item.kind) {
    MusicKind.artist => switch (role) {
      null || 'artistProfile' || 'artistPortrait' => 0,
      _ => null,
    },
    MusicKind.album => switch (role) {
      null || 'albumCover' => 0,
      _ => null,
    },
    MusicKind.track => switch (role) {
      null || 'trackArtwork' => 0,
      'videoThumbnail' => 1,
      'inheritedCover' => 2,
      _ => null,
    },
  };
  final identityPages = artworkList(item.source['identity_pages']);
  final alternativeGroups = artworkList(switch (item.kind) {
    MusicKind.album => item.source['releases'],
    MusicKind.track => item.source['recordings'],
    MusicKind.artist => item.source['profiles'],
  });
  final selectedGroup =
      alternativeGroups
          .where(
            (r) =>
                (r['links'] as Map?)?.containsValue(
                  item.links.values.firstOrNull,
                ) ==
                true,
          )
          .firstOrNull;
  bool associated(String url) {
    if (identityPages.isNotEmpty) {
      return identityPages.any(
        (page) =>
            page['url'] == url && page['evidence'] != 'shared_youtube_resource',
      );
    }
    if (alternativeGroups.isEmpty) return true;
    return (selectedGroup?['links'] as Map?)?.containsValue(url) == true;
  }

  final candidates = <Json>[];
  for (final provider in order.where(enabled.contains)) {
    final selected = item.links[provider];
    if (selected == null || !associated(selected)) continue;
    final images = artworkList(artwork[provider]);
    for (final image in context == ArtworkContext.thumbnail
        ? rowArtworkVariants(images) : images) {
      final url = Uri.tryParse(image['url']?.toString() ?? '');
      if (url?.scheme != 'https' ||
          url!.host.isEmpty ||
          url.userInfo.isNotEmpty ||
          (image['presentation'] != null &&
              image['presentation'] != context.name &&
              !(context == ArtworkContext.thumbnail &&
                  image['presentation'] == 'detail')) ||
          image['validation'] == 'broken' ||
          image['availability'] == 'unavailable' ||
          (image['entity_url'] != null && image['entity_url'] != selected) ||
          (image['provider'] != null && image['provider'] != provider) ||
          roleRank(image['role'] as String?) == null ||
          url.path.contains('default_avatar') ||
          url.path.contains('default-artwork'))
        continue;
      final measured = measuredDimensions?.call(image['url'] as String);
      // Measurements override hints, including unexpectedly small CDN results.
      final candidate = <String, dynamic>{...image, 'provider': provider,
        if (measured != null) ...{
          'width': measured.$1, 'height': measured.$2,
          'dimension_evidence': 'decoded_source',
        },
      };
      if (context == ArtworkContext.thumbnail &&
          image['derived_from'] != null &&
          image['presentation'] != 'thumbnail' &&
          image['presentation'] != 'detail') {
        // Don't fetch speculative original/maxres files for every visible row.
        // Known bounded renditions remain eligible, including older snapshots.
        final w = candidate['width'], h = candidate['height'];
        if (w is! num || h is! num || math.max(w, h) > 1024) continue;
      }
      candidates.add(candidate);
    }
  }
  int score(Json image) {
    final w = image['width'] as num?, h = image['height'] as num?;
    var edge = math.min(w ?? h ?? 0, h ?? w ?? 0).round();
    // A measured original can establish that a transformed SoundCloud grid
    // overstates its native short edge. Do not call that a quality upgrade.
    if (context == ArtworkContext.thumbnail && edge > 0 &&
        image['original'] != true &&
        Uri.tryParse(image['url'] as String)?.host.endsWith('.sndcdn.com') == true) {
      final family = artworkFamily(image);
      for (final original in artworkList(artwork[image['provider']])) {
        if (original['original'] != true || original['url'] is! String ||
            Uri.tryParse(original['url'] as String) == null ||
            artworkFamily(original) != family) continue;
        final actual = measuredDimensions?.call(original['url'] as String);
        if (actual != null) edge = math.min(edge, math.min(actual.$1, actual.$2));
      }
    }
    if (context == ArtworkContext.thumbnail) {
      final floor = target.clamp(256, 512);
      // Prefer an adequate proven rendition over a speculative CDN URL;
      // probe bounded variants before settling for a tiny thumbnail.
      if (edge <= 0) return image['derived_from'] != null ? 90 : 130;
      if (edge >= floor) return math.min(65, (edge - floor) ~/ 16);
      return 160 + (floor - edge) * 3;
    }
    if (edge == 0) return image['derived_from'] != null ? 40 : 120;
    final crop =
        (w != null && h != null && math.max(w, h) > edge * 1.6) ? 35 : 0;
    return crop + (edge < target ? (target - edge) * 2 : (edge - target) ~/ 32);
  }

  candidates.sort((a, b) {
    final role = roleRank(
      a['role'] as String?,
    )!.compareTo(roleRank(b['role'] as String?)!);
    if (role != 0) return role;
    final quality = score(a).compareTo(score(b));
    if (quality != 0) return quality;
    final provider = order
        .indexOf(a['provider'])
        .compareTo(order.indexOf(b['provider']));
    return provider != 0
        ? provider
        : (a['url'] as String).compareTo(b['url'] as String);
  });
  return candidates;
}
