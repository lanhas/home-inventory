// Shared embedded TypeScript application. The Dart host remains the only
// interface to SQLite, the file picker, Keychain and the paired home server.
import WebKit
#if os(iOS)
import Flutter
import UIKit
typealias HostView = UIView
#else
import Cocoa
import FlutterMacOS
typealias HostView = NSView
#endif

@MainActor
final class InventoryWebView: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let channel: FlutterMethodChannel
    private let host: () -> HostView?
    private weak var page: WKWebView?
    private var loading: FlutterResult?
    private var allowInitialDocument = false
    private var html: String?

    init(messenger: FlutterBinaryMessenger, host: @escaping () -> HostView?) {
        self.host = host
        channel = FlutterMethodChannel(name: "app.jiayou/web", binaryMessenger: messenger)
        super.init()
        channel.setMethodCallHandler { [weak self] call, reply in
            guard let self = self, let text = call.arguments as? String else {
                reply(FlutterError(code: "web_argument", message: "界面消息格式错误", details: nil))
                return
            }
            switch call.method {
            case "mount": self.mount(text, reply: reply)
            case "deliver": self.deliver(text, reply: reply)
            default: reply(FlutterMethodNotImplemented)
            }
        }
    }

    private func mount(_ content: String, reply: @escaping FlutterResult) {
        guard loading == nil, !content.isEmpty, let parent = host() else {
            reply(FlutterError(code: "web_unavailable", message: "应用窗口尚未准备好", details: nil))
            return
        }
        page?.removeFromSuperview()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.add(self, name: "jiayou")
        let web = WKWebView(frame: parent.bounds, configuration: config)
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = false
        page = web
        #if os(iOS)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.keyboardDismissMode = .interactive
        web.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(web)
        let safe = parent.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            web.topAnchor.constraint(equalTo: safe.topAnchor),
            web.bottomAnchor.constraint(equalTo: parent.keyboardLayoutGuide.topAnchor),
        ])
        #else
        web.autoresizingMask = [.width, .height]
        parent.addSubview(web, positioned: .above, relativeTo: nil)
        parent.window?.makeFirstResponder(web)
        #endif
        loading = reply
        html = content
        allowInitialDocument = true
        web.loadHTMLString(content, baseURL: nil)
    }

    private func deliver(_ text: String, reply: @escaping FlutterResult) {
        guard let web = page else {
            reply(FlutterError(code: "web_not_ready", message: "界面尚未加载", details: nil))
            return
        }
        // Never interpolate inventory values or user input into executable JS.
        // The argument crosses as a structured value in the main frame only.
        web.callAsyncJavaScript("window.__jiayouReceive(payload);",
                                arguments: ["payload": text], in: nil, in: .page) { result in
            switch result {
            case .success: reply(nil)
            case .failure:
                reply(FlutterError(code: "web_delivery", message: "无法传递界面消息", details: nil))
            }
        }
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let web = page, message.webView === web,
              message.name == "jiayou", message.frameInfo.isMainFrame,
              let text = message.body as? String else { return }
        channel.invokeMethod("message", arguments: text)
    }

    // A local loadHTMLString main document is the only permitted navigation.
    // The bundled document also carries a CSP for all subresource requests.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard webView === page, allowInitialDocument, action.targetFrame?.isMainFrame == true,
              action.navigationType == .other, action.request.url?.absoluteString == "about:blank"
        else {
            decisionHandler(.cancel)
            return
        }
        allowInitialDocument = false
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === page else { return }
        let reply = loading
        loading = nil
        reply?(nil)
    }

    private func failed(_ web: WKWebView) {
        guard web === page else { return }
        web.removeFromSuperview()
        page = nil
        html = nil
        let reply = loading
        loading = nil
        reply?(FlutterError(code: "web_load", message: "界面加载失败，请重试", details: nil))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        failed(webView)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // iOS can reclaim a background page. Only restore the trusted bundle.
        guard webView === page, let content = html else { return }
        allowInitialDocument = true
        webView.loadHTMLString(content, baseURL: nil)
    }
}
