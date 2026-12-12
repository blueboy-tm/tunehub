import 'model.dart';

/// Metadata sufficiency predicate shared by catalog and YouTube adapters.
bool hasVideoMetadata(Hit h)=>h.title.trim().isNotEmpty&&(h.durationMs??0)>0;
