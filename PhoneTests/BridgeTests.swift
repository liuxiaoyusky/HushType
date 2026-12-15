import AVFAudio
import CryptoKit
import XCTest
@testable import HushPhone

final class BridgeTests: XCTestCase {
    func testStandbyChoicesKeepExistingPreferencesAndRequireOptIn() {
        XCTAssertEqual(StandbyDuration.allCases.map(\.rawValue), [0, 60, 300, 900, 3600])
        XCTAssertEqual(StandbyDuration.allCases.map(\.title), ["每句关闭", "1 分钟", "5 分钟", "15 分钟", "1 小时"])
        for value in StandbyDuration.allCases {
            XCTAssertEqual(StandbyDuration(savedSeconds: value.rawValue), value)
        }
        for unsupported in [-1, 1, 1800, 3601] {
            XCTAssertEqual(StandbyDuration(savedSeconds: unsupported), .off)
        }
    }

    func testExtendedStandbyCountdownAndDeadline() {
        for duration in [StandbyDuration.fifteenMinutes, .oneHour] {
            let start = Date()
            let standby = PhoneBridge.Standby(seconds: TimeInterval(duration.rawValue))
            XCTAssertEqual(standby.expires.timeIntervalSince(start), Double(duration.rawValue), accuracy: 1)
            let end = standby.expires
            let initial = end.addingTimeInterval(-Double(duration.rawValue))
            XCTAssertEqual(standby.countdown(at: initial), duration == .oneHour ? "60:00" : "15:00")
            XCTAssertEqual(standby.countdown(at: end.addingTimeInterval(-61)), "1:01")
            XCTAssertEqual(standby.countdown(at: end.addingTimeInterval(-0.1)), "0:01")
            XCTAssertEqual(standby.countdown(at: end), "0:00")
            XCTAssertEqual(standby.countdown(at: end.addingTimeInterval(1)), "0:00")
            let tap = PhoneBridge.Exchange(id: UUID(), recipientKey: Data(), standbyID: standby.id,
                                           phase: .requested, expires: end.addingTimeInterval(0.5))
            XCTAssertTrue(standby.accepts(tap, now: end.addingTimeInterval(-0.1)))
            XCTAssertFalse(standby.accepts(tap, now: end))
        }
    }

    #if targetEnvironment(simulator)
    @MainActor func testStandbyRequiresConfirmedSystemMute() throws {
        let app = AVAudioApplication.shared
        guard !app.isInputMuted else { throw XCTSkip("Another test is muting the application") }
        let accepted = PhoneDictation.requestSystemMute()
        defer { if accepted { try? app.setInputMuted(false) } }
        // Simulators can return unimpErr (-4). Never advertise a warm session
        // on a platform that cannot enforce mute.
        XCTAssertEqual(accepted, app.isInputMuted)
        if accepted { XCTAssertFalse(PhoneDictation.requestSystemMute()) }
    }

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

    func testPausedKeyboardOnlyAcceptsItsOwnFreshTap() throws {
        let bridge = try PhoneBridge()
        let mode = PhoneBridge.Standby(seconds: 60)
        let id = UUID(), recipient = Curve25519.KeyAgreement.PrivateKey()
        try bridge.publish(mode)
        defer { try? bridge.dismiss(mode.id); try? bridge.discard(id) }
        XCTAssertEqual(try bridge.standby(), mode)
        try bridge.request(id: id, recipientKey: recipient.publicKey, standbyID: mode.id)
        let tap = try XCTUnwrap(bridge.current())
        XCTAssertLessThanOrEqual(tap.expires.timeIntervalSinceNow, PhoneBridge.inPlaceWindow)
        XCTAssertTrue(mode.accepts(tap))
        XCTAssertFalse(mode.accepts(tap, now: Date().addingTimeInterval(2)))
        XCTAssertFalse(PhoneBridge.Standby(seconds: 60).accepts(tap))
        XCTAssertFalse(mode.accepts(tap, now: mode.expires))
        XCTAssertTrue(try bridge.transition(id, from: .requested, to: .starting, lifetime: 10))
        XCTAssertFalse(mode.accepts(try XCTUnwrap(bridge.current())))
        try bridge.dismiss(UUID())
        XCTAssertEqual(try bridge.standby(), mode)
        try bridge.dismiss(mode.id)
        XCTAssertNil(try bridge.standby())
        XCTAssertEqual(try bridge.current()?.id, id)
    }

    func testExpiredStandbyDoesNotAuthorizeAnOrdinaryRequest() throws {
        let bridge = try PhoneBridge()
        let mode = PhoneBridge.Standby(seconds: -1)
        let id = UUID(), recipient = Curve25519.KeyAgreement.PrivateKey()
        try bridge.publish(mode)
        defer { try? bridge.dismiss(mode.id); try? bridge.discard(id) }
        XCTAssertNil(try bridge.standby())
        try bridge.request(id: id, recipientKey: recipient.publicKey)
        XCTAssertFalse(PhoneBridge.Standby(seconds: 60).accepts(try XCTUnwrap(bridge.current())))
    }

