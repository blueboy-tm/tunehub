import 'package:flutter/services.dart';
import 'package:tunehub_ytdlp/tunehub_ytdlp.dart';

typedef IosEngineStatus = ({
  RuntimeVersions? versions,
  String? applicationBuild,
  String? jscAdapterVersion,
});

class IosEngineInventory {
  const IosEngineInventory();

  static const _channel = MethodChannel('dev.tunehub/ios_engine_inventory');

  Future<IosEngineStatus> read() async {
    try {
      final report = await _channel.invokeMapMethod<String, Object?>('status');
      final ytDlp = report?['ytDlp'];
      final ejs = report?['ejs'];
      final python = report?['python'];
      final jscAdapter = report?['jscAdapter'];
      final build = report?['applicationBuild'];
      return (
        applicationBuild: build is String ? build : null,
        jscAdapterVersion: jscAdapter is String ? jscAdapter : null,
        versions:
            ytDlp is String &&
                ejs is String &&
                python is String &&
                jscAdapter is String
            ? (
                ytDlp: ytDlp,
                ejs: ejs,
                python: python,
                quickJs: null,
                deno: null,
              )
            : null,
      );
    } on PlatformException {
      return (versions: null, applicationBuild: null, jscAdapterVersion: null);
    } on MissingPluginException {
      return (versions: null, applicationBuild: null, jscAdapterVersion: null);
    }
  }
}
