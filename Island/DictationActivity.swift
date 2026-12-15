import ActivityKit
import AppIntents
import Foundation

/// Only timing and microphone state can cross into the system UI.
struct DictationActivity: ActivityAttributes {
    let session: UUID

    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable {
            case returning, recording, processing, standby
        }
        let phase: Phase
        let start: Date
        let end: Date
    }
}

struct StopDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "结束轻声听写"
    static let isDiscoverable = false
    static let stop = Notification.Name("HushType.EndLiveDictation")

    @Parameter(title: "听写会话") var session: String

    init() {}
    init(session: UUID) { self.session = session.uuidString }

    @MainActor
    func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: Self.stop, object: session)
        return .result()
    }
}