    func testWarmTapCannotUnexpectedlySwitchAppsIfHostWasKilled() {
        var tap = KeyboardHandoff(now: 0, inPlace: true)
        XCTAssertEqual(tap.next(at: 0.3, returned: false), .waiting)
        XCTAssertEqual(tap.next(at: 1.3, returned: false), .manual)
        XCTAssertEqual(tap.next(at: 4, returned: false), .manual)
        XCTAssertEqual(tap.next(at: 5, returned: false, retry: true), .open)
    }

    #if targetEnvironment(simulator)
    @MainActor func testWarmTapNeverStartsAReplacementHost() throws {
        let bridge = try PhoneBridge()
        guard try bridge.current() == nil else { throw XCTSkip("An exchange is already active") }
        let mode = PhoneBridge.Standby(seconds: 60)
        let id = UUID()
        try bridge.publish(mode)
        defer { try? bridge.discard(id); try? bridge.dismiss(mode.id) }
        try bridge.request(id: id, recipientKey: Curve25519.KeyAgreement.PrivateKey().publicKey, standbyID: mode.id)
        let host = PhoneDictation()
        host.sceneChanged(.active)
        defer { host.sceneChanged(.background) }
        XCTAssertNil(try bridge.standby())
        XCTAssertNil(try bridge.current())
        XCTAssertEqual(host.stage, .idle)
        XCTAssertFalse(host.keyboardJob)
    }

    @MainActor func testRelaunchForgetsStandbyWithoutAnAudioEngine() throws {
        let bridge = try PhoneBridge()
        guard try bridge.current() == nil else { throw XCTSkip("An exchange is already active") }
        let mode = PhoneBridge.Standby(seconds: 60)
        try bridge.publish(mode)
        defer { try? bridge.dismiss(mode.id) }
        let host = PhoneDictation()
        host.sceneChanged(.active)
        defer { host.sceneChanged(.background) }
        XCTAssertEqual(host.stage, .idle)
        XCTAssertNil(try bridge.standby())
        XCTAssertNil(host.standby)
    }
    #endif

    private func advanceToProcessing(_ id: UUID, on bridge: PhoneBridge) throws {
        XCTAssertTrue(try bridge.transition(id, from: .requested, to: .starting, lifetime: 10))
        XCTAssertTrue(try bridge.transition(id, from: .starting, to: .recording, lifetime: 10))
        XCTAssertTrue(try bridge.transition(id, from: .recording, to: .stopRequested, lifetime: 10))
        XCTAssertTrue(try bridge.transition(id, from: .stopRequested, to: .processing, lifetime: 10))
    }

    func testPreviewIsEncryptedReplacedAndNeverDeliveredAsTheResult() throws {
        let bridge = try PhoneBridge()
        let id = UUID(), key = Curve25519.KeyAgreement.PrivateKey()
        try bridge.request(id: id, recipientKey: key.publicKey)
        defer { try? bridge.discard(id) }
        try bridge.publishPreview(id, text: "too early")
        XCTAssertNil(try bridge.current()?.preview)
        XCTAssertTrue(try bridge.transition(id, from: .requested, to: .recording, lifetime: 10))
        let expires = try XCTUnwrap(bridge.current()?.expires)
        try bridge.publishPreview(UUID(), text: "wrong request")
        XCTAssertNil(try bridge.current()?.preview)
        let first = "明天下午三点，先别发给客户"
        try bridge.publishPreview(id, text: first)
        let live = try XCTUnwrap(bridge.current())
        XCTAssertEqual(live.expires, expires)
        XCTAssertNil(live.envelope)
        XCTAssertNil(try XCTUnwrap(live.preview).ciphertext.range(of: Data(first.utf8)))
        XCTAssertEqual(try live.previewText(recipient: key), first)
        XCTAssertThrowsError(try live.previewText(recipient: .init()))
        XCTAssertNil(try bridge.takeResult(id, recipient: key))
        try bridge.publishPreview(id, text: "不对，四点半")
        XCTAssertEqual(try bridge.current()?.previewText(recipient: key), "不对，四点半")
        XCTAssertTrue(try bridge.transition(id, from: .recording, to: .stopRequested, lifetime: 10))
        try bridge.publishPreview(id, text: "late")
        XCTAssertNil(try bridge.current()?.preview)
        XCTAssertTrue(try bridge.transition(id, from: .stopRequested, to: .processing, lifetime: 10))
        try bridge.publishPreview(id, text: "迟到的预览")
        XCTAssertNil(try bridge.current()?.preview)
        try bridge.publishPreview(id, text: "原稿", transcript: true)
        XCTAssertEqual(try bridge.current()?.previewText(recipient: key), "原稿")
        XCTAssertNil(try bridge.takeResult(id, recipient: key))
        XCTAssertTrue(try bridge.complete(id, text: "明天下午四点半，先别发给客户。"))
        var swapped = try XCTUnwrap(bridge.current())
        XCTAssertNil(swapped.preview)
        swapped.phase = .recording
        swapped.preview = swapped.envelope
        XCTAssertThrowsError(try swapped.previewText(recipient: key))
        XCTAssertEqual(try bridge.takeResult(id, recipient: key), "明天下午四点半，先别发给客户。")
        XCTAssertNil(try bridge.takeResult(id, recipient: key))
    }

