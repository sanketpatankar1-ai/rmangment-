import SwiftUI

struct FirstRunView: View {
    var onChooseEmbedded: () -> Void
    var onChooseRemote: (String) -> Void

    @State private var showRemoteInput = false
    @State private var serverInput = ""
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var isError = false

    private let brandColor = Color(red: 0x9f / 255.0, green: 0x12 / 255.0, blue: 0x39 / 255.0)

    var body: some View {
        VStack(spacing: 0) {
            // Header
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    Image(systemName: "fork.knife.circle.fill")
                        .resizable()
                        .frame(width: 48, height: 48)
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Welcome to OrderRestro")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.white)
                        Text("Billing, tables, kitchen and stock for your restaurant. Let's get you started.")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(28)
            .background(brandColor)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("How would you like to use OrderRestro on this Mac?")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.top, 4)

                    // Option 1: Embedded Server
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "desktopcomputer")
                                .font(.title2)
                                .foregroundStyle(brandColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Start OrderRestro server on this Mac")
                                    .font(.headline)
                                Text("Recommended for the main restaurant computer")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(brandColor)
                            }
                        }
                        Text("Run the full restaurant server on this Mac. Other computers, tablets, and phones on your Wi-Fi can connect to it. Works without internet.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Button(action: onChooseEmbedded) {
                            Text("Start Server on This Mac")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(brandColor)
                    }
                    .padding(18)
                    .background(brandColor.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(brandColor.opacity(0.35), lineWidth: 1.5)
                    )
                    .cornerRadius(10)

                    // Option 2: Connect to existing server
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "network")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Connect to an existing restaurant server")
                                    .font(.headline)
                                Text("For additional tills, kitchen screens, or manager Macs")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text("Already running OrderRestro on another Mac, Windows PC, or Linux server? Enter its address (e.g. http://192.168.1.100:1995).")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        if showRemoteInput {
                            VStack(alignment: .leading, spacing: 10) {
                                TextField("e.g. http://192.168.1.100:1995 or 192.168.1.100", text: $serverInput)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit { testAndConnect() }

                                if let statusMessage {
                                    Text(statusMessage)
                                        .font(.caption)
                                        .foregroundStyle(isError ? .red : .green)
                                }

                                HStack {
                                    Button(action: testAndConnect) {
                                        if isTesting {
                                            ProgressView().controlSize(.small)
                                        } else {
                                            Text("Test & Connect")
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(isTesting)

                                    Button("Cancel") {
                                        showRemoteInput = false
                                        statusMessage = nil
                                    }
                                    .disabled(isTesting)
                                }
                            }
                            .padding(.top, 4)
                        } else {
                            Button("Connect to Existing Server…") {
                                showRemoteInput = true
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(18)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.gray.opacity(0.25), lineWidth: 1)
                    )
                    .cornerRadius(10)

                    Text("Data is stored in ~/Library/Application Support/OrderRestro/. You can switch modes or change the server address anytime from the OrderRestro menu.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
            }
        }
        .frame(width: 620, height: 580)
    }

    private func testAndConnect() {
        switch AppConfig.normalizeServerUrl(serverInput) {
        case .failure(let err):
            isError = true
            statusMessage = err.localizedDescription
        case .success(let normalized):
            isTesting = true
            isError = false
            statusMessage = "Testing connection to \(normalized)…"
            Task {
                let res = await AppConfig.testConnection(serverUrl: normalized)
                await MainActor.run {
                    isTesting = false
                    if res.ok {
                        statusMessage = res.message
                        onChooseRemote(normalized)
                    } else {
                        isError = true
                        statusMessage = res.message
                    }
                }
            }
        }
    }
}
