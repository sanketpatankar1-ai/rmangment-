import Foundation
import Security

enum ServerState: Equatable {
    case stopped
    case starting(String)
    case running
    case stopping
    case failed(String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    var statusText: String {
        switch self {
        case .stopped: return "Stopped"
        case .starting(let step): return step
        case .running: return "Running"
        case .stopping: return "Stopping server…"
        case .failed(let msg): return "Error: \(msg)"
        }
    }
}

struct ComponentHealth: Sendable {
    var postgresUp = false
    var backendUp = false
    var webUp = false
}

enum ServerSupervisorError: LocalizedError {
    case missingBundledServer
    case toolFailed(name: String, exitCode: Int32, detail: String)
    case postgresVersionMismatch(dataMajor: String, bundledMajor: String)
    case healthTimeout(service: String, url: String, logTail: String)
    case processExitedEarly(service: String, exitCode: Int32, logTail: String)

    var errorDescription: String? {
        switch self {
        case .missingBundledServer:
            return "Embedded server files were not found inside OrderRestro.app. Reinstall the full macOS package or connect to an existing server."
        case .toolFailed(let name, let exitCode, let detail):
            return "\(name) failed (exit \(exitCode)). \(detail)"
        case .postgresVersionMismatch(let dataMajor, let bundledMajor):
            return "This update includes PostgreSQL \(bundledMajor), but your existing database was created with PostgreSQL \(dataMajor). Your restaurant data has NOT been touched. Please restore from backup or reinstall the previous version."
        case .healthTimeout(let service, let url, let logTail):
            return "The \(service) service (\(url)) did not become healthy in time.\n\n\(logTail)"
        case .processExitedEarly(let service, let exitCode, let logTail):
            return "The \(service) process stopped unexpectedly during startup (exit \(exitCode)).\n\n\(logTail)"
        }
    }
}

@MainActor
final class ServerSupervisor: ObservableObject {
    @Published private(set) var state: ServerState = .stopped
    @Published private(set) var health = ComponentHealth()

    private var backendProcess: Process?
    private var webProcess: Process?
    private var backendLogHandle: FileHandle?
    private var webLogHandle: FileHandle?
    private var isStoppingIntentionally = false
    private var activeServerRoot: URL?

    func start() async throws {
        if case .running = state { return }
        if case .starting = state { return }

        guard let serverRoot = ServerPaths.installServerDir else {
            let err = ServerSupervisorError.missingBundledServer
            state = .failed(err.localizedDescription)
            throw err
        }
        activeServerRoot = serverRoot
        isStoppingIntentionally = false

        do {
            try ServerPaths.ensureDirectoriesExist()
            logStartup("Starting embedded server from \(serverRoot.path)")
            logStartup("Data directory: \(ServerPaths.dataDir.path)")

            let firstRun = !FileManager.default.fileExists(atPath: ServerPaths.backendEnvPath.path)

            state = .starting("Preparing local database…")
            try await ensurePostgresInitialized(serverRoot: serverRoot)
            try await startPostgres(serverRoot: serverRoot)
            health.postgresUp = true
            try await ensureDatabaseCreated(serverRoot: serverRoot)

            if firstRun {
                state = .starting("Configuring first-run secrets…")
                try writeBackendEnv()
            }

            if await allMigrationsApplied(serverRoot: serverRoot) {
                logStartup("Migrations: all applied, skipping prisma migrate deploy")
            } else {
                state = .starting("Updating database schema…")
                try await runMigrations(serverRoot: serverRoot)
            }

            state = .starting("Starting backend and web server…")
            try startBackend(serverRoot: serverRoot)
            try startWeb(serverRoot: serverRoot)

            try await waitForHttpHealth(
                urlString: "http://127.0.0.1:\(ServerPaths.backendPort)/api/health",
                timeoutSeconds: 180,
                process: backendProcess,
                serviceName: "backend"
            )
            health.backendUp = true
            logStartup("Backend health check OK")

            state = .starting("Starting web interface…")
            try await waitForHttpHealth(
                urlString: "http://127.0.0.1:\(ServerPaths.webPort)/api/health",
                timeoutSeconds: 120,
                process: webProcess,
                serviceName: "web"
            )
            health.webUp = true
            logStartup("Web health check OK")

            state = .running
        } catch {
            logStartup("Startup failed: \(error.localizedDescription)")
            await stop()
            state = .failed(error.localizedDescription)
            throw error
        }
    }

