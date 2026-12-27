// Builds only inside scripts/sparkle_smoke.py. Never opens inventory or Keychain.
import Cocoa

@main
struct UpdateSmoke {
    static func main() {
        let bundle = Bundle.main
        guard bundle.bundleIdentifier == "app.jiayou.homeInventory.updatetest",
              let nonce = bundle.infoDictionary?["TestNonce"] as? String
        else { exit(1) }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let marker = caches.appendingPathComponent("restart-" + nonce)
        func mark(_ text: String) {
            try! FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
            try! Data(text.utf8).write(to: marker, options: .atomic)
        }
        if bundle.infoDictionary?["CFBundleVersion"] as? String == "4" {
            guard (try? String(contentsOf: marker, encoding: .utf8)) == "signature rejected"
            else { exit(2) }
            mark("relaunched " + bundle.bundlePath)
            exit(0)
        }

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let installer = UpdateInstaller()
        let package = bundle.url(forResource: "Payload", withExtension: "zip")!
        let fields: [String: Any] = [
            "archive": package.path, "version": "0.3.1", "build": 4,
            "signature": bundle.infoDictionary!["TestSignature"]!
        ]
        DispatchQueue.main.async {
            var invalid = fields
            invalid["signature"] = Data(repeating: 0, count: 64).base64EncodedString()
            installer.install(invalid) { error in
                guard error?.contains("签名") == true else { exit(3) }
                mark("signature rejected")
                installer.install(fields) { message in
                    if let message = message {
                        FileHandle.standardError.write(Data(message.utf8))
                        exit(4)
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { exit(5) }
        withExtendedLifetime(installer) { application.run() }
    }
}
