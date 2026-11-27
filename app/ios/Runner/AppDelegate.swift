import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var videoExportChannelHandler: VideoExportChannelHandler?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    // Opt-in device regression check; never runs during a normal launch.
    if ProcessInfo.processInfo.environment["HP_MIC_OUTPUT_CHECK"] == "1" {
      DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
        _ = mic_recording_run_output_check()
      }
    }
    if ProcessInfo.processInfo.environment["HP_MIC_NEURAL_CHECK"] == "1" {
      DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
        _ = mic_recording_run_neural_check()
      }
    }
    if let controller = window?.rootViewController as? FlutterViewController {
      videoExportChannelHandler = VideoExportChannelHandler(
        messenger: controller.binaryMessenger
      )
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
