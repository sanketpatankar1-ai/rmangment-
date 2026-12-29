import SwiftUI
import AppKit

@main
struct OrderRestroApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = AppStateStore()

    var body: some Scene {
        WindowGroup("OrderRestro") {
            ContentView(store: store)
                .onAppear {
                    appDelegate.store = store
                }
        }
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appSettings) {
                Button("Server & Network Status…") {
                    store.showStatusSheet = true
                }
                .keyboardShortcut(",", modifiers: .command)

                if !store.config.isEmbedded {
                    Button("Change Server Address…") {
                        store.showServerSettingsSheet = true
                    }
                }
            }
            CommandGroup(replacing: .printItem) {
                Button("Print…") {
                    store.webController.printCurrentPage()
                }
                .keyboardShortcut("p", modifiers: .command)
            }
            CommandMenu("Server") {
                Button("Reload Page") {
                    store.webController.reload()
                }
                .keyboardShortcut("r", modifiers: .command)

                if store.config.isEmbedded {
                    Divider()
                    Button("Restart Embedded Server") {
                        Task {
                            try? await store.supervisor.restart()
                            store.webController.reload()
                        }
                    }
                    Button("Open Server Logs") {
                        try? ServerPaths.ensureDirectoriesExist()
                        NSWorkspace.shared.open(ServerPaths.serverLogDir)
                    }
                }
            }
        }
    }
}

@MainActor
final class AppStateStore: ObservableObject {
    @Published var config: AppConfig
    @Published var showServerSettingsSheet = false
    @Published var showStatusSheet = false
    @Published var webLoadError: String?
    @Published var isWebReady = false

    let supervisor = ServerSupervisor()
    let webController = WebViewController()

    init() {
        self.config = AppConfig.load()
    }

    func startEmbeddedIfNeeded() async {
        guard config.isEmbedded else { return }
        webLoadError = nil
        do {
            try await supervisor.start()
            isWebReady = true
        } catch {
            webLoadError = error.localizedDescription
        }
    }

    func chooseEmbedded() {
        config.mode = .embedded
        config.serverUrl = "http://localhost:\(ServerPaths.webPort)"
        config.save()
        isWebReady = false
        Task {
            await startEmbeddedIfNeeded()
        }
    }

    func chooseRemote(url: String) {
        Task {
            if config.isEmbedded {
                await supervisor.stop()
            }
            config.mode = .remote
            config.serverUrl = url
            config.save()
            webLoadError = nil
            isWebReady = true
            webController.navigate(to: url)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: AppStateStore?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenuBarIcon()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep embedded server alive in menu bar when window closes; exit in remote mode.
        if let store, store.config.isEmbedded {
            return false
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store, store.config.isEmbedded, store.supervisor.state != .stopped else {
            return .terminateNow
        }
        Task { @MainActor in
            await store.supervisor.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func setupMenuBarIcon() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "fork.knife.circle", accessibilityDescription: "OrderRestro")
        }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Open OrderRestro", action: #selector(openMainWindow), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Server & Network Status…", action: #selector(openStatus), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit OrderRestro", action: #selector(quitApp), keyEquivalent: "q"))
        item.menu = menu
        self.statusItem = item
    }

    @objc private func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first?.makeKeyAndOrderFront(nil)
    }

    @objc private func openStatus() {
        openMainWindow()
        store?.showStatusSheet = true
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

struct ContentView: View {
    @ObservedObject var store: AppStateStore

    var body: some View {
        Group {
            if store.config.mode == nil {
                FirstRunView(
                    onChooseEmbedded: { store.chooseEmbedded() },
                    onChooseRemote: { url in store.chooseRemote(url: url) }
                )
            } else if store.config.isEmbedded && !store.supervisor.state.isRunning {
                embeddedStartupView
            } else if let url = store.config.serverUrl {
                ZStack {
                    WebViewContainer(
                        urlString: url,
                        isEmbedded: store.config.isEmbedded,
                        controller: store.webController,
                        onLoadError: { err in store.webLoadError = err },
                        onLoadSuccess: { store.webLoadError = nil }
                    )

                    if let err = store.webLoadError {
                        connectionErrorOverlay(url: url, error: err)
                    }
                }
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .task {
            if store.config.isEmbedded {
                await store.startEmbeddedIfNeeded()
            } else if store.config.mode == .remote, let url = store.config.serverUrl, !AppConfig.isValidServerUrl(url) {
                store.showServerSettingsSheet = true
            }
        }
        .sheet(isPresented: $store.showServerSettingsSheet) {
            ServerSettingsSheet(
                currentUrl: store.config.serverUrl,
                onSave: { newUrl in
                    store.showServerSettingsSheet = false
                    store.chooseRemote(url: newUrl)
                },
                onCancel: {
                    store.showServerSettingsSheet = false
                }
            )
        }
        .sheet(isPresented: $store.showStatusSheet) {
            ServerStatusSheet(
                supervisor: store.supervisor,
                config: $store.config,
                onReloadWeb: { store.webController.reload() },
                onSwitchToRemote: {
                    store.showStatusSheet = false
                    store.showServerSettingsSheet = true
                },
                onSwitchToEmbedded: {
                    store.showStatusSheet = false
                    store.chooseEmbedded()
                },
                onClose: { store.showStatusSheet = false }
            )
        }
    }

    private var embeddedStartupView: some View {
        VStack(spacing: 16) {
            if case .failed(let msg) = store.supervisor.state {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(.red)
                Text("OrderRestro couldn't start its local server")
                    .font(.title2.bold())
                Text(msg)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
                HStack(spacing: 12) {
                    Button("Retry") {
                        Task { await store.startEmbeddedIfNeeded() }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Open Logs") {
                        try? ServerPaths.ensureDirectoriesExist()
                        NSWorkspace.shared.open(ServerPaths.serverLogDir)
                    }
                    Button("Server Settings…") {
                        store.showStatusSheet = true
                    }
                }
            } else {
                ProgressView()
                    .controlSize(.large)
                Text(store.supervisor.state.statusText)
                    .font(.headline)
                Text("Your data is stored safely in ~/Library/Application Support/OrderRestro/")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func connectionErrorOverlay(url: String, error: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
            Text("Could not reach \(url)")
                .font(.title3.bold())
            Text(error)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
            HStack(spacing: 12) {
                Button("Retry") {
                    store.webLoadError = nil
                    store.webController.reload()
                }
                .buttonStyle(.borderedProminent)
                if !store.config.isEmbedded {
                    Button("Change Server Address…") {
                        store.showServerSettingsSheet = true
                    }
                }
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
