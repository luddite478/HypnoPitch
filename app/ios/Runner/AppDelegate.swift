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
    if let controller = window?.rootViewController as? FlutterViewController {
      videoExportChannelHandler = VideoExportChannelHandler(
        messenger: controller.binaryMessenger
      )
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
