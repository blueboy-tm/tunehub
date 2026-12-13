import 'package:flutter/services.dart';

import 'embedded_ytdlp_backend.dart';

/// Android platform binding for the shared embedded engine protocol.
class AndroidYtDlpBackend extends EmbeddedYtDlpBackend {
  AndroidYtDlpBackend({
    super.channel = const MethodChannel('dev.tunehub/media_extraction'),
    super.timeout = const Duration(seconds: 60),
  });
}
