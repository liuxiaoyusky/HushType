import ActivityKit
import AppIntents
import UIKit
import XCTest
@testable import HushPhone

@MainActor
final class ActivityTests: XCTestCase {
    func testOnlyTimingAndPhaseInStatus() throws {
        let now = Date()
        for phase in [DictationActivity.ContentState.Phase.returning, .recording, .processing, .standby] {
            let state = DictationActivity.ContentState(phase: phase, start: now, end: now.addingTimeInterval(60))
            let data = try JSONEncoder().encode(state)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(Set(fields.keys), ["phase", "start", "end"])
            XCTAssertEqual(try JSONDecoder().decode(DictationActivity.ContentState.self, from: data), state)
        }
    }

    func testExpiredStatusDoesNotLaunch() {
        let status = ListeningActivity()
        status.show(.standby, until: .distantPast) { XCTFail("No valid session") }
        XCTAssertNil(status.session)
    }

    // Does not instantiate a recorder or a dictation connection.
    func testLiveStatusLifecycle() async throws {
        #if !targetEnvironment(simulator)
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HUSH_ACTIVITY_CHECK"] == "1")
        #endif
        try XCTSkipUnless(UIApplication.shared.applicationState == .active)
        try XCTSkipUnless(ActivityAuthorizationInfo().areActivitiesEnabled, "Live Activities disabled")
        let status = ListeningActivity()
        defer { status.stop() }
        let limit = Date().addingTimeInterval(30)
        var closed = 0
        status.show(.returning, until: limit) {
            closed += 1
            status.stop()
        }
        let session = try XCTUnwrap(status.session)
        func activity() -> Activity<DictationActivity>? {
            Activity<DictationActivity>.activities.first { $0.attributes.session == session }
        }
        for _ in 0..<30 where activity()?.activityState != .active {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(activity()?.activityState, .active)
        XCTAssertEqual(activity()?.content.state.phase, .returning)
        _ = try await StopDictationIntent(session: UUID()).perform()
        XCTAssertEqual(status.session, session)
        XCTAssertEqual(closed, 0)
        status.show(.standby, until: limit) { XCTFail("Unexpected replacement") }
        for _ in 0..<30 where activity()?.content.state.phase != .standby {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(activity()?.content.state.phase, .standby)
        XCTAssertEqual(status.session, session)
        _ = try await StopDictationIntent(session: session).perform()
        _ = try await StopDictationIntent(session: session).perform()
        XCTAssertEqual(closed, 1)
        XCTAssertNil(status.session)
        for _ in 0..<30 where activity()?.activityState == .active {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNotEqual(activity()?.activityState, .active)
    }
}