    func stop() async {
        isStoppingIntentionally = true
        state = .stopping
        logStartup("Stopping embedded server...")

        let web = webProcess
        let webLog = webLogHandle
        webProcess = nil
        webLogHandle = nil
        await stopProcess(web, logHandle: webLog, name: "web")
        health.webUp = false

        let backend = backendProcess
        let backendLog = backendLogHandle
        backendProcess = nil
        backendLogHandle = nil
        await stopProcess(backend, logHandle: backendLog, name: "backend")
        health.backendUp = false

        if let serverRoot = activeServerRoot ?? ServerPaths.installServerDir {
            let pgCtl = ServerPaths.postgresBinDir(from: serverRoot).appendingPathComponent("pg_ctl")
            if FileManager.default.fileExists(atPath: pgCtl.path),
               await isPostgresRunning(serverRoot: serverRoot) {
                _ = try? await runTool(
                    executable: pgCtl,
                    arguments: ["stop", "-D", ServerPaths.pgDataDir.path, "-m", "fast", "-w"],
                    workingDirectory: ServerPaths.postgresBinDir(from: serverRoot),
                    environment: postgresLibraryEnv(serverRoot: serverRoot),
                    logName: "pg_ctl-stop"
                )
            }
        }
        health.postgresUp = false
        isStoppingIntentionally = false
        state = .stopped
        logStartup("Embedded server stopped.")
    }

    func restart() async throws {
        await stop()
        try await start()
    }

    func refreshHealth() async {
        let serverRoot = activeServerRoot ?? ServerPaths.installServerDir
        async let pgOk = serverRoot != nil ? isPostgresRunning(serverRoot: serverRoot!) : false
        async let beOk = AppConfig.testConnection(serverUrl: "http://127.0.0.1:\(ServerPaths.backendPort)").ok
        async let webOk = AppConfig.testConnection(serverUrl: "http://127.0.0.1:\(ServerPaths.webPort)").ok

        let (pg, be, web) = await (pgOk, beOk, webOk)
        health = ComponentHealth(postgresUp: pg, backendUp: be, webUp: web)
    }

    // MARK: - Backup & Restore

