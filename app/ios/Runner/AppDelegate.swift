import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  // Method-channel handlers run on the main thread; only one extraction may be queued.
  private var extractionBusy = false
  private let pythonQueue = DispatchQueue(label: "dev.tunehub.python")
  private var engineInventory: [String: String]?

  private final class PlaybackStartupAttempt {
    let id: Int
    var task: UIBackgroundTaskIdentifier = .invalid

    init(id: Int) { self.id = id }
  }

  // Accessed only on the main thread.
  private var playbackStartup: PlaybackStartupAttempt?
  private var playbackStartupChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TuneHubLocalAudio") {
      let localAudio = FlutterMethodChannel(
        name: "dev.tunehub/local_audio", binaryMessenger: registrar.messenger()
      )
      localAudio.setMethodCallHandler { call, result in
        guard call.method == "validateMP3" else {
          result(FlutterMethodNotImplemented)
          return
        }
        guard let path = call.arguments as? String,
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
          result(false)
          return
        }
        let root = support.appendingPathComponent("imported-audio").resolvingSymlinksInPath()
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let parent = file.deletingLastPathComponent()
        guard file.lastPathComponent == "incoming.mp3",
              parent.lastPathComponent.hasPrefix(".incoming-"),
              parent.deletingLastPathComponent().path == root.path else {
          result(false)
          return
        }
        Task { @MainActor in
          do {
            let asset = AVURLAsset(url: file)
            let protected = try await asset.load(.hasProtectedContent)
            guard !protected else {
              result(false)
              return
            }
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard !tracks.isEmpty else {
              result(false)
              return
            }
            let audio = try AVAudioFile(forReading: file)
            result(audio.length > 0 &&
                   audio.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEGLayer3)
          } catch {
            result(false)
          }
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TuneHubPlaybackStartup") {
      let startup = FlutterMethodChannel(
        name: "dev.tunehub/playback_startup", binaryMessenger: registrar.messenger()
      )
      playbackStartupChannel = startup
      startup.setMethodCallHandler { [weak self] call, result in
        // Flutter dispatches this handler on the platform thread by default.
        if Thread.isMainThread {
          guard let self = self else {
            result(call.method == "begin" ? false : nil)
            return
          }
          self.handlePlaybackStartup(call, result)
        } else {
          DispatchQueue.main.async { [weak self] in
            guard let self = self else {
              result(call.method == "begin" ? false : nil)
              return
            }
            self.handlePlaybackStartup(call, result)
          }
        }
      }
    }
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
      let inventory = FlutterMethodChannel(name: "dev.tunehub/ios_engine_inventory", binaryMessenger: registrar.messenger())
      inventory.setMethodCallHandler { [weak self] call, result in
        guard call.method == "status" else {
          result(FlutterMethodNotImplemented)
          return
        }
        guard let self = self else {
          result(FlutterError(code: "engine_failed", message: nil, details: nil))
          return
        }
        self.pythonQueue.async {
          let report = autoreleasepool { self.readEngineInventory() }
          DispatchQueue.main.async { result(report) }
        }
      }
    }
#if DEBUG
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TuneHubPythonSmoke") else { return }
    let channel = FlutterMethodChannel(name: "dev.tunehub/python_smoke", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [pythonQueue] call, result in
      guard ["smoke", "httpsSmoke", "soundcloudSmoke", "jscSmoke", "ejsSmoke"].contains(call.method) else {
        result(FlutterMethodNotImplemented)
        return
      }
      let method = call.method
      pythonQueue.async {
        let report: String
        switch method {
        case "ejsSmoke": report = THPythonEJSSmoke()
        case "jscSmoke": report = THPythonJSCSmoke()
        case "soundcloudSmoke": report = THPythonSoundCloudSmoke()
        case "httpsSmoke": report = THPythonHTTPSSmoke()
        default: report = THPythonSmoke()
        }
        DispatchQueue.main.async { result(report) }
      }
    }
#endif
  }

  private func handlePlaybackStartup(_ call: FlutterMethodCall, _ result: FlutterResult) {
    switch call.method {
    case "begin":
      guard let id = call.arguments as? Int else {
        result(false)
        return
      }
      result(beginPlaybackStartup(id: id))
    case "end":
      if let id = call.arguments as? Int,
         let current = playbackStartup, current.id == id {
        endPlaybackStartup(current)
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func beginPlaybackStartup(id: Int) -> Bool {
    if let current = playbackStartup {
      if current.id == id { return current.task != .invalid }
      endPlaybackStartup(current)
    }

    let attempt = PlaybackStartupAttempt(id: id)
    playbackStartup = attempt
    let task = UIApplication.shared.beginBackgroundTask(withName: "TuneHub playback startup") {
      [weak self, weak attempt] in
      // UIKit calls this on the main thread. Release before notifying Dart.
      guard let self = self, let attempt = attempt, self.playbackStartup === attempt else { return }
      self.endPlaybackStartup(attempt)
      self.playbackStartupChannel?.invokeMethod("expired", arguments: attempt.id)
    }

    // A synchronous expiration must not leave the returned UIKit task alive.
    guard playbackStartup === attempt else {
      if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
      return false
    }
    guard task != .invalid else {
      playbackStartup = nil
      return false
    }
    attempt.task = task
    return true
  }

  private func endPlaybackStartup(_ attempt: PlaybackStartupAttempt) {
    guard playbackStartup === attempt else { return }
    playbackStartup = nil
    let task = attempt.task
    attempt.task = .invalid
    if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
  }

  // Called on pythonQueue. Cache the immutable build's observed versions.
  private func readEngineInventory() -> [String: String] {
    if let engineInventory { return engineInventory }
    var report: [String: String] = [:]
    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
       let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
      report["applicationBuild"] = "\(version) (\(build))"
    }
    let data = Data(THPythonEngineInventory().utf8)
    guard let observed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          observed["ok"] as? Bool == true else { return report }
    for key in ["ytDlp", "ejs", "python", "jscAdapter"] {
      report[key] = observed[key] as? String
    }
    engineInventory = report
    return report
  }
}
