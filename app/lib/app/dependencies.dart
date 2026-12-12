import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';

/// The composition root supplies exactly one restored discovery session.
final discoveryProvider = Provider<Discovery>((ref) {
  throw StateError('Discovery must be supplied by the application bootstrap');
});
