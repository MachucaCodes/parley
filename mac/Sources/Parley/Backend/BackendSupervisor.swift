import Foundation
import OSLog
import Darwin

/// Backend process management. Resolves the socket / PID file paths the same
/// way the Rust TUI and the Go backend do, optionally spawns
/// `parley-server`, and waits for the socket to appear before returning.
///
/// Mirrors:
///   - `tui/src/main.rs:18-29` — socket / PID resolution
///   - `tui/src/main.rs:32-68` — auto-start logic
///   - `backend/cmd/server/main.go:23-49` — directory + PID file format
public actor BackendSupervisor {
    public static let shared = BackendSupervisor()

    private let log = Logger(subsystem: "io.github.machucacodes.parley", category: "supervisor")

    /// PID of any backend process we spawned ourselves. We track this so we
    /// can optionally kill it on app quit (Settings → Quit backend on app
    /// quit, default off — PRD §4.9).
    private var spawnedPID: pid_t?
    private var spawnedLogHandle: FileHandle?

    public enum SupervisorError: Error, LocalizedError {
        case binaryNotFound(searched: [String])
        case spawnFailed(underlying: Error)
        case socketUnavailable(String)
        public var errorDescription: String? {
            switch self {
            case .binaryNotFound(let paths):
                return "parley-server binary not found. Looked in: \(paths.joined(separator: ", "))"
            case .spawnFailed(let underlying):
                return "Failed to spawn parley-server: \(underlying.localizedDescription)"
            case .socketUnavailable(let path):
                return "Backend socket did not appear at \(path) within timeout"
            }
        }
    }

    // MARK: - Path resolution

    /// Resolution order matches `tui/src/main.rs::socket_path()`:
    ///
    ///   - `${XDG_RUNTIME_DIR}/parley/parley.sock` if XDG_RUNTIME_DIR is set
    ///   - else `${TMPDIR or system temp}/parley/parley.sock`
    ///
    /// On macOS without XDG_RUNTIME_DIR the second branch typically resolves to
    /// `/var/folders/.../T/parley/parley.sock` (Foundation's
    /// `temporaryDirectory` reads `TMPDIR`).
    public static func socketDirectory(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let xdg = env["XDG_RUNTIME_DIR"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg).appendingPathComponent("parley", isDirectory: true)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("parley", isDirectory: true)
    }

    public static var socketURL: URL { socketDirectory().appendingPathComponent("parley.sock") }
    public static var pidURL: URL    { socketDirectory().appendingPathComponent("parley.pid") }

    // MARK: - Public API

    /// Connect-or-start: returns the resolved socket path once we believe a
    /// backend is listening on it.
    public func ensureRunning() async throws -> String {
        let started = ContinuousClock.now
        let socketPath = Self.socketURL.path

        if runningBackendPID() != nil {
            log.info("backend already running (pid file present); using \(socketPath)")
            Diagnostics.shared.info("backend", "existing backend detected")
            // Socket might be momentarily missing during a restart — give it
            // a brief grace period.
            if try await waitForSocket(at: socketPath, timeout: .seconds(1)) {
                Diagnostics.shared.info("backend", "existing backend ready duration_ms=\(Self.milliseconds(since: started))")
                return socketPath
            }
            Diagnostics.shared.warning("backend", "pid was alive but socket did not appear within 1s; spawning replacement")
        }

        // Need to spawn the server ourselves.
        let binary = try resolveBinaryPath()
        log.info("spawning backend at \(binary.path)")
        Diagnostics.shared.info("backend", "spawning bundled_or_configured_backend binary=\(binary.lastPathComponent)")

        let pid = try spawn(binary: binary)
        spawnedPID = pid

        guard try await waitForSocket(at: socketPath, timeout: .seconds(5)) else {
            throw SupervisorError.socketUnavailable(socketPath)
        }
        log.info("backend ready at \(socketPath)")
        Diagnostics.shared.info("backend", "spawned backend ready pid=\(pid) duration_ms=\(Self.milliseconds(since: started)) output_log=\(Diagnostics.backendLogURL.path)")
        return socketPath
    }

    /// Optional teardown: kill the backend if we spawned it AND the user has
    /// opted in to "Quit backend on app quit". Caller decides via settings.
    public func killSpawnedBackend() {
        guard let pid = spawnedPID else { return }
        log.info("killing spawned backend pid=\(pid)")
        kill(pid, SIGTERM)
        spawnedPID = nil
        try? spawnedLogHandle?.close()
        spawnedLogHandle = nil
    }

    // MARK: - Internals

    /// `kill(pid, 0)` on the PID file's contents. Mirrors
    /// `tui/src/main.rs::is_backend_running()`.
    func isBackendRunning() -> Bool {
        runningBackendPID() != nil
    }

    private func runningBackendPID() -> pid_t? {
        let url = Self.pidURL
        guard
            let data = try? Data(contentsOf: url),
            let text = String(data: data, encoding: .utf8),
            let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            return nil
        }
        // signal 0: no signal sent, but errno is set if the process doesn't
        // exist. Returns 0 on "would have permission to signal".
        let result = kill(pid, 0)
        return (result == 0 || errno == EPERM) ? pid : nil
    }

    /// Resolve which `parley-server` binary to run, in priority:
    ///
    ///   1. User-set path in `UserDefaults` key `BackendBinaryPath` (Settings).
    ///   2. Bundled `Contents/Resources/parley-server` next to the app.
    ///   3. Bundled binary next to the executable (SwiftPM dev-build layout).
    func resolveBinaryPath() throws -> URL {
        var searched: [String] = []

        if let userPath = UserDefaults.standard.string(forKey: "BackendBinaryPath"), !userPath.isEmpty {
            let url = URL(fileURLWithPath: NSString(string: userPath).expandingTildeInPath)
            searched.append(url.path)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }

        // Bundled in Contents/Resources/ when shipped as an .app.
        if let bundled = Bundle.main.url(forResource: "parley-server", withExtension: nil) {
            searched.append(bundled.path)
            if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        }

        // Same directory as the executable (handy for `swift run`).
        let execDir = Bundle.main.executableURL?.deletingLastPathComponent()
        if let sibling = execDir?.appendingPathComponent("parley-server") {
            searched.append(sibling.path)
            if FileManager.default.isExecutableFile(atPath: sibling.path) { return sibling }
        }

        throw SupervisorError.binaryNotFound(searched: searched)
    }

    /// A downloaded release is not notarized, so macOS quarantines every file
    /// in it. Once the user has allowed Parley to open, the backend inside the
    /// bundle would still be blocked on its own when we start it. Clear the
    /// flag on our own bundled copy only; a user-chosen binary is left alone.
    private func clearQuarantineIfBundled(_ binary: URL) {
        let bundlePath = Bundle.main.bundleURL.resolvingSymlinksInPath().path + "/"
        guard binary.resolvingSymlinksInPath().path.hasPrefix(bundlePath) else { return }
        _ = removexattr(binary.path, "com.apple.quarantine", 0)
    }

    /// Spawn the binary detached. Output is retained in the diagnostics
    /// directory; model initialization and backend failures used to disappear
    /// into `/dev/null`, making post-hang investigation impossible.
    func spawn(binary: URL) throws -> pid_t {
        let process = Process()
        process.executableURL = binary
        process.arguments = []
        process.standardInput = FileHandle.nullDevice
        Diagnostics.shared.prepareBackendOutputLog()
        let output = try FileHandle(forWritingTo: Diagnostics.backendLogURL)
        try output.seekToEnd()
        if let marker = "\n--- backend launch \(ISO8601DateFormatter().string(from: Date())) ---\n".data(using: .utf8) {
            try output.write(contentsOf: marker)
        }
        process.standardOutput = output
        process.standardError = output
        // NOT .utility: background QoS invites App Nap, which stalls the
        // backend's timers — whatsmeow's keepalive stops, the WhatsApp
        // socket dies, and messages silently stop flowing. The backend also
        // asserts NSActivityUserInitiated itself (appnap_darwin.go); this
        // keeps the spawn-side signal consistent.
        process.qualityOfService = .userInitiated
        clearQuarantineIfBundled(binary)
        do {
            try process.run()
        } catch {
            try? output.close()
            throw SupervisorError.spawnFailed(underlying: error)
        }
        spawnedLogHandle = output
        return process.processIdentifier
    }

    /// Poll for the socket file every 100 ms until found or timeout.
    func waitForSocket(at path: String, timeout: Duration) async throws -> Bool {
        let nanos = UInt64((timeout.components.seconds * 1_000_000_000) +
                           (timeout.components.attoseconds / 1_000_000_000))
        let interval: UInt64 = 100_000_000 // 100 ms
        var elapsed: UInt64 = 0
        while elapsed < nanos {
            if FileManager.default.fileExists(atPath: path) {
                return true
            }
            try await Task.sleep(nanoseconds: interval)
            elapsed += interval
        }
        return false
    }

    private static func milliseconds(since started: ContinuousClock.Instant) -> Int {
        let parts = started.duration(to: .now).components
        return Int(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
    }
}
