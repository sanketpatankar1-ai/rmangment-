import SwiftUI

struct ServerSettingsSheet: View {
    let currentUrl: String?
    var onSave: (String) -> Void
    var onCancel: () -> Void

    @State private var urlInput: String
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var isError = false

    init(currentUrl: String?, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.currentUrl = currentUrl
        self.onSave = onSave
        self.onCancel = onCancel
        _urlInput = State(initialValue: currentUrl ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect to OrderRestro Server")
                .font(.headline)

            Text("Enter your restaurant server's IP or address (for example `192.168.1.100` or `http://192.168.1.100:1995`).")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            TextField("e.g. http://192.168.1.100:1995", text: $urlInput)
                .textFieldStyle(.roundedBorder)
                .onSubmit { connect(skipTest: false) }

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(isError ? .red : .green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Connect without checking") {
                    connect(skipTest: true)
                }
                .buttonStyle(.link)
                .font(.caption)
                .disabled(isTesting)

                Spacer()

                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Button(action: { connect(skipTest: false) }) {
                    if isTesting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Test & Connect")
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isTesting)
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    private func connect(skipTest: Bool) {
        switch AppConfig.normalizeServerUrl(urlInput) {
        case .failure(let err):
            isError = true
            statusMessage = err.localizedDescription
        case .success(let normalized):
            if skipTest {
                onSave(normalized)
                return
            }
            isTesting = true
            isError = false
            statusMessage = "Testing connection to \(normalized)…"
            Task {
                let res = await AppConfig.testConnection(serverUrl: normalized)
                await MainActor.run {
                    isTesting = false
                    if res.ok {
                        onSave(normalized)
                    } else {
                        isError = true
                        statusMessage = res.message
                    }
                }
            }
        }
    }
}
