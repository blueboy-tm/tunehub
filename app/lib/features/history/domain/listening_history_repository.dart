import 'listening_event.dart';

abstract interface class ListeningHistoryRepository {
  /// Increments synchronously when clear is requested. Old in-flight sessions
  /// and queued checkpoints may never recreate cleared history.
  int get revision;
  Future<ListeningHistory> read();
  Stream<ListeningHistory> watch();
  Future<void> record(ListeningEvent event, {required int revision});
  Future<void> clear();
}