    /// Creates a backup archive (.tar.gz) containing database.dump (pg_dump custom format) and uploads/.
    func createBackup(to destinationFile: URL) async throws {
        guard let serverRoot = activeServerRoot ?? ServerPaths.installServerDir else {
            throw ServerSupervisorError.missingBundledServer
        }
        try ServerPaths.ensureDirectoriesExist()
        let pgRunning = await isPostgresRunning(serverRoot: serverRoot)
        if !pgRunning {
            try await ensurePostgresInitialized(serverRoot: serverRoot)
            try await startPostgres(serverRoot: serverRoot)
        }

        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("orderrestro-backup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let dumpPath = stagingDir.appendingPathComponent("database.dump")
        let pgDump = ServerPaths.postgresBinDir(from: serverRoot).appendingPathComponent("pg_dump")
        let res = try await runTool(
            executable: pgDump,
            arguments: ["-h", "127.0.0.1", "-p", "\(ServerPaths.postgresPort)", "-U", "orderrestro", "-Fc", "-f", dumpPath.path, "orderrestro"],
            workingDirectory: ServerPaths.postgresBinDir(from: serverRoot),
            environment: postgresLibraryEnv(serverRoot: serverRoot),
            logName: "pg_dump"
        )
        guard res.exitCode == 0 else {
            throw ServerSupervisorError.toolFailed(name: "pg_dump", exitCode: res.exitCode, detail: res.stderr)
        }

        let uploadsStage = stagingDir.appendingPathComponent("uploads", isDirectory: true)
        if fm.fileExists(atPath: ServerPaths.uploadsDir.path) {
            try fm.copyItem(at: ServerPaths.uploadsDir, to: uploadsStage)
        } else {
            try fm.createDirectory(at: uploadsStage, withIntermediateDirectories: true)
        }

        let tarRes = try await runTool(
            executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-czf", destinationFile.path, "-C", stagingDir.path, "database.dump", "uploads"],
            workingDirectory: stagingDir,
            environment: nil,
            logName: "backup-tar"
        )
        guard tarRes.exitCode == 0 else {
            throw ServerSupervisorError.toolFailed(name: "tar", exitCode: tarRes.exitCode, detail: tarRes.stderr)
        }
        logStartup("Created backup at \(destinationFile.path)")
    }

    /// Restores database.dump and uploads/ from a .tar.gz backup archive, preserving backend.env/secrets.
    func restoreBackup(from archiveFile: URL) async throws {
        guard let serverRoot = activeServerRoot ?? ServerPaths.installServerDir else {
            throw ServerSupervisorError.missingBundledServer
        }
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("orderrestro-restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let untarRes = try await runTool(
            executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-xzf", archiveFile.path, "-C", stagingDir.path],
            workingDirectory: stagingDir,
            environment: nil,
            logName: "restore-untar"
        )
        guard untarRes.exitCode == 0 else {
            throw ServerSupervisorError.toolFailed(name: "tar", exitCode: untarRes.exitCode, detail: untarRes.stderr)
        }

        let dumpPath = stagingDir.appendingPathComponent("database.dump")
        guard fm.fileExists(atPath: dumpPath.path) else {
            throw ServerSupervisorError.toolFailed(name: "restore", exitCode: 1, detail: "Backup archive does not contain database.dump.")
        }

        let wasRunning = state.isRunning
        let web = webProcess
        let webLog = webLogHandle
        webProcess = nil
        webLogHandle = nil
        await stopProcess(web, logHandle: webLog, name: "web")

        let backend = backendProcess
        let backendLog = backendLogHandle
        backendProcess = nil
        backendLogHandle = nil
        await stopProcess(backend, logHandle: backendLog, name: "backend")
        health.webUp = false
        health.backendUp = false

        if !(await isPostgresRunning(serverRoot: serverRoot)) {
            try await ensurePostgresInitialized(serverRoot: serverRoot)
            try await startPostgres(serverRoot: serverRoot)
            try await ensureDatabaseCreated(serverRoot: serverRoot)
        }

        let pgRestore = ServerPaths.postgresBinDir(from: serverRoot).appendingPathComponent("pg_restore")
        let restoreRes = try await runTool(
            executable: pgRestore,
            arguments: ["-h", "127.0.0.1", "-p", "\(ServerPaths.postgresPort)", "-U", "orderrestro", "-d", "orderrestro", "--clean", "--if-exists", "--no-owner", dumpPath.path],
            workingDirectory: ServerPaths.postgresBinDir(from: serverRoot),
            environment: postgresLibraryEnv(serverRoot: serverRoot),
            logName: "pg_restore"
        )
        if restoreRes.exitCode != 0 {
            logStartup("pg_restore exited with \(restoreRes.exitCode): \(restoreRes.stderr)")
        }

        let restoredUploads = stagingDir.appendingPathComponent("uploads", isDirectory: true)
        if fm.fileExists(atPath: restoredUploads.path) {
            if fm.fileExists(atPath: ServerPaths.uploadsDir.path) {
                try fm.removeItem(at: ServerPaths.uploadsDir)
            }
            try fm.copyItem(at: restoredUploads, to: ServerPaths.uploadsDir)
        }

        logStartup("Restored backup from \(archiveFile.path)")
        if wasRunning {
            try await start()
        }
    }

    // MARK: - PostgreSQL

    private func ensurePostgresInitialized(serverRoot: URL) async throws {
        let fm = FileManager.default
        let versionFile = ServerPaths.pgDataDir.appendingPathComponent("PG_VERSION")
        if fm.fileExists(atPath: versionFile.path) {
            let dataMajor = try String(contentsOf: versionFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            let bundledMajor = try await getBundledPostgresMajorVersion(serverRoot: serverRoot)
            logStartup("Postgres version check: data=\(dataMajor), bundled=\(bundledMajor)")
            if dataMajor != bundledMajor {
                throw ServerSupervisorError.postgresVersionMismatch(dataMajor: dataMajor, bundledMajor: bundledMajor)
            }
            return
        }

        if fm.fileExists(atPath: ServerPaths.pgDataDir.path) {
            let contents = (try? fm.contentsOfDirectory(atPath: ServerPaths.pgDataDir.path)) ?? []
            if !contents.isEmpty {
                logStartup("Clearing incomplete pgdata (missing PG_VERSION)")
                try fm.removeItem(at: ServerPaths.pgDataDir)
            }
        }
        try fm.createDirectory(at: ServerPaths.pgDataDir, withIntermediateDirectories: true)

        let pwFile = fm.temporaryDirectory.appendingPathComponent("orderrestro-pg-\(UUID().uuidString).txt")
        try "embedded".write(to: pwFile, atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: pwFile) }

        let initdb = ServerPaths.postgresBinDir(from: serverRoot).appendingPathComponent("initdb")
        let res = try await runTool(
            executable: initdb,
            arguments: ["-D", ServerPaths.pgDataDir.path, "-U", "orderrestro", "-A", "trust", "-E", "UTF8", "--pwfile=\(pwFile.path)"],
            workingDirectory: ServerPaths.postgresBinDir(from: serverRoot),
            environment: postgresLibraryEnv(serverRoot: serverRoot),
            logName: "initdb"
        )
        guard res.exitCode == 0 else {
            throw ServerSupervisorError.toolFailed(name: "initdb", exitCode: res.exitCode, detail: res.stderr)
        }
    }

    private func getBundledPostgresMajorVersion(serverRoot: URL) async throws -> String {
        let pgCtl = ServerPaths.postgresBinDir(from: serverRoot).appendingPathComponent("pg_ctl")
        let res = try await runTool(
            executable: pgCtl,
            arguments: ["-V"],
            workingDirectory: ServerPaths.postgresBinDir(from: serverRoot),
            environment: postgresLibraryEnv(serverRoot: serverRoot),
            logName: "pg_ctl-version"
        )
        guard res.exitCode == 0,
              let match = res.stdout.range(of: #"\d+"#, options: .regularExpression) else {
            throw ServerSupervisorError.toolFailed(name: "pg_ctl -V", exitCode: res.exitCode, detail: res.stderr)
        }
        return String(res.stdout[match])
    }

    private func isPostgresRunning(serverRoot: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: ServerPaths.pgDataDir.path) else { return false }
        let pgCtl = ServerPaths.postgresBinDir(from: serverRoot).appendingPathComponent("pg_ctl")
        let res = try? await runTool(
            executable: pgCtl,
            arguments: ["status", "-D", ServerPaths.pgDataDir.path],
            workingDirectory: ServerPaths.postgresBinDir(from: serverRoot),
            environment: postgresLibraryEnv(serverRoot: serverRoot),
            logName: "pg_ctl-status"
        )
        return res?.exitCode == 0
    }

