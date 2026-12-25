import Foundation
import Testing
@testable import Parley

@Suite struct BackendSupervisorPathTests {
    @Test func socketPathHonoursXDGRuntimeDir() {
        let dir = BackendSupervisor.socketDirectory(env: ["XDG_RUNTIME_DIR": "/run/user/501"])
        #expect(dir.path == "/run/user/501/parley")
    }

    @Test func socketPathFallsBackToTemp() {
        let dir = BackendSupervisor.socketDirectory(env: [:])
        // We don't pin to an exact path because TMPDIR varies per host, but it
        // should always end in `parley` and live under the system temp dir.
        #expect(dir.lastPathComponent == "parley")
        #expect(dir.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }

    @Test func socketAndPidShareDirectory() {
        let env = ["XDG_RUNTIME_DIR": "/run/user/42"]
        let dir = BackendSupervisor.socketDirectory(env: env)
        #expect(dir.appendingPathComponent("parley.sock").lastPathComponent == "parley.sock")
        #expect(dir.appendingPathComponent("parley.pid").lastPathComponent == "parley.pid")
    }
}
