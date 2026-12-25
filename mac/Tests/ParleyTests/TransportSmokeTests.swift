import Foundation
import Testing
@testable import Parley

/// Live smoke test against a running backend. Skipped if the env var isn't
/// set so the suite can run on a vanilla checkout.
///
/// Run with:
///   `PARLEY_RUN_LIVE_TESTS=1 swift test`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLEY_RUN_LIVE_TESTS"] == "1"))
@available(macOS 15.0, *)
struct TransportSmokeTests {
    @Test func connectsAndReceivesAtLeastOneEvent() async throws {
        let path = try await BackendSupervisor.shared.ensureRunning()
        #expect(!path.isEmpty)

        let received = AsyncEventCollector()
        let conn = EventStreamConnection(
            socketPath: path,
            onEvent: { event in await received.append(event) },
            onStateChange: { _ in }
        )

        let runTask = Task { try await conn.run() }
        defer { runTask.cancel() }

        // The backend sends a ChatList + StatusUpdate immediately after the
        // handshake. Wait up to 5 s.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if await received.count > 0 { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let count = await received.count
        #expect(count > 0, "expected at least one event from backend")
    }
}

private actor AsyncEventCollector {
    private(set) var events: [Parley_ServerEvent] = []
    var count: Int { events.count }
    func append(_ event: Parley_ServerEvent) { events.append(event) }
}