    private func startPostgres(serverRoot: URL) async throws {
        if await isPostgresRunning(serverRoot: serverRoot) {
            logStartup("Reusing running OrderRestro PostgreSQL instance")
            return
        }

        let logFile = ServerPaths.serverLogDir.appendingPathComponent("postgres.log")
        let pgCtl = ServerPaths.postgresBinDir(from: serverRoot).appendingPathComponent("pg_ctl")
        let opts = "-p \(ServerPaths.postgresPort) -c listen_addresses=127.0.0.1"
        let res = try await runTool(
            executable: pgCtl,
            arguments: ["start", "-D", ServerPaths.pgDataDir.path, "-l", logFile.path, "-w", "-t", "30", "-o", opts],
            workingDirectory: ServerPaths.postgresBinDir(from: serverRoot),
            environment: postgresLibraryEnv(serverRoot: serverRoot),
            logName: "pg_ctl-start"
        )
        guard res.exitCode == 0 else {
            let tail = readLogTail(url: logFile, maxLines: 20)
            throw ServerSupervisorError.toolFailed(name: "pg_ctl start", exitCode: res.exitCode, detail: "\(res.stderr)\n\(tail)")
        }
    }

    private func ensureDatabaseCreated(serverRoot: URL) async throws {
        let createdb = ServerPaths.postgresBinDir(from: serverRoot).appendingPathComponent("createdb")
        let res = try await runTool(
            executable: createdb,
            arguments: ["-U", "orderrestro", "-h", "127.0.0.1", "-p", "\(ServerPaths.postgresPort)", "orderrestro"],
            workingDirectory: ServerPaths.postgresBinDir(from: serverRoot),
            environment: postgresLibraryEnv(serverRoot: serverRoot),
            logName: "createdb"
        )
        if res.exitCode != 0 && !res.stderr.localizedCaseInsensitiveContains("already exists") {
            throw ServerSupervisorError.toolFailed(name: "createdb", exitCode: res.exitCode, detail: res.stderr)
        }
    }

