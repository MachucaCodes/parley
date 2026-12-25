import Testing
@testable import Parley

@Test func messageKindIsExhaustive() {
    // Each case should have a unique raw value. Anchors the exhaustive
    // switch policy enforced across the codebase.
    let all = MessageKind.allCases.map(\.rawValue)
    #expect(Set(all).count == all.count)
    #expect(all.count == 7)
}
