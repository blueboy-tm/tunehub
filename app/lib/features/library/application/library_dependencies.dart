import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/library_repository.dart';

/// The application composition root supplies the independent personal store.
final libraryRepositoryProvider = Provider<LibraryRepository>((ref) {
  throw StateError('Library repository must be supplied by bootstrap');
});
