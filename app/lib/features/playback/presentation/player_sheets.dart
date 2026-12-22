import '../../library/application/local_track_attachments.dart';
import '../../library/presentation/offline_storage_manager.dart';
import '../../library/domain/local_track_attachment.dart';
import '../../library/domain/local_track_reference.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/discovery/application/detail_entry.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import '../application/playback_controller.dart';
import '../application/playback_discovery.dart';
import '../application/playback_selection.dart';
import '../domain/playback_backend.dart';
import 'playback_controls.dart';
import 'download_quality_dialog.dart';
import '../../library/domain/library_entry.dart';
import '../../../core/provider_policy/provider_selection.dart';
import 'source_discovery_panel.dart';

Future<void> _openPlayerSheet(BuildContext context, Widget child) async {
  final container = ProviderScope.containerOf(context, listen: false);
  await showModalBottomSheet<void>(
    context: context, isScrollControlled: true, useSafeArea: true,
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context) ? AnimationStyle.noAnimation : null,
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (context) => UncontrolledProviderScope(
      container: container,
      child: SafeArea(top: false, child: FractionallySizedBox(
        heightFactor: .84, child: child,
      )),
    ),
  );
}

Future<void> openSourcePicker(BuildContext context, {required MusicItem item}) =>
    _openPlayerSheet(context, _SourcePicker(seed: item));

Future<void> openQualityPicker(BuildContext context) =>
    _openPlayerSheet(context, const _QualityPicker());

class _SheetBody extends StatelessWidget {
  const _SheetBody({required this.title, required this.child, this.clampOnIos = false});
  final String title;
  final Widget child;
  final bool clampOnIos;
  @override
  Widget build(BuildContext context) => Column(children: [
    Padding(padding: const EdgeInsetsDirectional.fromSTEB(BrandSpace.lg, BrandSpace.sm, BrandSpace.sm, BrandSpace.sm),
      child: Row(children: [
        Expanded(child: Semantics(header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleLarge))),
        IconButton(key: const Key('close-player-sheet'),
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          onPressed: () => Navigator.of(context).pop(), icon: const Icon(AppIcons.x)),
      ])),
    const Divider(),
    Expanded(child: SingleChildScrollView(
      primary: clampOnIos ? false : null,
      physics: clampOnIos && Theme.of(context).platform == TargetPlatform.iOS
          ? const ClampingScrollPhysics()
          : null,
      padding: const EdgeInsets.all(BrandSpace.lg), child: child,
    )),
  ]);
}

class _SourcePicker extends ConsumerStatefulWidget {
  const _SourcePicker({required this.seed});
  final MusicItem seed;
  @override
  ConsumerState<_SourcePicker> createState() => _SourcePickerState();
}

class _SourcePickerState extends ConsumerState<_SourcePicker> {
  final _order = <String>[];
  DetailEntry? _entry;

