import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/diagnostics/debug_diagnostics.dart';
import '../domain/listening_event.dart';
import '../domain/listening_history_repository.dart';
import 'listening_recorder.dart';

final listeningHistoryRepositoryProvider = Provider<ListeningHistoryRepository?>((ref) => null);

final listeningHistoryProvider = StreamProvider<ListeningHistory?>((ref) {
  final repository = ref.watch(listeningHistoryRepositoryProvider);
  return repository?.watch() ?? Stream<ListeningHistory?>.value(null);
}, retry: (_, _) => null);

final listeningRecorderProvider = Provider<ListeningRecorder?>((ref) {
  final repository = ref.watch(listeningHistoryRepositoryProvider);
  if (repository == null) return null;
  return ListeningRecorder(repository, onError: (error, stack) {
    debugDiagnosticError('history.record', error, stack, category: 'history_storage_error');
  });
});

final listeningHistoryCommandsProvider = NotifierProvider<ListeningHistoryCommands, bool>(ListeningHistoryCommands.new);

class ListeningHistoryCommands extends Notifier<bool> {
  @override
  bool build() => false;

  Future<void> clear() async {
    if (state) return;
    final repository = ref.read(listeningHistoryRepositoryProvider);
    if (repository == null) return;
    state = true;
    try {
      await repository.clear();
    } finally {
      if (ref.mounted) state = false;
    }
  }
}
