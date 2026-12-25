import Foundation
import OSLog

/// Durable diagnostics for work that can make the app appear frozen.
///
/// OSLog remains useful while developing, but it is awkward to inspect after
/// a user-visible hang. These entries are also appended to a bounded text file
/// at `~/Library/Logs/Parley/Parley.log` so a timing trail survives relaunch.
final class Diagnostics: @unchecked Sendable {
    static let shared = Diagnostics()

    static let directoryURL: URL = {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Logs/Parley", isDirectory: true)
    }()

    static let appLogURL = directoryURL.appendingPathComponent("Parley.log")
    static let backendLogURL = directoryURL.appendingPathComponent("backend.log")
    static let appSnapshotURL = directoryURL.appendingPathComponent("app-hang.sample.txt")

    private let osLog = Logger(subsystem: "io.github.machucacodes.parley", category: "diagnostics")
    private let writeQueue = DispatchQueue(label: "io.github.machucacodes.parley.diagnostics", qos: .utility)
    private let timestampFormatter = ISO8601DateFormatter()
    private let heartbeatQueue = DispatchQueue(label: "io.github.machucacodes.parley.heartbeat", qos: .utility)
    private let heartbeatLock = NSLock()
    private var heartbeatOutstanding = false
    private var heartbeatStartedAt: ContinuousClock.Instant?
    private var heartbeatCaptured = false
    private var heartbeatTimer: DispatchSourceTimer?

    private init() {
        prepareLog(at: Self.appLogURL)
    }

    func start() {
        info("lifecycle", "app diagnostics started; log=\(Self.appLogURL.path)")
        startResponsivenessMonitor()
    }

    func debug(_ category: String, _ message: String) {
        osLog.debug("[\(category, privacy: .public)] \(message, privacy: .public)")
        append(level: "DEBUG", category: category, message: message)
    }

    func info(_ category: String, _ message: String) {
        osLog.info("[\(category, privacy: .public)] \(message, privacy: .public)")
        append(level: "INFO", category: category, message: message)
    }

    func warning(_ category: String, _ message: String) {
        osLog.warning("[\(category, privacy: .public)] \(message, privacy: .public)")
        append(level: "WARN", category: category, message: message)
    }

    func error(_ category: String, _ message: String) {
        osLog.error("[\(category, privacy: .public)] \(message, privacy: .public)")
        append(level: "ERROR", category: category, message: message)
    }

    func prepareBackendOutputLog() {
        prepareLog(at: Self.backendLogURL)
    }

    /// Ask the backend to write its goroutine stacks to `backend.log` (it does
    /// so on SIGINFO). Done only after a severe stall, for hang diagnosis.
    func captureBackendStacks(reason: String) {
        guard
            let text = try? String(contentsOf: BackendSupervisor.pidURL, encoding: .utf8),
            let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
            pid > 0
        else {
            warning("diagnostics", "backend stack snapshot skipped: no backend pid reason=\(reason)")
            return
        }
        if kill(pid, SIGINFO) == 0 {
            info("diagnostics", "requested backend stack dump into backend.log pid=\(pid) reason=\(reason)")
        } else {
            warning("diagnostics", "backend stack snapshot failed errno=\(errno) reason=\(reason)")
        }
    }

    /// Save a native stack sample when the main actor stops servicing work.
    /// This runs on a utility queue, so it can still capture the process while
    /// SwiftUI itself is wedged. The latest sample replaces the previous one to
    /// keep diagnostics bounded.
    func captureApplicationStacks(reason: String) {
        info("diagnostics", "requesting application stack sample reason=\(reason)")
        let pid = ProcessInfo.processInfo.processIdentifier
        writeQueue.async { [self] in
            try? FileManager.default.removeItem(at: Self.appSnapshotURL)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            process.arguments = [String(pid), "3", "10", "-file", Self.appSnapshotURL.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                append(
                    level: process.terminationStatus == 0 ? "INFO" : "WARN",
                    category: "diagnostics",
                    message: "application stack sample finished status=\(process.terminationStatus) file=\(Self.appSnapshotURL.path)"
                )
            } catch {
                append(level: "WARN", category: "diagnostics", message: "application stack sample failed error=\(error.localizedDescription)")
            }
        }
    }

    /// A stable, non-reversible label for correlating a chat/message across
    /// entries without writing phone numbers, JIDs, or message bodies to disk.
    func token(for value: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(format: "%016llx", hash)
    }

    private func append(level: String, category: String, message: String) {
        writeQueue.async { [self] in
            let timestamp = timestampFormatter.string(from: Date())
            let line = "\(timestamp) [\(level)] [\(category)] \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            do {
                let handle = try FileHandle(forWritingTo: Self.appLogURL)
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.close()
            } catch {
                // Avoid recursively trying to record a logging failure.
            }
        }
    }

    private func prepareLog(at url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.directoryURL, withIntermediateDirectories: true)
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size > 5 * 1_024 * 1_024 {
            let previous = url.appendingPathExtension("previous")
            try? fm.removeItem(at: previous)
            try? fm.moveItem(at: url, to: previous)
        }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
    }

    /// Only one ping may wait for the main queue at a time. When it finally
    /// runs, the elapsed duration tells us how long the UI executor was unable
    /// to service work, even if the user had to force their way out of a stall.
    private func startResponsivenessMonitor() {
        guard heartbeatTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: heartbeatQueue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.heartbeatLock.lock()
            if self.heartbeatOutstanding {
                let elapsed = self.heartbeatStartedAt.map { $0.duration(to: .now).seconds } ?? 0
                let shouldCapture = elapsed >= 5 && !self.heartbeatCaptured
                if shouldCapture { self.heartbeatCaptured = true }
                self.heartbeatLock.unlock()
                if shouldCapture {
                    let reason = "main-actor-unresponsive-\(Int(elapsed * 1_000))ms"
                    self.captureBackendStacks(reason: reason)
                    self.captureApplicationStacks(reason: reason)
                }
                return
            }
            self.heartbeatOutstanding = true
            self.heartbeatStartedAt = .now
            self.heartbeatCaptured = false
            self.heartbeatLock.unlock()

            let started = ContinuousClock.now
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let elapsed = started.duration(to: .now).seconds
                self.heartbeatLock.lock()
                self.heartbeatOutstanding = false
                self.heartbeatStartedAt = nil
                self.heartbeatLock.unlock()
                if elapsed >= 1.0 {
                    self.warning("responsiveness", "main actor stall detected duration_ms=\(Int(elapsed * 1_000))")
                }
            }
        }
        heartbeatTimer = timer
        timer.resume()
    }
}

extension Duration {
    fileprivate var seconds: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
