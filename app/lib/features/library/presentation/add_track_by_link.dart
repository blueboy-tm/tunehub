import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/theme/app_icons.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../application/import_track_link.dart';
import '../domain/pasted_track_link.dart';
import 'add_to_collection.dart';

Future<void> showAddTrackByLink(
  BuildContext context,
  WidgetRef ref, {
  int? initialPlaylistId,
}) async {
  final result = await showDialog<(MusicItem, String)>(
    context: context,
    builder: (_) => const _TrackLinkDialog(),
  );
  if (!context.mounted || result == null) return;
  await openAddToCollection(
    context,
    ref,
    result.$1,
    preferredProvider: result.$2,
    initialPlaylistId: initialPlaylistId,
    showResolvedSources: true,
  );
}

class _TrackLinkDialog extends ConsumerStatefulWidget {
  const _TrackLinkDialog();

  @override
  ConsumerState<_TrackLinkDialog> createState() => _TrackLinkDialogState();
}

class _TrackLinkDialogState extends ConsumerState<_TrackLinkDialog> {
  final _link = TextEditingController();
  CancellationToken? _pending;
  String? _error;

  @override
  void dispose() {
    _pending?.cancel();
    _link.dispose();
    super.dispose();
  }

  Future<void> _find() async {
    if (_pending != null) return;
    final l = AppLocalizations.of(context)!;
    final reference = parsePastedTrackLink(_link.text);
    if (reference == null) {
      setState(() => _error = l.trackLinkInvalid);
      return;
    }
    if (!ref
        .read(providerPolicyControllerProvider)
        .enabled
        .contains(reference.provider)) {
      setState(() => _error = l.trackLinkDisabled);
      return;
    }
    final cancellation = CancellationToken();
    setState(() {
      _pending = cancellation;
      _error = null;
    });
    FocusManager.instance.primaryFocus?.unfocus();
    MusicItem? item;
    try {
      item = await ref.read(importTrackLinkProvider)(reference, cancellation);
    } on Exception {
      // Display a localized retry rather than exposing provider errors/URLs.
    } on StateError {
      // A changed provider session can close the in-flight engine.
    }
    if (!mounted ||
        cancellation.isCancelled ||
        !identical(_pending, cancellation)) {
      return;
    }
    if (item == null || item.links[reference.provider] != reference.url) {
      setState(() {
        _pending = null;
        _error = l.trackLinkUnavailable;
      });
      return;
    }
    Navigator.of(context).pop((item, reference.provider));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final busy = _pending != null;
    return AlertDialog(
      title: Text(l.trackLinkAdd),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l.trackLinkHint),
          const SizedBox(height: 12),
          TextField(
            key: const Key('track-url-input'),
            controller: _link,
            enabled: !busy,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.search,
            autocorrect: false,
            enableSuggestions: false,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              labelText: l.trackLinkField,
              prefixIcon: const Icon(AppIcons.link),
              errorText: _error,
              errorMaxLines: 3,
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (_) => _find(),
          ),
          if (busy) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            _pending?.cancel();
            Navigator.of(context).pop();
          },
          child: Text(l.playlistCancel),
        ),
        FilledButton(
          key: const Key('track-url-resolve'),
          onPressed: busy ? null : _find,
          child: Text(l.trackLinkResolve),
        ),
      ],
    );
  }
}
