import ActivityKit
import Combine
import UIKit

@MainActor
final class ListeningActivity {
    typealias Status = DictationActivity.ContentState
    private var current: Activity<DictationActivity>?
    private var observation: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    private var stopRequest: AnyCancellable?

    var session: UUID? { current?.attributes.session }

    // A relaunched host must not show a previous microphone as still active.
    static func clearPreviousSessions() {
        for item in Activity<DictationActivity>.activities {
            Task { await item.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func show(_ phase: Status.Phase, until end: Date, onDismiss: @escaping () -> Void) {
        let now = Date()
        guard now < end else { stop(); return }
        let state = Status(phase: phase, start: now, end: end)
        let content = ActivityContent(state: state, staleDate: end)
        if let current {
            let previous = pending
            pending = Task {
                await previous?.value
                guard !Task.isCancelled else { return }
                await current.update(content)
            }
            return
        }
        // ActivityKit is an optional display. It never authorizes microphone access.
        guard UIApplication.shared.applicationState == .active,
              ActivityAuthorizationInfo().areActivitiesEnabled,
              let item = try? Activity.request(attributes: DictationActivity(session: UUID()),
                                               content: content, pushType: nil) else { return }
        current = item
        // LiveActivityIntent runs in the app even when its view is in the background.
        stopRequest = NotificationCenter.default.publisher(for: StopDictationIntent.stop)
            .sink { [weak self] event in
                guard let token = event.object as? String, self?.session?.uuidString == token else { return }
                onDismiss()
            }
        observation = Task { [weak self] in
            for await state in item.activityStateUpdates {
                guard !Task.isCancelled, self?.session == item.attributes.session else { return }
                if state == .dismissed || state == .ended {
                    onDismiss()
                    return
                }
            }
        }
    }

    func stop() {
        guard let item = current else { return }
        current = nil
        stopRequest = nil
        observation?.cancel()
        observation = nil
        let previous = pending
        pending = nil
        Task {
            await previous?.value
            await item.end(nil, dismissalPolicy: .immediate)
        }
    }
}
