import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/library_repository.dart';

/// The application composition root supplies the independent personal store.
/// Isolated feature harnesses without a library expose no save controls.
final libraryRepositoryProvider = Provider<LibraryRepository?>((ref) => null);
