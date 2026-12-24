import AppKit
import ScannerKit

/// negaflow-mcp 플러그인의 설치·승인·실행을 맡는다. 플러그인이 없으면 N 단추도, 제어 통로도 없다.
@MainActor
final class AgentController: ObservableObject {
    nonisolated static let pluginKind = "agent"

    @Published private(set) var plugin: InstalledScannerPlugin?

    private let model: AppModel
    private let trustStore: ScannerPluginTrustStore?
    private var server: AgentControlServer?
    private var folderWatch: DispatchSourceFileSystemObject?
    private var activation: NSObjectProtocol?

    init(model: AppModel) {
        self.model = model
        trustStore = ScannerPluginHost.defaultInstallDirectory.map {
            ScannerPluginTrustStore(
                fileURL: $0.deletingLastPathComponent().appendingPathComponent("agent-plugin-trust.json")
            )
        }
    }

    func start() {
        guard activation == nil else { return }
        activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func stop() {
        activation.map(NotificationCenter.default.removeObserver)
        activation = nil
        folderWatch?.cancel()
        folderWatch = nil
        server?.stop()
        server = nil
    }

    /// 설치·삭제는 앱을 켜 둔 채로도 일어난다. 플러그인 폴더가 바뀌거나 앱이 앞으로 오면 다시 본다.
    func refresh() {
        watchPluginFolder()
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                ScannerPluginHost.discover(kind: Self.pluginKind).first
            }.value
            self?.install(found)
        }
    }

    private func install(_ found: InstalledScannerPlugin?) {
        if plugin?.trustIdentity != found?.trustIdentity || plugin?.executableURL != found?.executableURL {
            plugin = found
        }
        let approved = found.map { trustStore?.approvalState(for: $0) == .approved } ?? false
        if approved { startServer() }
        else {
            server?.stop()
            server = nil
        }
    }

    private func startServer() {
        guard server == nil else { return }
        let server = AgentControlServer(model: model)
        do {
            try server.start()
            self.server = server
        } catch {
            model.reportError(error.localizedDescription)
        }
    }

    private func watchPluginFolder() {
        guard folderWatch == nil, let folder = ScannerPluginHost.pluginDirectories().first else { return }
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !source.data.isDisjoint(with: [.delete, .rename]) {
                    self.folderWatch?.cancel()
                    self.folderWatch = nil
                }
                self.refresh()
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        folderWatch = source
    }

    /// N 단추. 처음 여는 플러그인은 스캐너 플러그인처럼 승인을 받는다.
    func openWindow() {
        guard let plugin else { return }
        switch trustStore?.approvalState(for: plugin) {
        case .approved: break
        case .approvalRequired, .identityChanged:
            guard confirmApproval(plugin) else { return }
            do { try trustStore?.approve(plugin) } catch {
                model.reportError(model.text(AppLocalizedPhrase.scannerPluginApprovalFailedStatus))
                return
            }
        case .invalidIdentity:
            refresh()
            return
        case .storeUnavailable, nil:
            model.reportError(model.text(AppLocalizedPhrase.scannerPluginTrustStoreUnavailableStatus))
            return
        }
        startServer()
        launch(plugin)
    }

    private func confirmApproval(_ plugin: InstalledScannerPlugin) -> Bool {
        let alert = NSAlert()
        alert.messageText = plugin.name
        alert.informativeText = [
            plugin.manifest.pluginVersion.map { "\(model.text(AppLocalizedPhrase.scannerPluginVersion)) \($0)" },
            plugin.executableURL.path,
        ].compactMap { $0 }.joined(separator: "\n")
        alert.addButton(withTitle: model.text(AppLocalizedPhrase.scannerPluginApprove))
        alert.addButton(withTitle: model.text(AppLocalizedPhrase.cancel))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func launch(_ plugin: InstalledScannerPlugin) {
        guard let bundle = Self.applicationBundle(containing: plugin.executableURL) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.environment = ProcessInfo.processInfo.environment
            .filter { $0.key == "NEGAFLOW_AGENT_DATA" }
            .merging(["NEGAFLOW_AGENT_SOCKET": AgentControlSocket.defaultPath()]) { $1 }
        NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { [weak self] _, error in
            guard let message = error?.localizedDescription else { return }
            Task { @MainActor in self?.model.reportError(message) }
        }
    }

    nonisolated static func applicationBundle(containing executable: URL) -> URL? {
        var candidate = executable.deletingLastPathComponent()
        while candidate.path != "/" {
            if candidate.pathExtension == "app" { return candidate }
            candidate.deleteLastPathComponent()
        }
        return nil
    }
}