  @override
  void initState() {
    super.initState();
    final playback = ref.read(playbackControllerProvider).request;
    if (playback?.possible == true && identical(widget.seed, playback?.item)) return;
    final online = withoutAttachedAudio(widget.seed);
    final policy = ref.read(providerPolicyControllerProvider);
    if (!widget.seed.links.containsKey(localTrackProvider) ||
        online.links.keys.any(policy.enabled.contains)) {
      _entry = ref.read(playbackDiscoveryEntryProvider)?.call(online);
    }
    _entry?.addPlaybackListener(_update);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(playbackControllerProvider.notifier)
            .refreshAttachedSources(widget.seed);
      }
    });
  }

  void _update() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _entry?.removePlaybackListener(_update);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final attachments = ref.watch(localTrackAttachmentsProvider).asData?.value;
    final seed = attachments == null ? widget.seed : withAttachedAudio(widget.seed, attachments);
    final view = ref.watch(playbackControllerProvider);
    final discovery = ref.watch(playbackDiscoveryProvider);
    final policy = ref.watch(providerPolicyControllerProvider);
    final l = AppLocalizations.of(context)!;
    final controller = ref.read(playbackControllerProvider.notifier);
    final request = view.request;
    final resolved = discovery.item;
    final same = resolved != null && (identical(seed, resolved) ||
        samePlaybackRecording(seed, resolved, policy));
    final seedIsPlaying = request != null &&
        (identical(seed, request.item) ||
            samePlaybackRecording(seed, request.item, policy));
    final selectedCandidate = seedIsPlaying && request.possible &&
        discovery.possibleSources.any((source) =>
            source.provider == request.source.provider && source.url == request.source.url);
    final detail = _entry?.visibleItem;
    final detailMatches = detail != null && samePlaybackRecording(seed, detail, policy) &&
        (!seedIsPlaying || matchesPlaybackRow(detail, request));
    final PlaybackDiscoveryView current;
    if (selectedCandidate || same && (!seedIsPlaying || discovery.matches(request))) {
      current = discovery;
    } else {
      current = PlaybackDiscoveryView(
        item: detailMatches
            ? (identical(withoutAttachedAudio(seed), seed)
                ? detail
                : mergeAttachedTrackDiscovery(seed, detail))
            : seedIsPlaying ? request.item : seed,
        running: _entry?.loading ?? false,
        possibleSources: _entry?.possibleSources ?? const [],
      );
    }
    final original = current.item!;
    final item = attachments == null ? original : withAttachedAudio(original, attachments);
    final sources = identical(original, item) ? current : PlaybackDiscoveryView(
      item: item, running: current.running, finding: current.finding,
      exhausted: current.exhausted, possibleSources: current.possibleSources,
    );
    for (final provider in [localTrackProvider, ...policy.priority].where(item.links.containsKey)) {
      if (!_order.contains(provider)) _order.add(provider);
    }
    return _SheetBody(title: l.sourceSelection, child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(item.name, style: Theme.of(context).textTheme.titleMedium),
        if (item.artists.isNotEmpty) Text(item.artists.join(', ')),
        const SizedBox(height: BrandSpace.md),
        if (!current.matches(request) && !current.running && !current.exhausted &&
            selectPlaybackSource(item, policy) == null && canDiscoverPlayback(item, policy))
          FilledButton.tonalIcon(icon: const Icon(AppIcons.search),
              label: Text(l.findPlayableSource),
              onPressed: () => controller.playTrack(item)),
        SourceDiscoveryPanel(discovery: sources, playback: view,
            controller: controller, allowStart: true, sourceOrder: List.unmodifiable(_order)),
      ],
    ));
  }
}

