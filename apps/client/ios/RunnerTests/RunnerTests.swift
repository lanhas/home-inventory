#if targetEnvironment(simulator)
import UIKit
import WebKit
import XCTest

final class RunnerTests: XCTestCase {
  // React renders <main> only after the embedded app receives its first
  // inventory snapshot from Dart. Never read item names or pairing data.
  @MainActor
  private func waitForInventory() async throws -> WKWebView {
    let ready = """
      !window.__jiayouPreviousDocument &&
      typeof window.__jiayouReceive === 'function' &&
      !!document.querySelector('#root main')
      """
    for _ in 0..<300 {
      let roots = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap { $0.windows }
        .compactMap { $0.rootViewController?.viewIfLoaded }
      if let web = roots.flatMap({ $0.subviews }).compactMap({ $0 as? WKWebView }).first,
         let loaded = try? await web.evaluateJavaScript(ready) as? Bool, loaded {
        return web
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    throw NSError(domain: "RunnerTests", code: 1, userInfo: [
      NSLocalizedDescriptionKey: "No embedded inventory page received a snapshot within 30 seconds"
    ])
  }

  @MainActor
  func testInventoryStartsAndRestoresAfterWebContentTerminationCallback() async throws {
    let web = try await waitForInventory()
    XCTAssertFalse(web.configuration.websiteDataStore.isPersistent)
    // Drive the delegate callback, not a real OS memory-pressure event.
    // The marker prevents the old document from satisfying the second check.
    _ = try await web.evaluateJavaScript("window.__jiayouPreviousDocument = true")
    let delegate = try XCTUnwrap(web.navigationDelegate)
    delegate.webViewWebContentProcessDidTerminate?(web)
    let restored = try await waitForInventory()
    XCTAssertTrue(restored === web)
  }
}
#endif
