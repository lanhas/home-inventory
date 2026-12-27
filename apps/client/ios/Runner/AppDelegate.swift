import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var web: InventoryWebView?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "JiayouUpdates") else { return }
    web = InventoryWebView(messenger: registrar.messenger()) { registrar.viewController?.view }
    let channel = FlutterMethodChannel(name: "app.jiayou/updates", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "openStore" else { result(FlutterMethodNotImplemented); return }
      guard let input = call.arguments as? String, let url = URL(string: input),
            url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
            url.host == "apps.apple.com" || url.host == "testflight.apple.com" else {
        result(FlutterError(code: "invalid_store_url", message: "更新地址无效", details: nil))
        return
      }
      UIApplication.shared.open(url, options: [:]) { opened in
        if opened { result(nil) }
        else { result(FlutterError(code: "open_failed", message: "无法打开更新页面", details: nil)) }
      }
    }
  }
}
