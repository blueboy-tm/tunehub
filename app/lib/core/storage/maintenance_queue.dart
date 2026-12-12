/// Serializes cache maintenance and exposes a barrier to discovery requests.
/// The coordinator retains responsibility for deciding what to invalidate.
class MaintenanceQueue {
  Future<void>? _pending;
  Future<void>? get pending => _pending;

  Future<void> run(Future<void> Function() operation) {
    final previous = _pending;
    final task = previous == null
        ? operation()
        : previous.then((_) => operation());
    _pending = task;
    return task.whenComplete(() {
      if (identical(_pending, task)) _pending = null;
    });
  }
}
