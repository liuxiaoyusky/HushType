import AVFAudio
import Network
import SwiftUI
import UIKit
import notify

extension AVAudioSession {
    func beginDictationInput() async throws {
        try setCategory(.record, mode: .measurement)
        if #available(iOS 27, *) {
            guard try await activate(options: []) else { throw HushError.audio }
        } else {
            try setActive(true)
        }
    }

    func endDictationInput() async throws {
        if #available(iOS 27, *) {
            guard try await deactivate(options: [.notifyOthersOnDeactivation]) else { throw HushError.audio }
        } else {
            try setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

@MainActor
final class PhoneDictation: ObservableObject {
    enum Stage: Equatable {
        case idle, starting, recording, processing
    }

    private struct Job {
        let id: UUID
        let keyboard: Bool
        var needsReturn = false
    }

    @Published private(set) var stage: Stage = .idle
    @Published private(set) var keyboardJob = false
    @Published private(set) var isOffline = false
    @Published private(set) var paired = Pairing.isConfigured
    @Published private(set) var notice: String?
    @Published private(set) var previewResult: String?

    var shouldReturnToKeyboard: Bool { job?.needsReturn == true }

    private var job: Job?
    private var bridge: PhoneBridge?
    private var session: DictationSession?
    private var recorder: PCMRecorder?
    private var audioActive = false
    private var foreground = false
    private var deadline = Date.distantFuture
    private var timer: Timer?
    private var wakeToken: Int32 = NOTIFY_TOKEN_INVALID
    private var work: Task<Void, Never>?
    private var audioTransition: Task<Void, Never>?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status == .unsatisfied
            Task { @MainActor [weak self] in
                self?.updateNetwork(isOffline: offline)
            }
        }
        monitor.start(queue: DispatchQueue(label: "HushType.NetworkState"))
    }

    deinit {
        monitor.cancel()
        timer?.invalidate()
        if wakeToken != NOTIFY_TOKEN_INVALID { notify_cancel(wakeToken) }
    }

    func sceneChanged(_ scene: ScenePhase) {
        switch scene {
        case .active:
            let resuming = !foreground
            foreground = true
            refreshPairing()
            startTimer()
            tick(resuming: resuming)
        case .background:
            foreground = false
            previewResult = nil
            if let job, !job.keyboard || stage == .starting { cancel() }
            if job == nil { stopTimer() }
        default:
            break
        }
    }

    func refreshPairing() {
        paired = Pairing.isConfigured
    }

    func accountChanged() {
        cancel()
        previewResult = nil
        notice = nil
        if bridge == nil { bridge = try? PhoneBridge() }
        if let exchange = try? bridge?.current() { try? bridge?.discard(exchange.id) }
        refreshPairing()
    }

    func receiveRecordingURL(_ url: URL) {
        guard url.absoluteString == "hushtype://record", foreground else { return }
        // Cold launches are picked up by sceneChanged(.active). A URL by itself
        // never creates a job or starts a microphone.
        tick(openedFromKeyboard: true)
    }

    func tryMicrophone() {
        guard foreground, job == nil else { return }
        refreshPairing()
        guard paired, !isOffline else {
            notice = PhoneBridge.Failure.unavailable.message
            return
        }
        previewResult = nil
        start(Job(id: UUID(), keyboard: false))
    }

    func finishPreview() {
        guard let job, !job.keyboard, stage == .recording else { return }
        finish(job)
    }

    func clearPreview() {
        previewResult = nil
    }

    func cancel() {
        guard let job else { return }
        if job.keyboard { try? bridge?.discard(job.id) }
        end(notice: "已取消听写。")
    }

    func audioInterrupted(_ notification: Notification) {
        guard let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: value) == .began else { return }
        audioInterrupted()
    }

    func audioInterrupted() {
        if let job, stage == .recording || stage == .starting { fail(job, .interrupted) }
    }

    private func updateNetwork(isOffline: Bool) {
        self.isOffline = isOffline
        if isOffline, let job { fail(job, .unavailable) }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let poll = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(poll, forMode: .common)
        timer = poll
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick(resuming: Bool = false, openedFromKeyboard: Bool = false) {
        if bridge == nil { bridge = try? PhoneBridge() }
        let exchange: PhoneBridge.Exchange?
        do {
            if resuming && job == nil { try bridge?.discardInterruptedJob() }
            exchange = try bridge?.current()
        } catch {
            if let job, job.keyboard { fail(job, .interrupted) }
            return
        }

        if let job {
            guard Date() < deadline else {
                fail(job, .expired)
                return
            }
            guard job.keyboard else { return }
            guard let exchange, exchange.id == job.id else {
                end(notice: "听写已取消或超时。")
                return
            }
            if exchange.phase == .stopRequested && stage == .recording {
                guard (try? bridge?.transition(
                    job.id, from: .stopRequested, to: .processing, lifetime: PhoneBridge.processingWindow
                )) == true else {
                    fail(job, .interrupted)
                    return
                }
                finish(job)
            }
            return
        }

        guard foreground, UIApplication.shared.applicationState != .background,
              let exchange, exchange.phase == .requested else { return }
        refreshPairing()
        guard paired, !isOffline else {
            try? bridge?.fail(exchange.id, .unavailable)
            notice = PhoneBridge.Failure.unavailable.message
            return
        }
        guard (try? bridge?.transition(
            exchange.id, from: .requested, to: .starting, lifetime: PhoneBridge.activationWindow
        )) == true else { return }
        start(Job(id: exchange.id, keyboard: true, needsReturn: resuming || openedFromKeyboard))
    }

    private func start(_ nextJob: Job) {
        job = nextJob
        if nextJob.keyboard {
            // A background timer can be coalesced for seconds after switching apps.
            // A wakeup only rechecks an existing job. Polling covers missed signals.
            notify_register_dispatch(PhoneBridge.wakeName(nextJob.id), &wakeToken, .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard self?.job?.id == nextJob.id else { return }
                    self?.tick()
                }
            }
        }
        stage = .starting
        keyboardJob = nextJob.keyboard
        notice = nil
        deadline = Date().addingTimeInterval(PhoneBridge.activationWindow)

        // A cancelled activation can finish late. Don't let its cleanup switch
        // off a new recording that was started immediately afterwards.
        let previous = audioTransition
        work = Task { @MainActor [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let permission = AVAudioApplication.shared.recordPermission
            let permitted = permission == .undetermined
                ? await AVAudioApplication.requestRecordPermission()
                : permission == .granted
            guard let self, self.job?.id == nextJob.id, !Task.isCancelled else { return }
            guard permitted else {
                self.fail(nextJob, .microphone)
                return
            }
            guard self.foreground, UIApplication.shared.applicationState != .background else {
                self.fail(nextJob, .interrupted)
                return
            }
            await self.openMicrophone(nextJob)
        }
        audioTransition = work
    }

    private func openMicrophone(_ job: Job) async {
        let audio = AVAudioSession.sharedInstance()
        do {
            try await audio.beginDictationInput()
            guard self.job?.id == job.id, !Task.isCancelled else {
                try? await audio.endDictationInput()
                return
            }
            audioActive = true
            guard foreground, UIApplication.shared.applicationState != .background else {
                fail(job, .interrupted)
                return
            }
            let dictation = DictationSession(allowLocal: false) { [weak self] status in
                guard self?.job?.id == job.id, status == "无法连接私有服务" else { return }
                self?.fail(job, .unavailable)
            }
            session = dictation
            dictation.start()
            guard self.job?.id == job.id else { return }

            let microphone = PCMRecorder()
            recorder = microphone
            try microphone.start { [weak self, weak dictation] frame in
                guard let self, self.job?.id == job.id, self.stage == .recording else { return }
                // Don't forward another buffer while a stop or cancel is waiting
                // for a background notification or timer to run.
                if job.keyboard { self.tick() }
                guard self.stage == .recording else { return }
                dictation?.append(frame)
            }
            if job.keyboard {
                // The old keyboard can still be visible while iOS brings us forward.
                // Only its return to the original document can finish this handoff.
                guard (try? bridge?.transition(
                    job.id, from: .starting, to: job.needsReturn ? .awaitingReturn : .recording,
                    lifetime: job.needsReturn ? PhoneBridge.activationWindow : PhoneBridge.recordingWindow
                )) == true else {
                    end(notice: "听写请求已失效。")
                    return
                }
            }
            deadline = Date().addingTimeInterval(PhoneBridge.recordingWindow)
            stage = .recording
        } catch {
            if self.job?.id == job.id { fail(job, .microphone) }
        }
    }

    private func finish(_ job: Job) {
        guard let session else {
            fail(job, .interrupted)
            return
        }
        stage = .processing
        deadline = Date().addingTimeInterval(PhoneBridge.processingWindow)
        if job.keyboard {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish HushType dictation") {
                [weak self] in
                Task { @MainActor [weak self] in
                    guard self?.job?.id == job.id else { return }
                    self?.fail(job, .expired)
                }
            }
        }
        stopAudio()
        work = Task { @MainActor [weak self] in
            do {
                let text = try await session.finish()
                guard let self, self.job?.id == job.id, !Task.isCancelled else { return }
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.fail(job, .noSpeech)
                    return
                }
                if job.keyboard {
                    guard try self.bridge?.complete(job.id, text: text) == true else {
                        self.end(notice: "原输入框的听写请求已失效。")
                        return
                    }
                    self.scheduleExpiry()
                    self.end(notice: "听写完成。")
                } else {
                    self.previewResult = text
                    self.end(notice: nil)
                }
            } catch {
                guard let self, self.job?.id == job.id, !Task.isCancelled else { return }
                self.fail(job, .unavailable)
            }
        }
    }

    private func scheduleExpiry() {
        guard let bridge else { return }
        Task {
            try? await Task.sleep(for: .seconds(PhoneBridge.deliveryWindow))
            _ = try? bridge.current()
        }
    }

    private func fail(_ job: Job, _ failure: PhoneBridge.Failure) {
        if job.keyboard {
            try? bridge?.fail(job.id, failure)
            scheduleExpiry()
        }
        end(notice: failure.message)
    }

    private func stopAudio() {
        recorder?.stop()
        recorder = nil
        if audioActive {
            audioActive = false
            audioTransition = Task {
                try? await AVAudioSession.sharedInstance().endDictationInput()
            }
        }
    }

    private func end(notice: String?) {
        job = nil
        if wakeToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(wakeToken)
            wakeToken = NOTIFY_TOKEN_INVALID
        }
        work?.cancel()
        work = nil
        stopAudio()
        session?.cancel()
        session = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        self.notice = notice
        keyboardJob = false
        stage = .idle
        if !foreground { stopTimer() }
    }
}
