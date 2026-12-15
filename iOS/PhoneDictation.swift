import AVFAudio
import Network
import SwiftUI
import UIKit
import notify

extension AVAudioSession {
    func beginDictationInput(forPicture: Bool = false) async throws {
        if forPicture {
            // PiP uses a live status video. No input node or audio player runs while waiting.
            try setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
        } else {
            try setCategory(.record, mode: .measurement)
        }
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

    // Off until explicitly selected. The preference grants no right to start
    // an audio session without a keyboard tap or the foreground prepare button.
    @Published var standbySeconds: Int = UserDefaults.standard.integer(forKey: "keyboardStandbySeconds") {
        didSet { UserDefaults.standard.set(standbySeconds, forKey: "keyboardStandbySeconds") }
    }
    @Published private(set) var standby: PhoneBridge.Standby?
    @Published private(set) var pictureEnd: Date?
    let picture = VoicePicture()
    var shouldReturnToKeyboard: Bool {
        job?.needsReturn == true && (stage == .starting || stage == .returning)
    }
    private var mutedByUs = false
    var isWaitingMuted: Bool { mutedByUs && AVAudioApplication.shared.isInputMuted }
    private var standbyLength: TimeInterval {
        [60, 300].contains(standbySeconds) ? TimeInterval(standbySeconds) : 0
    }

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

    func startPicture(seconds: Int) {
        guard foreground, VoicePicture.supported, pictureEnd == nil,
              [300, 43200, 0].contains(seconds), !isOffline, Pairing.isConfigured else { return }
        let next: Job
        if stage == .returning, let job, job.needsReturn {
            guard (try? bridge?.transition(
                job.id, from: .awaitingReturn, to: .starting, lifetime: PhoneBridge.activationWindow
            )) == true else { end(notice: nil); return }
            stopAudio()
            next = job
        } else {
            guard stage == .idle else { return }
            next = Job(id: UUID(), keyboard: false, prepareOnly: true)
        }
        previewResult = nil
        pictureEnd = seconds == 0 ? .distantFuture : Date().addingTimeInterval(TimeInterval(seconds))
        start(next)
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
        // Keyboard taps wake the app immediately. Keep the fallback poll below
        // the one-second tap deadline while reducing idle Keychain traffic.
        let interval = stage == .standby && pictureEnd != nil ? 0.5 : 0.2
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
        if let limit = pictureEnd, stage != .starting {
            guard canUsePicture else { cancel(); return }
            switch stage {
            case .recording: picture.update(.listening(deadline.addingTimeInterval(-PhoneBridge.recordingWindow)))
            case .processing: picture.update(.processing)
            default:
                guard Date() < limit else { cancel(); return }
                picture.update(.ready(limit))
            }
        }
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
            if stage == .returning {
                guard pictureEnd != nil || inputReady else { fail(job, .interrupted); return }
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
            guard canWait(standby), let checked = try? bridge?.check(standby) else {
                end(notice: nil)
                return
            }
            if checked != standby { self.standby = checked }
            guard let exchange, checked.accepts(exchange) else { return }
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
        start(Job(id: exchange.id, keyboard: true, needsReturn: resuming || openedFromKeyboard))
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
            try await audio.beginDictationInput(forPicture: pictureEnd != nil)
            guard self.job?.id == job.id, !Task.isCancelled else {
                try? await audio.endDictationInput()
                return
            }
            audioActive = true
            guard foreground, UIApplication.shared.applicationState != .background else {
                fail(job, .interrupted)
                return
            }
            if let limit = pictureEnd {
                let opened = await picture.start(until: limit) { [weak self] in self?.cancel() }
                guard self.job?.id == job.id, !Task.isCancelled else { return }
                guard opened, canUsePicture else {
                    fail(job, .pictureUnavailable)
                    return
                }
            } else {
                let microphone = PCMRecorder()
                recorder = microphone
                try microphone.prepareInput()
                if job.prepareOnly || job.needsReturn { _ = muteInput() }
                if job.prepareOnly && !isWaitingMuted {
                    end(notice: "这台设备暂时不能保持静音待命。请直接在键盘开始单次听写。")
                    return
                }
            }
            if job.prepareOnly {
                end(notice: nil, resume: nextStandby())
            } else if job.needsReturn {
                guard (try? bridge?.transition(
                    job.id, from: .starting, to: .awaitingReturn, lifetime: PhoneBridge.activationWindow
                )) == true else { end(notice: nil); return }
                deadline = Date().addingTimeInterval(PhoneBridge.activationWindow)
                stage = .returning
            } else {
                beginCapture(job, from: .starting)
            }
        } catch {
            if self.job?.id == job.id { fail(job, pictureEnd == nil ? .microphone : .pictureUnavailable) }
        }
    }

    private var canUseInput: Bool {
        audioActive && UIApplication.shared.isProtectedDataAvailable &&
            AVAudioApplication.shared.recordPermission == .granted && !isOffline
    }

    private var inputReady: Bool {
        canUseInput && recorder?.isRunning == true && AVAudioApplication.shared.isInputMuted == mutedByUs
    }

    private var canUsePicture: Bool {
        picture.active && canUseInput && !AVAudioApplication.shared.isInputMuted
    }

    private func canWait(_ mode: PhoneBridge.Standby) -> Bool {
        guard mode.expires > Date(), mode.pictureUntil == pictureEnd else { return false }
        if pictureEnd != nil { return canUsePicture && recorder == nil }
        return inputReady && isWaitingMuted
    }

    private func nextStandby() -> PhoneBridge.Standby? {
        if let limit = pictureEnd {
            return limit > Date() ? PhoneBridge.Standby(pictureUntil: limit) : nil
        }
        return standbyLength > 0 && isWaitingMuted ? PhoneBridge.Standby(seconds: standbyLength) : nil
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
        if let limit = pictureEnd {
            guard job.keyboard, canUsePicture, limit > Date(), Pairing.isConfigured, recorder == nil else {
                fail(job, .pictureUnavailable)
                return
            }
            let microphone = PCMRecorder()
            recorder = microphone
            do { try microphone.prepareInput() }
            catch { fail(job, .pictureUnavailable); return }
        }
        guard let recorder, inputReady, Pairing.isConfigured else {
            fail(job, .interrupted)
            return
        }
        if job.keyboard {
            guard (try? bridge?.transition(
                job.id, from: phase, to: .recording, lifetime: PhoneBridge.recordingWindow
            )) == true else { end(notice: nil); return }
        }
        let dictation = DictationSession(allowLocal: false) { [weak self] status in
            guard self?.job?.id == job.id, status == "无法连接私有服务" else { return }
            self?.fail(job, .unavailable)
        }
        session = dictation
        dictation.start()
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
            if pictureEnd != nil { picture.update(.listening(Date())) }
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
        if pictureEnd != nil {
            recorder?.stop()
            recorder = nil
            picture.update(.processing)
        } else if job.keyboard && standbyLength > 0 {
            _ = muteInput()
        }
        let resume = job.keyboard ? nextStandby() : nil
        if resume == nil { stopAudio() }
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
        if pictureEnd != nil {
            pictureEnd = nil
            picture.stop()
        }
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
        if let resume, canWait(resume), let bridge,
           (try? bridge.publish(resume)) != nil {
            standby = resume
            stage = .standby
            watch(resume.id)
            startTimer()
            if let end = resume.pictureUntil { picture.update(.ready(end)) }
        } else {
            stopAudio()
            stage = .idle
            if foreground { startTimer() } else { stopTimer() }
        }
    }
}
