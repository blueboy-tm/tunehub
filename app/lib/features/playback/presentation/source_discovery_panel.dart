import '../../library/domain/local_track_reference.dart';
import '../../library/domain/local_track_attachment.dart';
import '../../library/application/local_track_attachments.dart';
import 'package:flutter/material.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'playback_controls.dart';
import 'playback_error_labels.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import '../application/playback_controller.dart';
import '../application/playback_discovery.dart';
import '../application/playback_selection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import '../domain/playback_backend.dart';

class SourceDiscoveryPanel extends ConsumerWidget {
  const SourceDiscoveryPanel({super.key, required this.discovery,
    required this.playback, required this.controller, this.compact = false, this.onOpen,
    this.allowStart = false, this.sourceOrder = const []});
  final PlaybackDiscoveryView discovery;
  final PlaybackView playback;
  final PlaybackController controller;
  final bool compact, allowStart;
  final List<String> sourceOrder;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(providerPolicyControllerProvider);
    final item = discovery.item;
    if (item == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context)!;
    final request = playback.request;
    final attachments = ref.watch(localTrackAttachmentsProvider).asData?.value ?? const <String,String>{};
    final attachedFiles = localQualityReferences(item,attachments);
    final current = request?.source;
    final matches = matchesPlaybackRow(item, request);
    final candidateCurrent = request?.possible == true &&
        discovery.possibleSources.any((source) =>
            source.provider == current?.provider && source.url == current?.url);
    final verified = (matches || allowStart || request == null) &&
            !(matches && request?.possible == true)
        ? verifiedPlaybackSources(item, policy) : const <PlaybackSource>[];
    bool isCurrent(PlaybackSource source) => (matches || candidateCurrent) &&
        current?.provider == source.provider && current?.url == source.url;
    final standalone = (matches || candidateCurrent) && !verified.any(isCurrent)
        ? current : null;
    final ordered = sourceOrder.isEmpty ? verified : [
      for (final provider in sourceOrder)
        ...verified.where((source) => source.provider == provider),
      ...verified.where((source) => !sourceOrder.contains(source.provider)),
    ];
    final candidates = discovery.possibleSources.where((source) =>
        canPlaySource(source.provider, source.url, policy.enabled) &&
        !isCurrent(PlaybackSource(source.provider, source.url))).toList();
    final direct = verified.isEmpty && (allowStart || request == null) ? [
      for (final provider in policy.priority)
        if (item.links[provider] case final String url)
          if (canPlaySource(provider, url, policy.enabled))
            if (!isCurrent(PlaybackSource(provider, url)))
              PlaybackSource(provider, url),
    ] : const <PlaybackSource>[];
    final canSelect = matches && !playback.switchingQuality &&
        (playback.phase == PlaybackPhase.active || playback.phase == PlaybackPhase.failed ||
            playback.phase == PlaybackPhase.completed);
    Widget sourceRow(PlaybackSource source, {bool unverified = false}) {
      final provider = source.provider;
      final active = isCurrent(source);
      final pending = matches && playback.pendingSource?.provider == provider &&
          playback.pendingSource?.url == source.url;
      final rejected = matches && playback.rejectedSource?.provider == provider &&
          playback.rejectedSource?.url == source.url;
      final availability = pending ? SourceAvailability.checking :
          rejected && !active ? SourceAvailability.unavailable :
          discovery.availability(provider, playback, url: active ? source.url : '');
      final label = switch (availability) {
        SourceAvailability.metadataOnly => l.sourceMetadataOnly,
        SourceAvailability.unknown => l.sourceAvailabilityUnknown,
        SourceAvailability.checking => l.sourceAvailabilityChecking,
        SourceAvailability.active => l.sourceAvailabilityActive,
        SourceAvailability.completed => l.finished,
        SourceAvailability.unavailable => l.sourceAvailabilityUnavailable,
      };
      final enabled = canPlaySource(provider, source.url, policy.enabled);
      return ListTile(
        key: ValueKey(('playable-source', provider, source.url)),
        leading: provider == localTrackProvider
            ? const Icon(AppIcons.localAudio) : ProviderMark(provider: provider),
        title: Text(provider == localTrackProvider
            ? l.localAudioSource : providerNames[provider] ?? provider),
        subtitle: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label),
          if (unverified || active && request?.possible == true) Text(l.unverifiedCandidate),
          if (active && playback.quality != null)
            Text(playbackQualityLabel(context, playback.quality!)),
          if (rejected && !active) Text(l.sourceSwitchFailed),
        ]),
        selected: active,
        onTap: !enabled || pending ? null : active
            ? switch (playback.phase) {
                PlaybackPhase.failed => controller.retry,
                PlaybackPhase.completed => controller.toggle,
                _ => null,
              }
            : unverified ? () => controller.playDirectSource(item, provider, source.url)
            : canSelect || (allowStart || request == null) && !matches
                ? () => controller.playVerifiedSource(item, provider, source.url) : null,
        trailing: active && availability == SourceAvailability.active
            ? const Icon(AppIcons.checkCircle)
            : pending ? const Icon(AppIcons.hourglassHigh) :
                availability == SourceAvailability.unavailable && active
                    ? const Icon(AppIcons.arrowClockwise) : const Icon(AppIcons.play),
      );
    }
    final status = discovery.finding ? l.findingPlaybackSource :
        discovery.exhausted ? l.sourceDiscoveryExhausted :
        discovery.running ? l.discoveringAdditionalSources : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (status != null)
        Row(children: [
          Expanded(child: Semantics(liveRegion: true, child: Text(
              compact || discovery.finding || discovery.exhausted
                  ? '${item.name}\n$status' : status,
              maxLines: compact ? 3 : null, overflow: compact ? TextOverflow.ellipsis : null))),
          if (discovery.exhausted)
            IconButton(tooltip: l.retry, icon: const Icon(AppIcons.arrowClockwise),
                onPressed: controller.retrySourceDiscovery),
          if (discovery.finding || discovery.exhausted)
            IconButton(tooltip: l.cancelSourceDiscovery, icon: const Icon(AppIcons.x),
                onPressed: controller.cancelSourceDiscovery),
          if (compact && onOpen != null)
            IconButton(tooltip: l.openNowPlaying, icon: const Icon(AppIcons.arrowsOutSimple),
                onPressed: onOpen),
        ]),
      if (discovery.running) CatalogProgress(active: true),
      if (!compact) ...[
        if (matches && request?.possible != true) ...[
          SectionHeading(title: l.sourceSelection),
          Wrap(spacing: 8, children: [
            for (final mode in SourceSelectionMode.values)
              ChoiceChip(label: Text(mode == SourceSelectionMode.automatic ? l.sourceAutomatic : l.sourceManual),
                  selected: playback.sourceMode == mode,
                  onSelected: (_) => controller.setSourceMode(mode)),
          ]),
          if (playback.switchingSource || playback.recovering)
            Row(children: [Expanded(child: Text(playback.recovering ? l.sourceRecovering : l.sourceSwitching)),
              TextButton(onPressed: controller.cancelSourceSwitch, child: Text(l.cancel))]),
          if (playback.switchingSource) const CatalogProgress(active: true),
          if (playback.rejectedSource case final PlaybackSource rejected)
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(playback.sourceIssue == SourceSwitchIssue.timelineMismatch
                  ? l.sourceTimelineMismatch : l.sourceSwitchFailed),
              if (playback.sourceFailureCode case final code?)
                Text(extractionErrorLabel(l, code)),
              if (canSelect &&
                  (request?.source.provider != rejected.provider || request?.source.url != rejected.url) &&
                  (verified.any((s) => s.provider == rejected.provider && s.url == rejected.url) ||
                   rejected.provider == localTrackProvider && attachedFiles.contains(rejected.url))) ...[
                TextButton(onPressed: () => controller.switchSource(rejected.provider, rejected.url,
                    restart: playback.sourceIssue == SourceSwitchIssue.timelineMismatch),
                    child: Text(playback.sourceIssue == SourceSwitchIssue.timelineMismatch ? l.sourceRestart : l.retry)),
                if (playback.sourceIssue == SourceSwitchIssue.unavailable &&
                    request?.source.provider == localTrackProvider && rejected.provider != localTrackProvider)
                  TextButton(onPressed: () => controller.switchSource(rejected.provider, rejected.url, restart: true),
                      child: Text(l.sourceRestart)),
              ],
            ]),
        ],
        if (standalone != null) sourceRow(standalone),
        if (verified.isNotEmpty) SectionHeading(title: l.verifiedRecordingSources),
        for (final source in ordered) sourceRow(source),
        if (verified.isEmpty && standalone == null && candidates.isEmpty && direct.isEmpty &&
            !discovery.running && !discovery.exhausted)
          Text(l.noVerifiedPlayableOptions, style: Theme.of(context).textTheme.bodySmall),
        if (candidates.isNotEmpty || direct.isNotEmpty) SectionHeading(title: l.possibleSources),
        for (final source in direct) sourceRow(source, unverified: true),
        for (final candidate in candidates)
          ListTile(
            key: ValueKey(('picker-candidate', candidate.provider, candidate.id)),
            leading: Artwork(
              access: ref.watch(artworkAccessProvider),
              item: MusicItem(kind: MusicKind.track, name: candidate.title,
                artists: candidate.artists, links: {candidate.provider: candidate.url},
                source: {'artwork': {candidate.provider: candidate.artwork}, 'candidate': true}),
              variants: candidate.artwork, size: 48, presentation: ArtworkContext.detail,
            ),
            title: Text(candidate.title),
            subtitle: Text([providerNames[candidate.provider] ?? candidate.provider,
                ...candidate.artists,
                if (candidate.durationMs case final int ms when ms > 0)
                  playbackTime(Duration(milliseconds: ms)),
                l.unverifiedCandidate].join(' · ')),
            trailing: IconButton(tooltip: l.playItem(candidate.title),
                icon: const Icon(AppIcons.play), onPressed: canPlaySource(candidate.provider, candidate.url, policy.enabled)
                  ? () => controller.playPossible(
                  provider: candidate.provider, id: candidate.id, url: candidate.url,
                  title: candidate.title, artists: candidate.artists, artwork: candidate.artwork) : null),
          ),
      ],
    ]);
  }
}
