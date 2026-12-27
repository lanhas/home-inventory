import Cocoa
import CryptoKit
import Network
import Sparkle

// Flutter has already downloaded the selected release and obtained explicit
// permission to install it. Sparkle 2 accepts only HTTP(S) URLs, including
// for local archives. This transient listener has no filesystem routes.
private final class LocalFeed {
    private let listener: NWListener
    private let path = "/" + UUID().uuidString
    private var files = [String: (String, Data)]()
    private var clients = [ObjectIdentifier: NWConnection]()
    private var timeout: DispatchWorkItem?
    private(set) var url: URL?

    init() throws {
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        options.requiredInterfaceType = .loopback
        listener = try NWListener(using: options)
    }

    func start(_ data: Data, signature: String, version: String, build: Int,
               ready: @escaping () -> Void, failed: @escaping () -> Void) {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self = self, self.clients.count < 4,
                  case .hostPort(.ipv4(.loopback), _) = connection.endpoint
            else { connection.cancel(); return }
            let key = ObjectIdentifier(connection)
            self.clients[key] = connection
            connection.start(queue: .main)
            self.receive(connection, Data())
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak connection] in
                if let connection = connection { self?.close(connection) }
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                guard self.url == nil, let port = self.listener.port else { return }
                let base = "http://127.0.0.1:\(port.rawValue)\(self.path)"
                self.url = URL(string: base + "/appcast.xml")
                let xml = """
                <?xml version="1.0" encoding="utf-8"?>
                <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
                <channel><title>家有</title><item>
                <title>家有 \(version)</title>
                <sparkle:version>\(build)</sparkle:version>
                <sparkle:shortVersionString>\(version)</sparkle:shortVersionString>
                <enclosure url="\(base)/update.zip" length="\(data.count)" type="application/octet-stream" sparkle:edSignature="\(signature)"/>
                </item></channel></rss>
                """
                self.files[self.path + "/appcast.xml"] = ("application/xml", Data(xml.utf8))
                self.files[self.path + "/update.zip"] = ("application/zip", data)
                ready()
            case .failed: failed()
            default: break
            }
        }
        let expiry = DispatchWorkItem(block: failed)
        timeout = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: expiry)
        listener.start(queue: .main)
    }

    private func receive(_ connection: NWConnection, _ previous: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, error in
            guard let self = self else { return }
            guard error == nil, let data = data, !data.isEmpty, previous.count + data.count <= 8192
                else { self.close(connection); return }
            let input = previous + data
            guard input.range(of: Data("\r\n\r\n".utf8)) != nil else {
                self.receive(connection, input)
                return
            }
            let parts = String(decoding: input, as: UTF8.self).components(separatedBy: "\r\n")[0].split(separator: " ")
            guard parts.count == 3, parts[0] == "GET",
                  let (type, bytes) = self.files.removeValue(forKey: String(parts[1]))
                else { self.close(connection); return }
            let header = "HTTP/1.1 200 OK\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Type: \(type)\r\nContent-Length: \(bytes.count)\r\n\r\n"
            connection.send(content: Data(header.utf8), completion: .idempotent)
            connection.send(content: bytes, completion: .contentProcessed { [weak self] _ in
                self?.close(connection)
            })
        }
    }

    private func close(_ connection: NWConnection) {
        clients.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        listener.stateUpdateHandler = nil
        listener.cancel()
        for client in clients.values { client.cancel() }
        clients.removeAll()
        files.removeAll()
    }
}

@MainActor
final class UpdateInstaller: NSObject, SPUUserDriver, SPUUpdaterDelegate {
    private var feed: LocalFeed?
    private var updater: SPUUpdater?
    private var completion: ((String?) -> Void)?
    private var expectedBuild = ""

    func install(_ arguments: [String: Any], completion: @escaping (String?) -> Void) {
        guard self.completion == nil else { completion("正在安装更新"); return }
        guard let path = arguments["archive"] as? String, path.hasPrefix("/"), path.hasSuffix(".zip"),
              let version = arguments["version"] as? String,
              version.wholeMatch(of: #/[0-9]+\.[0-9]+\.[0-9]+/#) != nil,
              let build = arguments["build"] as? Int,
              let current = Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
              let old = Int(current), build > old,
              let signature = arguments["signature"] as? String,
              let sig = Data(base64Encoded: signature), sig.count == 64,
              let key = Bundle.main.infoDictionary?["SUPublicEDKey"] as? String,
              let rawKey = Data(base64Encoded: key)
        else { completion("更新包信息无效，请重新检查更新"); return }
        self.completion = completion
        expectedBuild = String(build)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  key.isValidSignature(sig, for: data) else {
                DispatchQueue.main.async { self.finish("安装包签名无效，请重新下载") }
                return
            }
            DispatchQueue.main.async {
                do {
                    let feed = try LocalFeed()
                    self.feed = feed
                    feed.start(data, signature: signature, version: version, build: build, ready: { [weak self] in
                        self?.launch()
                    }, failed: { [weak self] in self?.finish("无法读取本机更新包，请稍后重试") })
                } catch { self.finish("无法启动本机安装服务") }
            }
        }
    }

    private func launch() {
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        self.updater = updater
        do {
            try updater.start()
            updater.checkForUpdates()
        } catch { failure(error) }
    }

    private func finish(_ message: String?) {
        feed?.stop()
        feed = nil
        updater = nil
        let reply = completion
        completion = nil
        reply?(message)
    }

    private func failure(_ error: Error) {
        finish("更新未完成，请从可写目录运行并重试（Sparkle \((error as NSError).code)）")
    }

    func feedURLString(for updater: SPUUpdater) -> String? { feed?.url?.absoluteString }
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }
    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if item.versionString == expectedBuild, item.fileURL == feed?.url?.deletingLastPathComponent().appendingPathComponent("update.zip") {
            reply(.install)
        } else {
            reply(.dismiss)
            finish("安装目标已改变，请重新检查更新")
        }
    }
    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        failure(error)
    }
    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        failure(error)
    }
    func showDownloadDidStartExtractingUpdate() { feed?.stop() }
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) { reply(.install) }
    func showInstallingUpdate(withApplicationTerminated terminated: Bool, retryTerminatingApplication retry: @escaping () -> Void) {
        if !terminated { retry() }
    }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
        finish(nil)
    }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
    func showDownloadInitiated(cancellation: @escaping () -> Void) {}
    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) {}
    func showDownloadDidReceiveData(ofLength length: UInt64) {}
    func showExtractionReceivedProgress(_ progress: Double) {}
    func dismissUpdateInstallation() {}
}
