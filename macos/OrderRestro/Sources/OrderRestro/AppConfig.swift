import Foundation
import Darwin

enum AppMode: String, Codable, Sendable {
    case embedded
    case remote
}

struct AppConfig: Codable, Sendable {
    var mode: AppMode?
    var serverUrl: String?
    var minimizeToTrayOnClose: Bool = true

    static let defaultServerPort = 1995

    var isEmbedded: Bool {
        mode == .embedded
    }

    static var configDir: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("OrderRestro", isDirectory: true)
    }

    static var configPath: URL {
        configDir.appendingPathComponent("config.json")
    }

    static var logDir: URL {
        configDir.appendingPathComponent("logs", isDirectory: true)
    }

    static var backupsDir: URL {
        configDir.appendingPathComponent("backups", isDirectory: true)
    }

    static func load() -> AppConfig {
        do {
            let data = try Data(contentsOf: configPath)
            return try JSONDecoder().decode(AppConfig.self, from: data)
        } catch {
            return AppConfig()
        }
    }

    func save() {
        do {
            try FileManager.default.createDirectory(at: Self.configDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(self)
            try data.write(to: Self.configPath, options: .atomic)
        } catch {
            // Best-effort config persistence
        }
    }

    static func isValidServerUrl(_ value: String) -> Bool {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return false
        }
        return true
    }

    static func normalizeServerUrl(_ input: String) -> Result<String, ServerUrlError> {
        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .failure(.empty)
        }
        if !trimmed.contains("://") {
            trimmed = "http://\(trimmed)"
        }
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return .failure(.invalidFormat)
        }
        if components.port == nil {
            components.port = defaultServerPort
        }
        components.path = ""
        components.query = nil
        components.fragment = nil
        guard let urlString = components.url?.absoluteString else {
            return .failure(.invalidFormat)
        }
        return .success(urlString.hasSuffix("/") ? String(urlString.dropLast()) : urlString)
    }

    static func testConnection(serverUrl: String) async -> (ok: Bool, message: String) {
        guard let healthUrl = URL(string: "\(serverUrl)/api/health") else {
            return (false, "Invalid server URL.")
        }
        var request = URLRequest(url: healthUrl)
        request.timeoutInterval = 6
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        do {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 6
            config.timeoutIntervalForResource = 6
            let session = URLSession(configuration: config)
            let (_, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse {
                if (200...299).contains(http.statusCode) {
                    return (true, "Connected to OrderRestro server.")
                }
                return (false, "Reached that address, but it didn't respond like an OrderRestro server (HTTP \(http.statusCode)).")
            }
            return (false, "Unexpected response from server.")
        } catch let urlError as URLError {
            if urlError.code == .timedOut {
                return (false, "The server didn't respond in time. Check that this Mac and the server are on the same Wi-Fi/LAN.")
            }
            return (false, "Could not reach \(serverUrl). Check the IP/hostname, that the server is running, and that both devices are on the same network.\n(\(urlError.localizedDescription))")
        } catch {
            return (false, "Could not connect: \(error.localizedDescription)")
        }
    }

    /// Discovers active IPv4 LAN addresses on this Mac (en0, en1, etc.) so staff can connect tablets/phones.
    static func localLanAddresses() -> [String] {
        var addresses: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return addresses
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = current.pointee.ifa_addr {
                if addr.pointee.sa_family == UInt8(AF_INET) {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let result = getnameinfo(
                        addr,
                        socklen_t(addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    if result == 0 {
                        let ip = String(cString: hostname)
                        if !ip.hasPrefix("169.254.") && !addresses.contains(ip) {
                            addresses.append(ip)
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return addresses
    }
}

enum ServerUrlError: LocalizedError {
    case empty
    case invalidFormat

    var errorDescription: String? {
        switch self {
        case .empty:
            return "Enter your server's address."
        case .invalidFormat:
            return "That doesn't look like a valid address. Example: 192.168.1.100 or 192.168.1.100:1995"
        }
    }
}
