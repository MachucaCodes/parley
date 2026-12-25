import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2

/// Drives the dedicated `Login` RPC. Yields a stream of `Phase`s the view
/// model can render. The connection lifetime is one login attempt per call —
/// re-invoke `run()` to retry. PRD §4.4.
@available(macOS 15.0, *)
public actor LoginService {
    /// Coarse phase the UI cares about. We collapse the three terminal arms
    /// (success/timeout/error) into separate cases for clarity.
    public enum Phase: Sendable, Equatable {
        case starting
        case waitingForQR
        case qrCode(Data)
        case success
        case timeout
        case error(String)
        case disconnected
    }

    private let socketPath: @Sendable () async -> String?
    private var task: Task<Void, Never>?

    public init(socketPath: @escaping @Sendable () async -> String?) {
        self.socketPath = socketPath
    }

    /// Returns an `AsyncStream` of phases. The stream finishes once the RPC
    /// concludes (success / timeout / error / disconnect). Cancelling the
    /// returned task stops the RPC.
    public func run() async -> AsyncStream<Phase> {
        AsyncStream { continuation in
            let task = Task {
                let started = ContinuousClock.now
                Diagnostics.shared.info("login", "login stream started")
                continuation.yield(.starting)
                do {
                    guard let path = await self.socketPath() else {
                        continuation.yield(.error("No backend socket available"))
                        continuation.finish()
                        return
                    }
                    let transport = try HTTP2ClientTransport.Posix(
                        target: .unixDomainSocket(path: path),
                        transportSecurity: .plaintext
                    )
                    try await withGRPCClient(transport: transport) { grpcClient in
                        let client = Parley_Parley.Client(wrapping: grpcClient)
                        try await client.login(Parley_LoginRequest()) { response in
                            continuation.yield(.waitingForQR)
                            for try await event in response.messages {
                                switch event.event {
                                case .qrCode(let qr):
                                    continuation.yield(.qrCode(qr.pngData))
                                case .success:
                                    Diagnostics.shared.info("login", "login succeeded duration_ms=\(Self.milliseconds(since: started))")
                                    continuation.yield(.success)
                                case .timeout:
                                    Diagnostics.shared.warning("login", "login timed out duration_ms=\(Self.milliseconds(since: started))")
                                    continuation.yield(.timeout)
                                case .error(let err):
                                    Diagnostics.shared.error("login", "backend login error duration_ms=\(Self.milliseconds(since: started)) error=\(err.message)")
                                    continuation.yield(.error(err.message))
                                case .none:
                                    break
                                }
                            }
                        }
                    }
                    continuation.yield(.disconnected)
                } catch {
                    Diagnostics.shared.error("login", "login stream failed duration_ms=\(Self.milliseconds(since: started)) error=\(error.localizedDescription)")
                    continuation.yield(.error(error.localizedDescription))
                }
                continuation.finish()
            }
            self.task = task
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }

    private static func milliseconds(since started: ContinuousClock.Instant) -> Int {
        let parts = started.duration(to: .now).components
        return Int(Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15)
    }
}