class _QualityPicker extends ConsumerWidget {
  const _QualityPicker();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Playback position and buffering ticks do not change the quality list.
    final view = ref.watch(playbackControllerProvider.select((state) => (
      request: state.request,
      quality: state.quality,
      qualities: state.qualities,
      pendingQuality: state.pendingQuality,
      phase: state.phase,
      loading: state.loading,
      ready: state.snapshot.ready,
      switchingQuality: state.switchingQuality,
      switchingSource: state.switchingSource,
      recovering: state.recovering,
      qualitySwitchFailed: state.qualitySwitchFailed,
      rejectedQuality: state.rejectedQuality,
      rejectedSource: state.rejectedSource,
      sourceIssue: state.sourceIssue,
    )));
    final controller = ref.read(playbackControllerProvider.notifier);
    final l = AppLocalizations.of(context)!;
    final current = view.quality;
    final request = view.request;
    final attachments = ref.watch(localTrackAttachmentsProvider).asData?.value ?? const <String,String>{};
    final target = request == null ? null : qualityDownloadTargetFor(request);
    final anchors = target != null ? attachmentAnchors(target.item)
        : request == null || request.possible ? const <LibraryReference>[]
        : attachmentAnchors(request.item);
    final onlineAnchor = target?.anchor;
    String linkedLabel(AttachmentQualitySlot slot) => [
      providerNames[slot.provider] ?? slot.provider,
      playbackQualityLabel(context, PlaybackQuality(
        mode: slot.mode == 'video' ? PlaybackMode.video : PlaybackMode.audio,
        codec: slot.codec, bitrate: slot.bitrate, height: slot.height, hls: slot.isHls, renditionId: slot.renditionId, distinguishRendition: slot.renditionId != null,
      )),
    ].join(' · ');
    final enabled = view.phase == PlaybackPhase.active && !view.switchingQuality &&
        !view.switchingSource && !view.recovering;
    Widget qualityRow(PlaybackQuality quality) {
      final selected = identical(current, quality) && view.ready &&
          view.phase == PlaybackPhase.active;
      final slot = onlineAnchor == null || !quality.downloadEligible ? null : AttachmentQualitySlot(
        onlineAnchor.provider, onlineAnchor.url, quality.mode.name,
        quality.codec, quality.bitrate, quality.height, renditionId: quality.renditionId,
      );
      final anchor = slot == null ? null :
          anchors.where((a) => attachments.containsKey(attachmentQualityKey(a.key, slot.id))).firstOrNull ??
          anchors.where((a) => attachments.containsKey(a.key)).firstOrNull ?? onlineAnchor;
      final downloaded = slot == null || anchor == null ? null :
          attachments[attachmentQualityKey(anchor.key, slot.id)];
      final links = quality.localReference == null || request == null ? const <AttachmentQualitySlot>[] :
          qualitySlotsForFile(request.item, attachments, quality.localReference!);
      return ListTile(
        key: ObjectKey(quality),
        title: Text(playbackQualityLabel(context, quality)),
        subtitle: links.isNotEmpty ? Text(links.map((s) => l.qualityDownloadLinked(linkedLabel(s))).join('\n'))
            : downloaded != null ? Text(l.qualityDownloadAvailable) : null,
        selected: selected,
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (selected) const Icon(AppIcons.checkCircle),
          if (downloaded != null && request != null && target?.separate != true)
            IconButton(icon: const Icon(AppIcons.localAudio),
              tooltip: l.qualityDownloadAvailable,
              onPressed: () => controller.switchSource(localTrackProvider, downloaded)),
          if (slot != null && anchor != null && request != null && target != null)
            IconButton(key: ValueKey(('download-quality', slot.id)),
              tooltip: l.qualityDownload,
              icon: const Icon(AppIcons.downloadSimple),
              onPressed: () => openQualityDownload(context, item: target.item,
                anchor: anchor, slot: slot, label: linkedLabel(slot),
                separateVersion: target.separate,
                initialLink: controller.extractedLinkForQuality(request, quality)?.toString())),
        ]),
        onTap: enabled && !identical(current, quality)
            ? () => controller.switchQuality(quality) : null,
      );
    }

    final audio = view.qualities.where((q) => q.mode == PlaybackMode.audio).toList();
    final video = view.qualities.where((q) => q.mode == PlaybackMode.video).toList();
    return _SheetBody(title: l.quality, clampOnIos: true, child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (current != null) Text(view.loading
            ? l.qualityTarget(playbackQualityLabel(context, current))
            : l.qualityCurrent(playbackQualityLabel(context, current))),
        if (view.pendingQuality case final PlaybackQuality target)
          Text(l.qualityTarget(playbackQualityLabel(context, target))),
        CatalogProgress(active: view.switchingQuality),
        if (view.qualitySwitchFailed) Text(l.couldNotSwitchQuality),
        if (view.rejectedQuality case final quality?)
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.sourceTimelineMismatch),
            TextButton(onPressed: enabled ? () => controller.switchQuality(quality, restart: true) : null,
              child: Text(l.sourceRestart)),
          ]),
        if (view.rejectedSource case final source? when source.provider == localTrackProvider &&
            request != null && view.sourceIssue == SourceSwitchIssue.timelineMismatch &&
            localQualityReferences(request.item, attachments).contains(source.url))
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.sourceTimelineMismatch),
            TextButton(onPressed: enabled ? () => controller.switchSource(source.provider, source.url, restart: true) : null,
              child: Text(l.sourceRestart)),
          ]),
        if (anchors.any((a) => attachments.containsKey(a.key)))
          Align(alignment: AlignmentDirectional.centerStart, child: TextButton.icon(
            onPressed: () => openOfflineStorageManager(context, anchors: anchors.map((a) => a.key).toSet()),
            icon: const Icon(AppIcons.database), label: Text(l.offlineStorageTitle),
          )),
        const SizedBox(height: BrandSpace.md),
        for (final (title, icon, choices) in [
          (l.qualityMusic, AppIcons.headphones, audio),
          (l.video, AppIcons.videoCamera, video),
        ]) ...[
          Row(children: [Icon(icon), const SizedBox(width: BrandSpace.sm),
            Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium))]),
          if (choices.isEmpty && icon == AppIcons.videoCamera) Text(l.noCompatibleVideo),
          for (final quality in choices) qualityRow(quality),
          const SizedBox(height: BrandSpace.md),
        ],
      ],
    ));
  }
}
