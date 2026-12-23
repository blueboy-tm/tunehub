import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/widgets/music_tiles.dart';
import '../../../shared/theme/app_icons.dart';
import '../application/for_you.dart';

/// Explicit discovery page: no network on opening or rebuilding Home. Chart
/// metadata is never silently promoted to a different playable recording.
class RecommendationsPage extends ConsumerStatefulWidget {
  const RecommendationsPage({super.key, required this.recentQueries});
  final List<String> recentQueries;
  @override
  ConsumerState<RecommendationsPage> createState() =>
      _RecommendationsPageState();
}

class _RecommendationsPageState extends ConsumerState<RecommendationsPage> {
  late final TextEditingController _country;
  bool _initialized = false;
  List<MusicItem>? _personal;
  MusicChart? _chart;
  bool _loadingPersonal = false, _loadingChart = false, _chartChecked = false;
  int _generation = 0;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      final code = View.of(context).platformDispatcher.locale.countryCode;
      _country = TextEditingController(text: code ?? PublicMusicCharts.global);
      _initialized = true;
    }
  }

  @override
  void dispose() {
    _generation++;
    _country.dispose();
    super.dispose();
  }

  Future<void> _forYou() async {
    final generation = ++_generation;
    setState(() {
      _loadingPersonal = true;
      _personal = null;
    });
    List<MusicItem> result = [];
    try {
      result = await ref.read(forYouLoaderProvider)(
        widget.recentQueries,
        () => !mounted || generation != _generation,
      );
    } catch (_) {}
    if (!mounted || generation != _generation) return;
    setState(() {
      _loadingPersonal = false;
      _personal = result;
    });
  }

  Future<void> _loadChart() async {
    if (_loadingChart) return;
    FocusScope.of(context).unfocus();
    final code = PublicMusicCharts.normalizeRegion(_country.text);
    if (code == null) {
      setState(() {
        _chart = null;
        _chartChecked = true;
      });
      return;
    }
    setState(() {
      _loadingChart = true;
      _chart = null;
      _chartChecked = false;
    });
    final data = await ref.read(publicChartsProvider).fetch(code);
    if (!mounted) return;
    setState(() {
      _loadingChart = false;
      _chartChecked = true;
      _chart = data;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final chart = _chart;
    return Scaffold(
      appBar: AppBar(title: Text(l.recommendationsTitle)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.all(16),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                Text(
                  l.recommendationsForYou,
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 8),
                Text(l.recommendationsForYouDescription),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: _loadingPersonal ? null : _forYou,
                      child: Text(l.recommendationsGenerate),
                    ),
                    if (_loadingPersonal || _personal != null)
                      TextButton(
                        onPressed: () {
                          _generation++;
                          setState(() {
                            _loadingPersonal = false;
                            _personal = null;
                          });
                        },
                        child: Text(l.clearSearch),
                      ),
                  ],
                ),
                if (_loadingPersonal) const LinearProgressIndicator(),
                if (_personal case final items?) ...[
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(l.recommendationsEmpty),
                    ),
                  for (final item in items) ItemTile(item: item, compact: true),
                ],
                const SizedBox(height: 24),
                const Divider(),
                const SizedBox(height: 16),
                Text(
                  l.recommendationsCharts,
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: 8),
                Text(l.recommendationsChartsDescription),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('chart-region'),
                  controller: _country,
                  enabled: !_loadingChart,
                  textCapitalization: TextCapitalization.characters,
                  decoration: InputDecoration(
                    labelText: l.recommendationsRegion,
                  ),
                  textInputAction: TextInputAction.search,
                  onTapOutside: (_) => FocusScope.of(context).unfocus(),
                  onSubmitted: (_) => _loadChart(),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final code in ['TR', 'IR', 'US', 'GLOBAL'])
                      OutlinedButton(
                        onPressed: _loadingChart
                            ? null
                            : () => setState(() => _country.text = code),
                        child: Text(code),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: _loadingChart ? null : _loadChart,
                  child: Text(l.recommendationsLoadChart),
                ),
                if (_loadingChart) const LinearProgressIndicator(),
                if (_chartChecked && chart == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(l.recommendationsChartUnavailable),
                  ),
                if (chart != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    chart.source == ChartSource.appleMusic
                        ? l.recommendationsAppleChart(chart.region)
                        : l.recommendationsListenBrainzChart,
                    style: theme.textTheme.titleMedium,
                  ),
                  if (chart.updated.isNotEmpty)
                    Text(l.recommendationsUpdated(chart.updated)),
                  for (final track in chart.items)
                    ListTile(
                      leading: Text(
                        MaterialLocalizations.of(
                          context,
                        ).formatDecimal(track.rank),
                      ),
                      title: Text(track.title),
                      subtitle: Text(track.artist),
                      onTap: () => Navigator.pop(
                        context,
                        '${track.title} ${track.artist}',
                      ),
                      trailing: track.page == null
                          ? null
                          : IconButton(
                              tooltip: l.recommendationsOpenSource,
                              onPressed: () => launchUrl(
                                track.page!,
                                mode: LaunchMode.externalApplication,
                              ),
                              icon: const Icon(AppIcons.arrowSquareOut),
                            ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
