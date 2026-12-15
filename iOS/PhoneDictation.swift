import AVFAudio
import CryptoKit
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

enum StandbyDuration: Int, CaseIterable {
    case off = 0, oneMinute = 60, fiveMinutes = 300, fifteenMinutes = 900, oneHour = 3600

    init(savedSeconds: Int) {
        self = Self(rawValue: savedSeconds) ?? .off
    }

    var title: String {
        switch self {
        case .off: "每句关闭"
        case .oneHour: "1 小时"
        default: "\(rawValue / 60) 分钟"
        }
    }
}

@MainActor
final class PhoneDictation: ObservableObject {
    enum Stage: Equatable {
        case idle, starting, returning, recording, processing, standby
    }

    private struct Job {
        let id: UUID
        let keyboard: Bool
        var needsReturn = false
        var prepareOnly = false
    }

    @Published private(set) var stage: Stage = .idle
    @Published private(set) var keyboardJob = false
    @Published private(set) var isOffline = false
    @Published private(set) var paired = Pairing.isConfigured
    @Published private(set) var notice: String?
    @Published private(set) var previewResult: String?
    var practiceFocused = false
    @Published var useDraftContext = UserDefaults.standard.object(forKey: "keyboardDraftContext") as? Bool
        ?? (Bundle.main.object(forInfoDictionaryKey: "HushDraftContextDefault") as? Bool ?? false) {
        didSet { UserDefaults.standard.set(useDraftContext, forKey: "keyboardDraftContext") }
    }
    private var contextKey: Curve25519.KeyAgreement.PrivateKey?

    // Off until explicitly selected. The preference grants no right to start
    // an audio session without a keyboard tap or the foreground prepare button.
    @Published var standbyDuration = StandbyDuration(
        savedSeconds: UserDefaults.standard.integer(forKey: "keyboardStandbySeconds")
    ) {
        didSet { UserDefaults.standard.set(standbyDuration.rawValue, forKey: "keyboardStandbySeconds") }
    }
    @Published private(set) var standby: PhoneBridge.Standby?
    private let activity = ListeningActivity()
    var showingActivity: Bool { activity.session != nil }
    var shouldReturnToKeyboard: Bool {
        job?.needsReturn == true && (stage == .starting || stage == .returning)
    }
    private var mutedByUs = false
    var isWaitingMuted: Bool { mutedByUs && AVAudioApplication.shared.isInputMuted }
    private var standbyLength: TimeInterval { TimeInterval(standbyDuration.rawValue) }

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
            practiceFocused = false
            previewResult = nil
            if let job, !job.keyboard || stage == .starting { cancel() }
            if stage == .returning { tick() }
            if job == nil && standby == nil { stopTimer() }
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

    func prepareKeyboard() {
        guard standbyLength > 0 else { return }
        beginFromApp(prepareOnly: true)
    }

    func tryMicrophone() {
        beginFromApp(prepareOnly: false)
    }

    private func beginFromApp(prepareOnly: Bool) {
        guard foreground, stage == .idle else { return }
        refreshPairing()
        guard paired, !isOffline else {
            notice = PhoneBridge.Failure.unavailable.message
            return
        }
        previewResult = nil
        start(Job(id: UUID(), keyboard: false, prepareOnly: prepareOnly))
    }

    func finishPreview() {
        guard let job, !job.keyboard, stage == .recording else { return }
        finish(job)
    }

    func clearPreview() {
        previewResult = nil
    }

    private func showStatus(_ phase: DictationActivity.ContentState.Phase, until end: Date) {
        activity.show(phase, until: end) { [weak self] in self?.cancel() }
    }

    func cancel() {
        if standby != nil { end(notice: nil); return }
        guard let job else { return }
        if job.keyboard { try? bridge?.discard(job.id) }
        end(notice: "已取消听写。")
    }

