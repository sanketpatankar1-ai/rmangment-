import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ServerStatusSheet: View {
    @ObservedObject var supervisor: ServerSupervisor
    @Binding var config: AppConfig
    var onReloadWeb: () -> Void
    var onSwitchToRemote: () -> Void
    var onSwitchToEmbedded: () -> Void
    var onClose: () -> Void

    @State private var lanIps: [String] = AppConfig.localLanAddresses()
    @State private var actionMessage: String?
    @State private var actionError: String?
    @State private var isBusy = false
    @State private var showRemoveDataConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("OrderRestro Server & Network")
                    .font(.title3.bold())
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            // Mode & Status
            GroupBox("Server Mode") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(config.isEmbedded ? "Embedded Server (This Mac)" : "Connected to Existing Server")
                            .font(.headline)
                        Spacer()
                        if config.isEmbedded {
                            Button("Switch to Client Mode…") {
                                onSwitchToRemote()
                            }
                            .font(.caption)
                        } else {
                            Button("Switch to Embedded Server…") {
                                onSwitchToEmbedded()
                            }
                            .font(.caption)
                        }
                    }

                    if let url = config.serverUrl {
                        Text("Address: \(url)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            if config.isEmbedded {
                // Component Health + Controls
                GroupBox("Embedded Server Status") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 16) {
                            statusPill("PostgreSQL (127.0.0.1:55432)", up: supervisor.health.postgresUp)
                            statusPill("Backend API (:4001)", up: supervisor.health.backendUp)
                            statusPill("Web App (:1995)", up: supervisor.health.webUp)
                        }

                        Text("Status: \(supervisor.state.statusText)")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 10) {
                            Button("Start") {
                                Task {
                                    isBusy = true
                                    actionError = nil
                                    do {
                                        try await supervisor.start()
                                        onReloadWeb()
                                    } catch {
                                        actionError = error.localizedDescription
                                    }
                                    isBusy = false
                                }
                            }
                            .disabled(isBusy || supervisor.state.isRunning)

                            Button("Stop") {
                                Task {
                                    isBusy = true
                                    await supervisor.stop()
                                    isBusy = false
                                }
                            }
                            .disabled(isBusy || supervisor.state == .stopped)

                            Button("Restart") {
                                Task {
                                    isBusy = true
                                    actionError = nil
                                    do {
                                        try await supervisor.restart()
                                        onReloadWeb()
                                    } catch {
                                        actionError = error.localizedDescription
                                    }
                                    isBusy = false
                                }
                            }
                            .disabled(isBusy)

                            Spacer()

                            Button("Refresh") {
                                lanIps = AppConfig.localLanAddresses()
                                Task { await supervisor.refreshHealth() }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                // LAN URLs for other devices
                GroupBox("Restaurant Network Mode (LAN Access)") {
                    VStack(alignment: .leading, spacing: 8) {
                        if lanIps.isEmpty {
                            Text("No active Wi-Fi or Ethernet IPv4 address detected.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Other computers, tablets, and phones on the same Wi-Fi can open:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(lanIps, id: \.self) { ip in
                                let url = "http://\(ip):\(ServerPaths.webPort)"
                                HStack {
                                    Text(url)
                                        .font(.system(.body, design: .monospaced))
                                        .textSelection(.enabled)
                                    Spacer()
                                    Button("Copy") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(url, forType: .string)
                                        actionMessage = "Copied \(url)"
                                    }
                                    .font(.caption)
                                }
                            }
                        }
                        Text("Note: PostgreSQL stays bound to 127.0.0.1 only and is never exposed to the network. If other devices cannot connect, allow OrderRestro in System Settings → Network → Firewall.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }

                // Data Safety: Backup & Restore
                GroupBox("Data Safety & Diagnostics") {
                    HStack(spacing: 10) {
                        Button("Backup Database & Uploads…") { runBackup() }
                            .disabled(isBusy)
                        Button("Restore from Backup…") { runRestore() }
                            .disabled(isBusy)
                        Spacer()
                        Button("Open Logs") {
                            try? ServerPaths.ensureDirectoriesExist()
                            NSWorkspace.shared.open(ServerPaths.serverLogDir)
                        }
                        Button("Remove Local Data…", role: .destructive) {
                            showRemoveDataConfirm = true
                        }
                        .disabled(isBusy)
                    }
                    .padding(6)
                }
            }

            if let actionMessage {
                Text(actionMessage)
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            if let actionError {
                Text(actionError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(20)
        .frame(width: 600)
        .task {
            await supervisor.refreshHealth()
        }
        .alert("Remove All Local Data?", isPresented: $showRemoveDataConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Everything", role: .destructive) {
                Task {
                    isBusy = true
                    await supervisor.stop()
                    try? FileManager.default.removeItem(at: AppConfig.configDir)
                    config = AppConfig()
                    isBusy = false
                    onClose()
                }
            }
        } message: {
            Text("This permanently deletes your local OrderRestro database, uploaded images, logs, and settings under ~/Library/Application Support/OrderRestro/. This cannot be undone.")
        }
    }

    private func statusPill(_ title: String, up: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(up ? Color.green : Color.gray.opacity(0.45))
                .frame(width: 9, height: 9)
            Text(title)
                .font(.caption)
        }
    }

    private func runBackup() {
        let panel = NSSavePanel()
        panel.title = "Save OrderRestro Backup"
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "orderrestro-backup-\(formatter.string(from: Date())).tar.gz"
        panel.allowedContentTypes = [.gzip]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        isBusy = true
        actionMessage = nil
        actionError = nil
        Task {
            do {
                try await supervisor.createBackup(to: url)
                actionMessage = "Backup saved to \(url.lastPathComponent)"
            } catch {
                actionError = "Backup failed: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }

    private func runRestore() {
        let panel = NSOpenPanel()
        panel.title = "Select OrderRestro Backup (.tar.gz)"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.gzip]

        guard panel.runModal() == .OK, let url = panel.url else { return }
        isBusy = true
        actionMessage = nil
        actionError = nil
        Task {
            do {
                try await supervisor.restoreBackup(from: url)
                actionMessage = "Backup restored successfully."
                onReloadWeb()
            } catch {
                actionError = "Restore failed: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }
}
