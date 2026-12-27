// Small AppKit runner for Apple Silicon Macs with Command Line Tools only.
// The standard Xcode Runner remains the primary signed-distribution target.
import Cocoa
import FlutterMacOS

@MainActor final class LocalDelegate: FlutterAppDelegate {
    var window: NSWindow?
    private let installer = UpdateInstaller()
    private var updates: FlutterMethodChannel?
    private var web: InventoryWebView?

    @objc private func checkForUpdates(_ sender: Any?) {
        updates?.invokeMethod("check", arguments: nil)
        window?.makeKeyAndOrderFront(nil)
    }

    override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func configure() {
        let app = NSApplication.shared
        let controller = FlutterViewController()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1160, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        self.window = window
        mainFlutterWindow = window
        window.title = "家有"
        window.isReleasedWhenClosed = false
        // AppKit adopts a new controller's initially empty view size.
        // Restore the intended frame before applying any saved user size.
        let initialFrame = window.frame
        window.contentViewController = controller
        window.setFrame(initialFrame, display: false)
        window.minSize = NSSize(width: 360, height: 480)
        RegisterGeneratedPlugins(registry: controller)

        #if SMOKE_TEST
        // A hidden window never receives viewWillAppear. Start the engine
        // explicitly so the headless test executes the Dart entry point.
        app.setActivationPolicy(.accessory)
        _ = controller.engine.run(withEntrypoint: nil)
        window.orderOut(nil)
        #else
        app.setActivationPolicy(.regular)
        web = InventoryWebView(messenger: controller.engine.binaryMessenger) { [weak controller] in
            controller?.view
        }
        let channel = FlutterMethodChannel(name: "app.jiayou/updates",
                                           binaryMessenger: controller.engine.binaryMessenger)
        channel.setMethodCallHandler { [installer] call, result in
            guard call.method == "install", let fields = call.arguments as? [String: Any] else {
                result(FlutterMethodNotImplemented)
                return
            }
            installer.install(fields) { message in
                if let message = message {
                    result(FlutterError(code: "install_failed", message: message, details: nil))
                } else {
                    result(nil)
                }
            }
        }
        updates = channel
        let bar = NSMenu()
        func submenu(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: name)
            bar.addItem(item)
            item.submenu = menu
            return menu
        }
        let main = submenu("家有")
        main.addItem(withTitle: "关于家有", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        main.addItem(withTitle: "检查更新…", action: #selector(checkForUpdates(_:)), keyEquivalent: "").target = self
        main.addItem(.separator())
        main.addItem(withTitle: "隐藏家有", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        main.addItem(withTitle: "退出家有", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = submenu("编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let windows = submenu("窗口")
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windows.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.windowsMenu = windows
        app.mainMenu = bar
        applicationMenu = main
        window.center()
        window.setFrameAutosaveName("HomeInventoryMainWindow")
        if window.frame.width < 360 || window.frame.height < 480 {
            window.setFrame(initialFrame, display: false)
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        #endif
    }
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = LocalDelegate()
    application.delegate = delegate
    delegate.configure()
    withExtendedLifetime(delegate) { application.run() }
}
