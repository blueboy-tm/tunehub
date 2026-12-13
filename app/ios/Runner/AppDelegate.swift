import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  // Method-channel handlers run on the main thread; only one extraction may be queued.
  private var extractionBusy = false
  private let pythonQueue = DispatchQueue(label: "dev.tunehub.python")

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TuneHubExtraction") {
      let extraction = FlutterMethodChannel(name: "dev.tunehub/media_extraction", binaryMessenger: registrar.messenger())
      extraction.setMethodCallHandler { [weak self] call, result in
        guard call.method == "extract" else {
          result(FlutterMethodNotImplemented)
          return
        }
        guard let self = self else {
          result(FlutterError(code: "engine_failed", message: nil, details: nil))
          return
        }
        guard let args = call.arguments as? [String: Any],
              let url = args["url"] as? String, !url.isEmpty, url.utf8.count <= 16384 else {
          result(FlutterError(code: "unsupported_source", message: nil, details: nil))
          return
        }
        guard args["cookieFile"] == nil else {
          result(FlutterError(code: "cookies_not_supported", message: nil, details: nil))
          return
        }
        guard !self.extractionBusy else {
          result(FlutterError(code: "busy", message: nil, details: nil))
          return
        }
        self.extractionBusy = true
        self.pythonQueue.async {
          let report = autoreleasepool { THPythonExtract(url) }
          DispatchQueue.main.async {
            self.extractionBusy = false
            result(report)
          }
        }
      }
    }
#if DEBUG
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TuneHubPythonSmoke") else { return }
    let channel = FlutterMethodChannel(name: "dev.tunehub/python_smoke", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [pythonQueue] call, result in
      guard ["smoke", "httpsSmoke", "soundcloudSmoke", "quickjsSmoke", "pythonQuickjsSmoke", "ejsSmoke"].contains(call.method) else {
        result(FlutterMethodNotImplemented)
        return
      }
      let method = call.method
      pythonQueue.async {
        let report: String
        switch method {
        case "ejsSmoke": report = THPythonEJSSmoke()
        case "pythonQuickjsSmoke": report = THPythonQuickJSSmoke()
        case "quickjsSmoke": report = THQuickJSSmoke()
        case "soundcloudSmoke": report = THPythonSoundCloudSmoke()
        case "httpsSmoke": report = THPythonHTTPSSmoke()
        default: report = THPythonSmoke()
        }
        DispatchQueue.main.async { result(report) }
      }
    }
#endif
  }
}