    private func postgresLibraryEnv(serverRoot: URL) -> [String: String] {
        let libDir = serverRoot.appendingPathComponent("postgres/lib").path
        var env = ProcessInfo.processInfo.environment
        if let existing = env["DYLD_LIBRARY_PATH"], !existing.isEmpty {
            env["DYLD_LIBRARY_PATH"] = "\(libDir):\(existing)"
        } else {
            env["DYLD_LIBRARY_PATH"] = libDir
        }
        return env
    }

    // MARK: - Env & Migrations

    private func writeBackendEnv() throws {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let jwtSecret: String
        if status == errSecSuccess {
            jwtSecret = bytes.map { String(format: "%02x", $0) }.joined()
        } else {
            jwtSecret = UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        }

        let lines = [
            "JWT_SECRET=\(jwtSecret)",
            "DATABASE_URL=postgresql://orderrestro:embedded@127.0.0.1:\(ServerPaths.postgresPort)/orderrestro",
            "PORT=\(ServerPaths.backendPort)",
            "CORS_ORIGIN=http://localhost:\(ServerPaths.webPort)",
            "COOKIE_SECURE=false",
            "UPLOADS_DIR=\(ServerPaths.uploadsDir.path)",
            "NODE_ENV=production",
            "SETUP_TOKEN_FILE=\(ServerPaths.setupTokenPath.path)"
        ]
        try lines.joined(separator: "\n").write(to: ServerPaths.backendEnvPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ServerPaths.backendEnvPath.path)
    }

    private func readBackendEnv() -> [String: String] {
        var env: [String: String] = [:]
        guard let content = try? String(contentsOf: ServerPaths.backendEnvPath, encoding: .utf8) else {
            return env
        }
        for line in content.split(separator: "\n", omittingEmptySubsequences: true) {
            if let idx = line.firstIndex(of: "=") {
                let key = String(line[..<idx])
                let val = String(line[line.index(after: idx)...])
                env[key] = val
            }
        }
        return env
    }

