import CryptoKit
import XCTest
@testable import HushPhone

final class BridgeTests: XCTestCase {
    #if targetEnvironment(simulator)
    @MainActor func testOpeningTheAppWithoutAKeyboardRequestDoesNotRecord() throws {
        let bridge = try PhoneBridge()
        guard try bridge.current() == nil else { throw XCTSkip("An exchange is already active") }
        let host = PhoneDictation()
        host.sceneChanged(.active)
        defer { host.sceneChanged(.background) }
        host.receiveRecordingURL(try XCTUnwrap(URL(string: "hushtype://record")))
        XCTAssertEqual(host.stage, .idle)
        XCTAssertFalse(host.keyboardJob)
        XCTAssertNil(try bridge.current())
    }
    #endif

    func testHostGetsFirstChanceAndOpenIsNotRepeated() {
        var handoff = KeyboardHandoff(now: 10)
        XCTAssertEqual(handoff.next(at: 10.05, returned: false), .waiting)
        XCTAssertEqual(handoff.next(at: 10.30, returned: false), .open)
        XCTAssertEqual(handoff.next(at: 10.45, returned: false), .waiting)
        XCTAssertEqual(handoff.next(at: 12, returned: false), .manual)
        XCTAssertEqual(handoff.next(at: 15, returned: false), .manual)
        XCTAssertEqual(handoff.next(at: 16, returned: false, retry: true), .open)
        XCTAssertEqual(handoff.next(at: 16.1, returned: false), .waiting)
    }

    func testKeyboardReentryOrRejectionNeverRelaunchesAutomatically() {
        var returned = KeyboardHandoff(now: 30)
        XCTAssertEqual(returned.next(at: 30.4, returned: true), .manual)
        XCTAssertEqual(returned.next(at: 30.5, returned: false), .manual)
        var rejected = KeyboardHandoff(now: 30)
        XCTAssertEqual(rejected.next(at: 30.4, returned: false), .open)
        rejected.refused()
        XCTAssertEqual(rejected.next(at: 30.45, returned: false), .manual)
        var stale = KeyboardHandoff(now: 30)
        XCTAssertEqual(stale.next(at: 34, returned: false), .manual)
    }

    func testReturnWaitsOnlyForTheInitialSelectionReplay() {
        var settling = KeyboardReturn(now: 10)
        XCTAssertTrue(settling.isPending(at: 10.05))
        settling.changed(at: 10.07)
        XCTAssertTrue(settling.isPending(at: 10.13))
        XCTAssertFalse(settling.isPending(at: 10.21))
        settling.changed(at: 10.30)
        XCTAssertFalse(settling.isPending(at: 10.31))
        var noisy = KeyboardReturn(now: 10)
        for n in 1...11 { noisy.changed(at: 10 + Double(n) * 0.05) }
        XCTAssertFalse(noisy.isPending(at: 10.61))
    }

    private func advanceToProcessing(_ id: UUID, on bridge: PhoneBridge) throws {
        XCTAssertTrue(try bridge.transition(id, from: .requested, to: .starting, lifetime: 10))
        XCTAssertTrue(try bridge.transition(id, from: .starting, to: .recording, lifetime: 10))
        XCTAssertTrue(try bridge.transition(id, from: .recording, to: .stopRequested, lifetime: 10))
        XCTAssertTrue(try bridge.transition(id, from: .stopRequested, to: .processing, lifetime: 10))
    }

    func testRejectsWrongTransactionAndDeliversOnce() throws {
        let bridge = try PhoneBridge()
        let id = UUID()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try bridge.request(id: id, recipientKey: key.publicKey)
        defer { try? bridge.discard(id) }
        XCTAssertFalse(try bridge.transition(UUID(), from: .requested, to: .starting, lifetime: 10))
        try advanceToProcessing(id, on: bridge)
        let sample = "聽日唔得閒，先不要 send。"
        XCTAssertTrue(try bridge.complete(id, text: sample))
        XCTAssertNil(try bridge.current()?.envelope?.ciphertext.range(of: Data(sample.utf8)))
        XCTAssertEqual(try bridge.takeResult(id, recipient: key), sample)
        XCTAssertNil(try bridge.takeResult(id, recipient: key))
        XCTAssertNil(try bridge.current())
    }

    func testCancelAndExpiry() throws {
        let b = try PhoneBridge()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let id = UUID()
        try b.request(id:id, recipientKey:key.publicKey)
        defer { try? b.discard(id) }
        try b.discard(id)
        XCTAssertFalse(try b.complete(id,text:"expired"))
        try b.request(id:id, recipientKey:key.publicKey)
        XCTAssertTrue(try b.transition(id,from:.requested,to:.starting,lifetime:-1))
        XCTAssertNil(try b.current())
    }

