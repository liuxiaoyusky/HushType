import CryptoKit
import XCTest
@testable import HushPhone

final class BridgeTests: XCTestCase {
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