    private func allMigrationsApplied(serverRoot: URL) async -> Bool {
        let migrationsDir = ServerPaths.backendDir(from: serverRoot).appendingPathComponent("prisma/migrations")
        let psql = ServerPaths.postgresBinDir(from: serverRoot).appendingPathComponent("psql")
        let fm = FileManager.default
        guard fm.fileExists(atPath: migrationsDir.path),
              fm.fileExists(atPath: psql.path),
              let entries = try? fm.contentsOfDirectory(at: migrationsDir, includingPropertiesForKeys: nil) else {
            return false
        }
        let shipped = entries.filter {
            fm.fileExists(atPath: $0.appendingPathComponent("migration.sql").path)
        }.map { $0.lastPathComponent }

        guard !shipped.isEmpty else { return false }

        guard let res = try? await runTool(
            executable: psql,
            arguments: [
                "-h", "127.0.0.1", "-p", "\(ServerPaths.postgresPort)",
                "-U", "orderrestro", "-d", "orderrestro", "-X", "-A", "-t", "-c",
                "select migration_name from _prisma_migrations where finished_at is not null and rolled_back_at is null"
            ],
            workingDirectory: ServerPaths.postgresBinDir(from: serverRoot),
            environment: postgresLibraryEnv(serverRoot: serverRoot),
            logName: "migration-check"
        ), res.exitCode == 0 else {
            return false
        }

        let applied = Set(res.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        return shipped.allSatisfy { applied.contains($0) }
    }

    private func runMigrations(serverRoot: URL) async throws {
        var env = ProcessInfo.processInfo.environment
        for (k, v) in readBackendEnv() { env[k] = v }
        env["LAN_PAIRING"] = "1"
        env["WEB_PORT"] = "\(ServerPaths.webPort)"
        env["NODE_COMPILE_CACHE"] = ServerPaths.nodeCompileCacheDir.path

        let node = ServerPaths.nodeExe(from: serverRoot)
        let prismaCli = ServerPaths.prismaCliJs(from: serverRoot)
        let res = try await runTool(
            executable: node,
            arguments: [prismaCli.path, "migrate", "deploy"],
            workingDirectory: ServerPaths.backendDir(from: serverRoot),
            environment: env,
            logName: "migrate"
        )
        guard res.exitCode == 0 else {
            throw ServerSupervisorError.toolFailed(name: "prisma migrate deploy", exitCode: res.exitCode, detail: "\(res.stdout)\n\(res.stderr)")
        }
    }

    // MARK: - Backend & Web Processes

    private func startBackend(serverRoot: URL) throws {
        var env = ProcessInfo.processInfo.environment
        for (k, v) in readBackendEnv() { env[k] = v }
        env["LAN_PAIRING"] = "1"
        env["WEB_PORT"] = "\(ServerPaths.webPort)"
        env["NODE_COMPILE_CACHE"] = ServerPaths.nodeCompileCacheDir.path

        let node = ServerPaths.nodeExe(from: serverRoot)
        let mainJs = ServerPaths.backendMainJs(from: serverRoot)
        let (proc, handle) = try startLongRunning(
            executable: node,
            arguments: [mainJs.path],
            workingDirectory: ServerPaths.backendDir(from: serverRoot),
            environment: env,
            logName: "backend"
        )
        backendProcess = proc
        backendLogHandle = handle
    }

    private func startWeb(serverRoot: URL) throws {
        var env = ProcessInfo.processInfo.environment
        env["PORT"] = "\(ServerPaths.webPort)"
        env["HOSTNAME"] = "0.0.0.0"
        env["NODE_COMPILE_CACHE"] = ServerPaths.nodeCompileCacheDir.path

        let node = ServerPaths.nodeExe(from: serverRoot)
        let serverJs = ServerPaths.webServerJs(from: serverRoot)
        let (proc, handle) = try startLongRunning(
            executable: node,
            arguments: [serverJs.path],
            workingDirectory: ServerPaths.webDir(from: serverRoot),
            environment: env,
            logName: "web"
        )
        webProcess = proc
        webLogHandle = handle
    }

    private func startLongRunning(
        executable: URL,
        arguments: [String],
        workingDirectory: URL,
        environment: [String: String],
        logName: String
    ) throws -> (Process, FileHandle) {
        let logUrl = ServerPaths.serverLogDir.appendingPathComponent("\(logName).log")
        FileManager.default.createFile(atPath: logUrl.path, contents: nil)
        let handle = try FileHandle(forWritingTo: logUrl)

        let proc = Process()
        proc.executableURL = executable
        proc.arguments = arguments
        proc.currentDirectoryURL = workingDirectory
        proc.environment = environment
        proc.standardOutput = handle
        proc.standardError = handle

        proc.terminationHandler = { [weak self] terminated in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.isStoppingIntentionally && self.state.isRunning {
                    let tail = self.readLogTail(url: logUrl, maxLines: 15)
                    self.state = .failed("The \(logName) service stopped unexpectedly (exit \(terminated.terminationStatus)).\n\n\(tail)")
                    if logName == "backend" { self.health.backendUp = false }
                    if logName == "web" { self.health.webUp = false }
                }
            }
        }

        try proc.run()
        return (proc, handle)
    }

