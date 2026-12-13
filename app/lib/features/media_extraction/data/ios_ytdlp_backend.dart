import 'package:flutter/services.dart';

import 'embedded_ytdlp_backend.dart';

/// iOS platform binding for the shared embedded engine protocol.
class IosYtDlpBackend extends EmbeddedYtDlpBackend {
  IosYtDlpBackend({
    super.channel = const MethodChannel('dev.tunehub/media_extraction'),
    super.timeout = const Duration(seconds: 60),
  });
}
