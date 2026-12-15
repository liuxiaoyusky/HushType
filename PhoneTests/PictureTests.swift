import AVKit
import UIKit
import XCTest
@testable import HushPhone

@MainActor
final class PictureTests: XCTestCase {
    func testStatusVideoRendersWithoutAMicrophone() async throws {
        let picture = VoicePicture()
        let view = try mount(picture)
        defer { picture.stop(); view.removeFromSuperview() }
        picture.update(.ready(Date().addingTimeInterval(300)))
        for _ in 0..<20 where !picture.layer.isReadyForDisplay {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(picture.layer.isReadyForDisplay)
        XCTAssertFalse(picture.active)
        picture.update(.listening(Date()))
        picture.update(.processing)
        picture.update(.ready(.distantFuture))
        XCTAssertNotEqual(picture.layer.sampleBufferRenderer.status, .failed)
    }

    private func mount(_ picture: VoicePicture) throws -> UIView {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        let window = try XCTUnwrap(scene?.keyWindow)
        let view = VoicePicturePreview.Surface(frame: CGRect(x: 12, y: 100, width: 240, height: 118))
        view.layer.addSublayer(picture.layer)
        window.addSubview(view)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        return view
    }

    #if !targetEnvironment(simulator)
    // Isolated from dictation and networking. Only run with the phone owner's consent.
    func testPictureMicrophoneCycle() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["HUSH_DEVICE_CHECK"] == "1" && env["HUSH_PICTURE_INPUT_CHECK"] == "1")
        try XCTSkipUnless(UIApplication.shared.applicationState == .active && VoicePicture.supported)
        guard AVAudioApplication.shared.recordPermission == .granted else {
            return XCTFail("Grant microphone access in the app first")
        }
        let audio = AVAudioSession.sharedInstance()
        let picture = VoicePicture()
        let view = try mount(picture)
        defer { view.removeFromSuperview() }
        try await audio.beginDictationInput(forPicture: true)
        do {
            defer { picture.stop() }
            let limit = Date().addingTimeInterval(300)
            let opened = await picture.start(until: limit) {}
            guard opened else { throw HushError.audio }
            var bytes = 0
            for _ in 0..<2 {
                picture.update(.ready(limit))
                let before = bytes
                try await Task.sleep(for: .milliseconds(450))
                XCTAssertEqual(bytes, before)
                guard picture.active, UIApplication.shared.isProtectedDataAvailable else { throw HushError.audio }
                let mic = PCMRecorder()
                do {
                    defer { mic.stop() }
                    try mic.start { bytes += $0.count }
                    picture.update(.listening(Date()))
                    try await Task.sleep(for: .milliseconds(850))
                }
                let stopped = bytes
                picture.update(.ready(limit))
                try await Task.sleep(for: .milliseconds(350))
                XCTAssertFalse(mic.isRunning)
                XCTAssertGreaterThan(stopped - before, 3200)
                XCTAssertEqual(bytes, stopped)
                print("Microphone bytes", stopped - before, "after stop", bytes - stopped)
            }
        } catch {
            try? await audio.endDictationInput()
            throw error
        }
        try await audio.endDictationInput()
        XCTAssertFalse(picture.active)
    }
    #endif
}