    func testDraftOnlyUsesTheCurrentLineAndRejectsSensitiveText() {
        XCTAssertEqual(PhoneBridge.draftSuffix("旧段落\n关于 HushType"), "关于 HushType")
        XCTAssertEqual(PhoneBridge.draftSuffix("a" + String(repeating: "我", count: 80)), String(repeating: "我", count: 80))
        for text in [nil, "", "不可读\n", "验证码 236541", "Password: secret", "sk-proj-long-key",
                     "Bearer hidden", "https://example.test/?token=private", "123456", "上一条\n   "] {
            XCTAssertNil(PhoneBridge.draftSuffix(text))
        }
    }

    func testContextIsEncryptedOneShotAndBoundToRecording() throws {
        let bridge = try PhoneBridge()
        let id = UUID(), keyboard = Curve25519.KeyAgreement.PrivateKey(), host = Curve25519.KeyAgreement.PrivateKey()
        try bridge.request(id: id, recipientKey: keyboard.publicKey)
        defer { try? bridge.discard(id) }
        let text = "草稿里的 HushType"
        try bridge.requestContext(id, key: host.publicKey)
        XCTAssertNil(try bridge.current()?.contextKey)
        XCTAssertTrue(try bridge.transition(id, from: .requested, to: .recording, lifetime: 10))
        let expires = try XCTUnwrap(bridge.current()).expires
        try bridge.offerContext(id, text: text)
        XCTAssertNil(try bridge.current()?.context)
        try bridge.requestContext(id, key: host.publicKey)
        try bridge.offerContext(UUID(), text: text)
        XCTAssertNil(try bridge.current()?.context)
        try bridge.offerContext(id, text: text)
        try bridge.offerContext(id, text: "不会覆盖")
        var recording = try XCTUnwrap(bridge.current())
        XCTAssertNil(recording.contextKey)
        XCTAssertEqual(recording.expires, expires)
        XCTAssertNil(try XCTUnwrap(recording.context).ciphertext.range(of: Data(text.utf8)))
        recording.preview = recording.context
        XCTAssertThrowsError(try recording.previewText(recipient: host))
        XCTAssertNil(try bridge.takeContext(UUID(), recipient: host))
        XCTAssertEqual(try bridge.takeContext(id, recipient: host), text)
        XCTAssertNil(try bridge.takeContext(id, recipient: host))
        XCTAssertNil(try bridge.current()?.context)
        XCTAssertNil(try bridge.current()?.envelope)
        try bridge.requestContext(id, key: host.publicKey)
        try bridge.offerContext(id, text: text)
        XCTAssertTrue(try bridge.transition(id, from: .recording, to: .stopRequested, lifetime: 10))
        XCTAssertNil(try bridge.current()?.context)
        XCTAssertNil(try bridge.current()?.contextKey)
        XCTAssertNil(try bridge.takeContext(id, recipient: host))
    }

    func testPreviewClearsOnFailureAndCancellation() throws {
        let bridge = try PhoneBridge()
        for cancel in [false, true] {
            let id = UUID(), key = Curve25519.KeyAgreement.PrivateKey()
            try bridge.request(id: id, recipientKey: key.publicKey)
            defer { try? bridge.discard(id) }
            XCTAssertTrue(try bridge.transition(id, from: .requested, to: .recording, lifetime: 10))
            try bridge.publishPreview(id, text: "只显示在键盘")
            XCTAssertNotNil(try bridge.current()?.preview)
            if cancel { try bridge.discard(id) } else { try bridge.fail(id, .interrupted) }
            try bridge.publishPreview(id, text: "late")
            XCTAssertNil(try bridge.current()?.preview)
            XCTAssertNil(try bridge.takeResult(id, recipient: key))
        }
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
        XCTAssertTrue(try bridge.transition(id, from: .awaitingReturn, to: .returned, lifetime: 10))
        XCTAssertFalse(try bridge.transition(id, from: .recording, to: .stopRequested, lifetime: 10))
        XCTAssertTrue(try bridge.transition(id, from: .returned, to: .recording, lifetime: 10))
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
