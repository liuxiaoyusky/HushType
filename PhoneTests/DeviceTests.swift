import AVFAudio
import UIKit
import XCTest
@testable import HushPhone

/// Device checks are opt-in. Microphone audio never reaches a dictation session.
@MainActor
final class DeviceTests: XCTestCase {
    private func requireDeviceCheck() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HUSH_DEVICE_CHECK"] == "1",
                          "Run explicitly on the authorized iPhone")
        try XCTSkipUnless(UIApplication.shared.applicationState == .active,
                          "Unlock the phone and keep the test app in the foreground")
    }

    func testPrivateConnection() async throws {
        try requireDeviceCheck()
        guard Pairing.isConfigured else { return XCTFail("Device is not paired") }
        let state = try await Pairing.action("status")
        XCTAssertEqual(state, "私有服务已就绪")
    }

    func testCancelDoesNotReturnText() async throws {
        try requireDeviceCheck()
        var connected = false
        let session = DictationSession(allowLocal: false) { status in
            if status == "已连接私有服务" { connected = true }
        }
        defer { session.cancel() }
        session.start()
        for _ in 0..<55 {
            if connected { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard connected else { return XCTFail("Did not reach server") }
        session.append(Data(count: 3200))
        session.cancel()
        do {
            _ = try await session.finish()
            XCTFail("Cancelled dictation returned a result")
        } catch is CancellationError {}
    }

    func testCancelWhilePreparing() async throws {
        try requireDeviceCheck()
        let phone = PhoneDictation()
        phone.sceneChanged(.active)
        defer { phone.sceneChanged(.background) }
        phone.tryMicrophone()
        XCTAssertEqual(phone.stage, .starting)
        phone.cancel()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(phone.stage, .idle)
        XCTAssertEqual(phone.notice, "已取消听写。")
        XCTAssertNil(phone.previewResult)
    }

    func testMicrophoneStartsAndStops() async throws {
        try requireDeviceCheck()
        if AVAudioApplication.shared.recordPermission == .undetermined {
            guard ProcessInfo.processInfo.environment["HUSH_SHOW_MIC_PROMPT"] == "1" else {
                return XCTFail("Microphone permission has not been requested")
            }
            print("Waiting for microphone permission on this iPhone")
            _ = await AVAudioApplication.requestRecordPermission()
        }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            return XCTFail("Microphone access is disabled in Settings")
        }
        let audio = AVAudioSession.sharedInstance()
        let recorder = PCMRecorder()
        try await audio.beginDictationInput()
        var bytes = 0
        do {
            defer { recorder.stop() }
            try recorder.start { frame in bytes += frame.count }
            try await Task.sleep(for: .milliseconds(850))
        } catch {
            try? await audio.endDictationInput()
            throw error
        }
        let captured = bytes
        try await audio.endDictationInput()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertGreaterThan(captured, 3200, "No audio buffers received")
        XCTAssertEqual(bytes, captured, "Microphone delivered audio after stop")
        print("Mic PCM bytes", captured, "after stop", bytes - captured)
    }
}
