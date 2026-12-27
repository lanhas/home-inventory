import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var web: InventoryWebView?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    web = InventoryWebView(messenger: flutterViewController.engine.binaryMessenger) { [weak flutterViewController] in
      flutterViewController?.view
    }

    super.awakeFromNib()
    self.title = "家有"
  }
}