    private func stopProcess(_ proc: Process?, logHandle: FileHandle?, name: String) async {
        guard let proc else { return }
        if proc.isRunning {
            proc.terminate()
            for _ in 0..<25 {
                if !proc.isRunning { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
        try? logHandle?.close()
        logStartup("Stopped \(name)")
    }

    private func waitForHttpHealth(urlString: String, timeoutSeconds: Int, process: Process?, serviceName: String) async throws {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        let logUrl = ServerPaths.serverLogDir.appendingPathComponent("\(serviceName).log")

        while Date() < deadline {
            if let proc = process, !proc.isRunning {
                let tail = readLogTail(url: logUrl, maxLines: 20)
                throw ServerSupervisorError.processExitedEarly(service: serviceName, exitCode: proc.terminationStatus, logTail: tail)
            }
            let result = await AppConfig.testConnection(serverUrl: urlString.replacingOccurrences(of: "/api/health", with: ""))
            if result.ok {
                return
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }

        let tail = readLogTail(url: logUrl, maxLines: 20)
        throw ServerSupervisorError.healthTimeout(service: serviceName, url: urlString, logTail: tail)
    }

    // MARK: - Helpers

    private func runTool(
        executable: URL,
        arguments: [String],
        workingDirectory: URL,
        environment: [String: String]?,
        logName: String
    ) async throws -> (exitCode: Int32, stdout: String, stderr: String) {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = executable
                proc.arguments = arguments
                proc.currentDirectoryURL = workingDirectory
                if let environment { proc.environment = environment }

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()

                    let stdout = String(data: outData, encoding: .utf8) ?? ""
                    let stderr = String(data: errData, encoding: .utf8) ?? ""
                    let logUrl = ServerPaths.serverLogDir.appendingPathComponent("\(logName).log")
                    try? (stdout + "\n" + stderr).write(to: logUrl, atomically: true, encoding: .utf8)

                    continuation.resume(returning: (proc.terminationStatus, stdout, stderr))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func readLogTail(url: URL, maxLines: Int) -> String {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return "(no log output)"
        }
        let lines = content.split(separator: "\n", omittingEmptySubsequences: true)
        if lines.isEmpty { return "(log is empty)" }
        return lines.suffix(maxLines).joined(separator: "\n")
    }

    private func logStartup(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        let logUrl = ServerPaths.serverLogDir.appendingPathComponent("startup.log")
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: logUrl.path),
               let handle = try? FileHandle(forWritingTo: logUrl) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: logUrl)
            }
        }
    }
}
