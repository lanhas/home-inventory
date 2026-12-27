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

  @MainActor
  private func isolatedInventory() async throws -> WKWebView {
    let files = FileManager.default
    guard let documents = files.urls(for: .documentDirectory, in: .userDomainMask).first,
          let marker = try? files.attributesOfItem(
            atPath: documents.appendingPathComponent(".jiayou-isolated-test").path),
          marker[.type] as? FileAttributeType == .typeRegular,
          (marker[.size] as? NSNumber)?.intValue == 0 else {
      throw XCTSkip("Requires an explicitly marked, isolated simulator")
    }
    return try await waitForInventory()
  }

  @MainActor
  private func checkPendingScarf(_ web: WKWebView) async throws {
    let pending = """
      !document.querySelector('[role=dialog]') &&
      document.querySelector('.mobile-host .sync-label')?.title === '尚未配对 · 1 待同步' &&
      document.querySelectorAll('main .item').length === 1 &&
      document.querySelector('main .item b')?.textContent === 'CI围巾' &&
      document.querySelector('main .item small span')?.textContent === 'CI衣柜' &&
      document.querySelector('main .item .badge.pending')?.textContent === '待同步'
      """
    for _ in 0..<100 {
      if try await web.evaluateJavaScript(pending) as? Bool == true { return }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    XCTFail("Expected one offline CI scarf with its location and pending indicator")
  }

  @MainActor
  func testIsolatedOfflineAdd() async throws {
    let web = try await isolatedInventory()
    _ = try await web.callAsyncJavaScript("""
      const find = selector => document.querySelector(selector);
      const wait = async condition => {
        for (let i = 0; i < 100; i++) {
          if (condition()) return;
          await new Promise(resolve => setTimeout(resolve, 50));
        }
        throw new Error("Timed out waiting for React");
      };
      const requireEmpty = () => {
        if (find('.mobile-host .sync-label')?.title !== '尚未配对' || !find('main .ask-empty'))
          throw new Error("Refusing to write to a paired or nonempty inventory");
      };
      requireEmpty();
      find('.mobile-head [aria-label="检查更新"]').click();
      await wait(() => find('[role=dialog][aria-label="更新与续签"] .personal-update'));
      if (find('[role=dialog] input')) throw new Error("Unexpected authorization prompt");
      find('[role=dialog] [aria-label="关闭"]').click();
      await wait(() => !find('[role=dialog]'));
      find('.mobile-nav .central').click();
      await wait(() => find('#new-item'));
      // Use the native setter so React receives the same change as typed input.
      const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
      for (const [selector, value] of [['[required]', 'CI围巾'], ['[list=known-places]', 'CI衣柜']]) {
        const input = find('#new-item input' + selector);
        set.call(input, value);
        input.dispatchEvent(new Event('input', { bubbles: true }));
      }
      requireEmpty();
      find('button[form=new-item]').click();
      """, contentWorld: .page)
    try await checkPendingScarf(web)
  }

  @MainActor
  func testIsolatedOfflineReopen() async throws {
    let web = try await isolatedInventory()
    try await checkPendingScarf(web)
  }
}
#endif
