import Foundation

enum ServerPaths {
    static let postgresPort = 55432
    static let backendPort = 4001
    static let webPort = 1995

    /// Writable persistent server data under ~/Library/Application Support/OrderRestro/server/
    static var dataDir: URL {
        AppConfig.configDir.appendingPathComponent("server", isDirectory: true)
    }

    static var pgDataDir: URL {
        dataDir.appendingPathComponent("pgdata", isDirectory: true)
    }

    static var uploadsDir: URL {
        dataDir.appendingPathComponent("uploads", isDirectory: true)
    }

    static var serverLogDir: URL {
        dataDir.appendingPathComponent("logs", isDirectory: true)
    }

    static var nodeCompileCacheDir: URL {
        dataDir.appendingPathComponent("node-compile-cache", isDirectory: true)
    }

    static var backendEnvPath: URL {
        dataDir.appendingPathComponent("backend.env")
    }

    static var setupTokenPath: URL {
        dataDir.appendingPathComponent("setup-token.txt")
    }

    /// Read-only bundled server assets inside OrderRestro.app/Contents/Resources/server/
    /// Falls back to ORDER_RESTRO_DEV_SERVER_DIR env var if running via `swift run` during development.
    static var installServerDir: URL? {
        if let envOverride = ProcessInfo.processInfo.environment["ORDER_RESTRO_DEV_SERVER_DIR"], !envOverride.isEmpty {
            let url = URL(fileURLWithPath: envOverride, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        if let resDir = Bundle.main.resourceURL?.appendingPathComponent("server", isDirectory: true),
           FileManager.default.fileExists(atPath: resDir.path) {
            return resDir
        }
        return nil
    }

    static func postgresBinDir(from serverRoot: URL) -> URL {
        serverRoot.appendingPathComponent("postgres/bin", isDirectory: true)
    }

    static func nodeExe(from serverRoot: URL) -> URL {
        let binNode = serverRoot.appendingPathComponent("node/bin/node")
        if FileManager.default.fileExists(atPath: binNode.path) {
            return binNode
        }
        return serverRoot.appendingPathComponent("node/node")
    }

    static func backendDir(from serverRoot: URL) -> URL {
        serverRoot.appendingPathComponent("backend", isDirectory: true)
    }

    static func backendMainJs(from serverRoot: URL) -> URL {
        backendDir(from: serverRoot).appendingPathComponent("dist/src/main.js")
    }

    static func prismaCliJs(from serverRoot: URL) -> URL {
        backendDir(from: serverRoot).appendingPathComponent("node_modules/prisma/build/index.js")
    }

    static func webDir(from serverRoot: URL) -> URL {
        serverRoot.appendingPathComponent("web", isDirectory: true)
    }

    static func webServerJs(from serverRoot: URL) -> URL {
        webDir(from: serverRoot).appendingPathComponent("apps/web/server.js")
    }

    static func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        for dir in [AppConfig.configDir, AppConfig.logDir, AppConfig.backupsDir, dataDir, uploadsDir, serverLogDir, nodeCompileCacheDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
