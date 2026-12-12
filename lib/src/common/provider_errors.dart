import 'dart:async';

/// Preserve useful adapter errors without exposing raw request details.
String safeError(Object e)=>e is StateError?e.message.toString():e is TimeoutException?'timeout':e.runtimeType.toString();