    func testLateResultCannotReplaceTheNextRequest() throws {
        let bridge = try PhoneBridge()
        let first = UUID(), second = UUID()
        let key = Curve25519.KeyAgreement.PrivateKey()
        defer {
            try? bridge.discard(first)
            try? bridge.discard(second)
        }
        try bridge.request(id: first, recipientKey: key.publicKey)
        try advanceToProcessing(first, on: bridge)
        try bridge.discard(first)
        try bridge.request(id: second, recipientKey: key.publicKey)
        XCTAssertFalse(try bridge.complete(first, text: "old"))
        try bridge.fail(first, .interrupted)
        try bridge.discard(first)
        XCTAssertNil(try bridge.takeResult(first, recipient: key))
        let live = try XCTUnwrap(bridge.current())
        XCTAssertEqual(live.id, second)
        XCTAssertEqual(live.phase, .requested)
        XCTAssertNil(live.envelope)
    }

    func testRecreatedKeyboardCannotDecryptPreviousResult() throws {
        let bridge = try PhoneBridge()
        let id = UUID()
        let original = Curve25519.KeyAgreement.PrivateKey()
        let replacement = Curve25519.KeyAgreement.PrivateKey()
        try bridge.request(id: id, recipientKey: original.publicKey)
        defer { try? bridge.discard(id) }
        try advanceToProcessing(id, on: bridge)
        XCTAssertTrue(try bridge.complete(id, text: "test"))
        XCTAssertThrowsError(try bridge.takeResult(id, recipient: replacement))
        XCTAssertNil(try bridge.takeResult(id, recipient: original))
        XCTAssertNil(try bridge.current())
    }

    func testAppSwitchWaitsForTheOriginalKeyboardBeforeRecordingCanFinish() throws {
        let bridge = try PhoneBridge()
        let id = UUID()
        let key = Curve25519.KeyAgreement.PrivateKey()
        defer { try? bridge.discard(id) }
        try bridge.request(id: id, recipientKey: key.publicKey)
        XCTAssertTrue(try bridge.transition(id, from: .requested, to: .starting, lifetime: 10))
        XCTAssertTrue(try bridge.transition(id, from: .starting, to: .awaitingReturn, lifetime: 10))
        XCTAssertFalse(try bridge.transition(id, from: .recording, to: .stopRequested, lifetime: 10))
        XCTAssertFalse(try bridge.transition(UUID(), from: .awaitingReturn, to: .recording, lifetime: 10))
        XCTAssertTrue(try bridge.transition(id, from: .awaitingReturn, to: .recording, lifetime: 10))
        XCTAssertTrue(try bridge.transition(id, from: .recording, to: .stopRequested, lifetime: 10))
    }

    func testAbandonedAppSwitchExpiresWithoutDelivering() throws {
        let bridge = try PhoneBridge()
        let id = UUID()
        let key = Curve25519.KeyAgreement.PrivateKey()
        defer { try? bridge.discard(id) }
        try bridge.request(id: id, recipientKey: key.publicKey)
        XCTAssertTrue(try bridge.transition(id, from: .requested, to: .starting, lifetime: 10))
        XCTAssertTrue(try bridge.transition(id, from: .starting, to: .awaitingReturn, lifetime: -1))
        XCTAssertFalse(try bridge.transition(id, from: .awaitingReturn, to: .recording, lifetime: 10))
        XCTAssertNil(try bridge.current())
    }

    func testHostRecoveryOnlyClearsInterruptedRecordings() throws {
        let bridge = try PhoneBridge()
        let first = UUID(), second = UUID()
        let key = Curve25519.KeyAgreement.PrivateKey()
        defer {
            try? bridge.discard(first)
            try? bridge.discard(second)
        }
        try bridge.request(id: first, recipientKey: key.publicKey)
        try bridge.discardInterruptedJob()
        XCTAssertEqual(try bridge.current()?.phase, .requested)
        try advanceToProcessing(first, on: bridge)
        try bridge.discardInterruptedJob()
        XCTAssertNil(try bridge.current())
        try bridge.request(id: second, recipientKey: key.publicKey)
        try advanceToProcessing(second, on: bridge)
        XCTAssertTrue(try bridge.complete(second, text: "test"))
        try bridge.discardInterruptedJob()
        XCTAssertEqual(try bridge.takeResult(second, recipient: key), "test")
    }
}