    func audioInterrupted(_ notification: Notification) {
        guard let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: value) == .began else { return }
        audioInterrupted()
    }

    func muteChanged() {
        if mutedByUs && !AVAudioApplication.shared.isInputMuted { audioInterrupted() }
        if stage == .recording && AVAudioApplication.shared.isInputMuted { audioInterrupted() }
    }

    func audioInterrupted() {
        if standby != nil { end(notice: nil) }
        else if let job, stage != .processing { fail(job, .interrupted) }
        else if stage == .processing { stopAudio() }
    }

    private func updateNetwork(isOffline: Bool) {
        self.isOffline = isOffline
        if isOffline, standby != nil { end(notice: PhoneBridge.Failure.unavailable.message) }
        if isOffline, let job { fail(job, .unavailable) }
    }

    private func startTimer() {
        // The keyboard also wakes us immediately. Fallback polling must beat the 1s tap limit.
        let interval = stage == .standby ? 0.5 : 0.2
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        let poll = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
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
            if resuming && job == nil {
                try bridge?.discardInterruptedJob()
                if standby == nil, let stale = try bridge?.standby() { try bridge?.dismiss(stale.id) }
            }
            exchange = try bridge?.current()
        } catch {
            if standby != nil { end(notice: nil) }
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
            if let key = contextKey, exchange.contextKey == nil {
                contextKey = nil
                if exchange.phase == .recording, useDraftContext, !MemberAccount.selected,
                   let draft = try? bridge?.takeContext(job.id, recipient: key) {
                    session?.provideContext(draft)
                }
            }
            if stage == .returning {
                guard inputReady else { fail(job, .interrupted); return }
                if exchange.phase == .returned, !foreground {
                    beginCapture(job, from: .returned)
                }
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

        if let standby {
            guard inputReady, isWaitingMuted, Date() < standby.expires,
                  (try? bridge?.standby()) == standby else {
                end(notice: nil)
                return
            }
            guard !foreground || practiceFocused, let exchange, standby.accepts(exchange) else { return }
            guard (try? bridge?.transition(
                exchange.id, from: .requested, to: .starting, lifetime: PhoneBridge.activationWindow
            )) == true else { return }
            clearStandby()
            let next = Job(id: exchange.id, keyboard: true)
            job = next
            keyboardJob = true
            watch(next.id)
            beginCapture(next, from: .starting)
            return
        }

        guard foreground, UIApplication.shared.applicationState != .background,
              let exchange, exchange.phase == .requested else { return }
        // A tap on the solid mic belongs only to the already running session.
        guard exchange.standbyID == nil else {
            try? bridge?.discard(exchange.id)
            return
        }
        refreshPairing()
        guard paired, !isOffline else {
            try? bridge?.fail(exchange.id, .unavailable)
            notice = PhoneBridge.Failure.unavailable.message
            return
        }
        guard (try? bridge?.transition(
            exchange.id, from: .requested, to: .starting, lifetime: PhoneBridge.activationWindow
        )) == true else { return }
        // Polling can win the race with the URL callback. Only our explicitly
        // focused practice field may start a keyboard recording in this app.
        let practicing = practiceFocused && !resuming && !openedFromKeyboard
        start(Job(id: exchange.id, keyboard: true, needsReturn: !practicing))
    }

    private func watch(_ id: UUID?) {
        if wakeToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(wakeToken)
            wakeToken = NOTIFY_TOKEN_INVALID
        }
        guard let id else { return }
        // This signal only prompts a fresh check of the unlocked Keychain.
        notify_register_dispatch(PhoneBridge.wakeName(id), &wakeToken, .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard self?.job?.id == id || self?.standby?.id == id else { return }
                self?.tick()
            }
        }
    }

    private func start(_ nextJob: Job) {
        job = nextJob
        if nextJob.keyboard { watch(nextJob.id) }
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
            let microphone = PCMRecorder()
            recorder = microphone
            // A missing OS mute API must never block a single explicit tap.
            // No audio handler is installed before the keyboard actually returns.
            try microphone.prepareInput()
            if job.prepareOnly || job.needsReturn { _ = muteInput() }
            if job.prepareOnly && !isWaitingMuted {
                end(notice: "这台设备暂时不能保持静音待命。请直接在键盘开始单次听写。")
                return
            }
            if job.prepareOnly {
                end(notice: nil, resume: PhoneBridge.Standby(seconds: standbyLength))
            } else if job.needsReturn {
                guard (try? bridge?.transition(
                    job.id, from: .starting, to: .awaitingReturn, lifetime: PhoneBridge.activationWindow
                )) == true else { end(notice: nil); return }
                deadline = Date().addingTimeInterval(PhoneBridge.activationWindow)
                stage = .returning
                showStatus(.returning, until: deadline)
            } else {
                beginCapture(job, from: .starting)
            }
        } catch {
            if self.job?.id == job.id { fail(job, .microphone) }
        }
    }

    private var inputReady: Bool {
        audioActive && recorder?.isRunning == true &&
            AVAudioApplication.shared.isInputMuted == mutedByUs && UIApplication.shared.isProtectedDataAvailable &&
            AVAudioApplication.shared.recordPermission == .granted && !isOffline
    }

    static func requestSystemMute() -> Bool {
        let app = AVAudioApplication.shared
        guard !app.isInputMuted else { return false }
        do {
            try app.setInputMuted(true)
            return app.isInputMuted
        } catch { return false }
    }

    private func muteInput() -> Bool {
        recorder?.pauseInput()
        mutedByUs = Self.requestSystemMute()
        return mutedByUs
    }

    private func beginCapture(_ job: Job, from phase: PhoneBridge.Phase) {
        guard !job.keyboard || !foreground || practiceFocused else { cancel(); return }
        guard let recorder, inputReady, Pairing.isConfigured else {
            fail(job, .interrupted)
            return
        }
        if job.keyboard {
            guard (try? bridge?.transition(
                job.id, from: phase, to: .recording, lifetime: PhoneBridge.recordingWindow
            )) == true else { end(notice: nil); return }
        }
        let preview: ((String) -> Void)? = job.keyboard ? { [weak self] text in
            guard let self, self.job?.id == job.id, self.stage == .recording else { return }
            try? self.bridge?.publishPreview(job.id, text: text)
        } : nil
        let transcript: ((String) -> Void)? = job.keyboard ? { [weak self] text in
            guard let self, self.job?.id == job.id, self.stage == .processing else { return }
            try? self.bridge?.publishPreview(job.id, text: text, transcript: true)
        } : nil
        let dictation = DictationSession(allowLocal: false, onPreview: preview, onTranscript: transcript) { [weak self] status in
            guard self?.job?.id == job.id, status == "无法连接私有服务" else { return }
            self?.fail(job, .unavailable)
        }
        session = dictation
        dictation.start { [weak self] in
            guard let self, self.job?.id == job.id, self.stage == .recording,
                  job.keyboard, self.useDraftContext, !MemberAccount.selected else { return }
            let key = Curve25519.KeyAgreement.PrivateKey()
            self.contextKey = key
            try? self.bridge?.requestContext(job.id, key: key.publicKey)
        }
        guard self.job?.id == job.id else { return }
        do {
            try recorder.route { [weak self, weak dictation] frame in
                guard let self, self.job?.id == job.id, self.stage == .recording else { return }
                if job.keyboard { self.tick() }
                guard self.job?.id == job.id, self.stage == .recording else { return }
                dictation?.append(frame)
            }
            if mutedByUs {
                try AVAudioApplication.shared.setInputMuted(false)
                mutedByUs = false
            }
            deadline = Date().addingTimeInterval(PhoneBridge.recordingWindow)
            stage = .recording
            startTimer()
            if job.keyboard { showStatus(.recording, until: deadline) }
        } catch { fail(job, .microphone) }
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
        let resume = job.keyboard && standbyLength > 0 && muteInput()
            ? PhoneBridge.Standby(seconds: standbyLength) : nil
        if resume == nil { stopAudio() }
        if job.keyboard { showStatus(.processing, until: deadline) }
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
                    self.end(notice: nil, resume: resume)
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
        if mutedByUs {
            try? AVAudioApplication.shared.setInputMuted(false)
            mutedByUs = false
        }
        if audioActive {
            audioActive = false
            audioTransition = Task {
                try? await AVAudioSession.sharedInstance().endDictationInput()
            }
        }
    }

    private func clearStandby() {
        if let standby { try? bridge?.dismiss(standby.id) }
        standby = nil
    }

    private func end(notice: String?, resume: PhoneBridge.Standby? = nil) {
        job = nil
        contextKey = nil
        watch(nil)
        clearStandby()
        work?.cancel()
        work = nil
        session?.cancel()
        session = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        self.notice = notice
        keyboardJob = false
        if let resume, resume.expires > Date(), inputReady, isWaitingMuted, let bridge,
           (try? bridge.publish(resume)) != nil {
            standby = resume
            stage = .standby
            watch(resume.id)
            startTimer()
            showStatus(.standby, until: resume.expires)
        } else {
            stopAudio()
            activity.stop()
            stage = .idle
            if foreground { startTimer() } else { stopTimer() }
        }
    }
}
