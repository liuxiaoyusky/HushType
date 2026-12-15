import CryptoKit
import UIKit
import notify

final class KeyboardViewController: UIInputViewController {
    private struct Anchor {
        let request: UUID
        var document: UUID
        let recipient: Curve25519.KeyAgreement.PrivateKey
        var leftForApp = false
        var standbyID: UUID?
        var handoff = KeyboardHandoff(now: ProcessInfo.processInfo.systemUptime)
        var returnCandidate: UUID?
        var recordingController: ObjectIdentifier?
        var deliveryController: ObjectIdentifier?
        var answeredContext = false
    }

    private struct Presentation: Equatable {
        let title: String
        var hint = ""
        var buttonIcon = "mic.fill"
        var canPress = false
        var isRecording = false
        var isProcessing = false
        var isFinal = false
        var canCancel = false
        var retry = false
        var confirmHere = false
        var openApp = false

        static let ready = Presentation(title: "点击开启听写", hint: "点麦会打开轻声，返回后直接说", buttonIcon: "mic", canPress: true)
        static let connecting = Presentation(title: "正在接通", buttonIcon: "ellipsis", canCancel: true)
        static let manual = Presentation(
            title: "还没接通", hint: "也可从主屏幕打开轻声，再返回这里",
            buttonIcon: "arrow.up.forward.app", canPress: true, canCancel: true, openApp: true
        )
        static let checking = Presentation(title: "正在连接轻声", buttonIcon: "ellipsis")
        static let unavailable = Presentation(
            title: "暂未取得完全访问", hint: "已开启？点按钮重试，或切走再切回轻声。",
            buttonIcon: "arrow.clockwise", canPress: true, retry: true
        )
        static let disconnected = Presentation(
            title: "暂时无法连接轻声", hint: "请打开轻声 App，再返回重试。",
            buttonIcon: "arrow.clockwise", canPress: true, retry: true
        )
    }

    // Keep the key and destination in this keyboard process only, even if UIKit recreates its view.
    private static var anchor: Anchor?
    private var bridge: PhoneBridge?
    private var poll: Task<Void, Never>?
    private var returning: KeyboardReturn?
    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var active = false
    private var presentation: Presentation?
    private var lastPreview: PhoneBridge.Envelope?
    private var finalCaption: (document: UUID, until: TimeInterval)?
    private var standby: PhoneBridge.Standby?
    private var feedback: (String, Date)?

    private lazy var panel = KeyboardPanel { [weak self] in self?.sendKey($0) }
    private var checkUntil = Date.distantPast
    private var keyboardHeight: NSLayoutConstraint!

    override func viewDidLoad() {
        super.viewDidLoad()
        // Pin the panel so UIKit measures the keyboard again after each app switch.
        keyboardHeight = view.heightAnchor.constraint(equalToConstant: 272)
        keyboardHeight.priority = .defaultHigh
        keyboardHeight.isActive = true
        hasDictationKey = true
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: view.topAnchor),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        panel.microphone.addTarget(self, action: #selector(microphonePressed), for: .touchUpInside)
        panel.cancel.addTarget(self, action: #selector(cancelPressed), for: .touchUpInside)
        panel.disconnect.addTarget(self, action: #selector(disconnectPressed), for: .touchUpInside)
        panel.backspace.addTarget(self, action: #selector(eraseKey), for: .touchUpInside)
        panel.globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        render(.checking)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        keyboardHeight.constant = traitCollection.verticalSizeClass == .compact ? 195 : 272
        panel.globe.isHidden = !needsInputModeSwitchKey
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasDictationKey = true
        active = true
        // UIKit can first attach the extension before publishing its permission.
        checkUntil = Date().addingTimeInterval(0.6)
        returning = Self.anchor?.leftForApp == true ? KeyboardReturn(now: uptime) : nil
        panel.showVoice()
        if hasFullAccess && bridge == nil { bridge = try? PhoneBridge() }
        refresh()
        poll?.cancel()
        poll = Task { @MainActor [weak self] in
            while let delay = self?.pollDelay {
                do { try await Task.sleep(for: delay) } catch { return }
                self?.refresh()
            }
        }
    }

    private var pollDelay: Duration {
        if attaching || presentation == .connecting { return .milliseconds(40) }
        if Self.anchor != nil { return .milliseconds(80) }
        return .milliseconds(200)
    }

    override func viewWillDisappear(_ animated: Bool) {
        active = false
        clearPreview()
        poll?.cancel()
        poll = nil
        returning = nil
        if Self.anchor?.recordingController == ObjectIdentifier(self) ||
            (Self.anchor?.standbyID != nil && Self.anchor?.recordingController == nil) {
            discardAnchor()
        } else if Self.anchor?.recordingController == nil {
            Self.anchor?.leftForApp = true
        }
        super.viewWillDisappear(animated)
    }

    override func textWillChange(_ textInput: (any UITextInput)?) {
        inputChanged()
    }

    override func selectionWillChange(_ textInput: (any UITextInput)?) {
        inputChanged()
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        rejectDifferentDocument()
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        rejectDifferentDocument()
    }

    // On return, UIKit replays the selection as it attaches a new document proxy.
    // Keep the finish button inactive until that initial synchronization settles.
    private var attaching: Bool {
        Self.anchor?.leftForApp == true && Self.anchor?.recordingController == nil &&
            returning?.isPending(at: uptime) == true
    }

    private func inputChanged() {
        guard active, Self.anchor != nil else { return }
        if attaching { returning?.changed(at: uptime); return }
        discardAnchor()
        show("输入位置已变化，本次听写已取消。")
    }

    private func rejectDifferentDocument() {
        if let finalCaption, finalCaption.document != textDocumentProxy.documentIdentifier {
            clearPreview()
            renderIdle()
        }
        guard active, !attaching, let anchor = Self.anchor,
              textDocumentProxy.documentIdentifier != (anchor.returnCandidate ?? anchor.document) else {
            return
        }
        discardAnchor()
        show("已切换输入框，本次听写已取消。")
    }

    private func refresh(retryOpen: Bool = false) {
        guard active, view.window != nil else { return }
        if Self.anchor != nil || !hasFullAccess {
            standby = nil
            panel.disconnect.isHidden = true
        }
        guard hasFullAccess else {
            clearPreview()
            if Date() < checkUntil {
                render(.checking)
                return
            }
            discardAnchor()
            bridge = nil
            feedback = nil
            render(.unavailable)
            return
        }
        if bridge == nil { bridge = try? PhoneBridge() }
        guard let bridge else {
            render(.disconnected)
            return
        }

        guard var anchor = Self.anchor else {
            renderIdle()
            return
        }
        if attaching {
            render(.connecting)
            return
        }
        do {
            guard let exchange = try bridge.current(), exchange.id == anchor.request else {
                discardAnchor()
                if anchor.standbyID != nil && anchor.recordingController == nil {
                    renderIdle()
                } else {
                    show("本次听写已取消或超时。")
                }
                return
            }
            // iOS can assign a new document ID when it recreates the keyboard
            // during the requested round trip, even in the very same field.
            let current = textDocumentProxy.documentIdentifier
            if current != (anchor.returnCandidate ?? anchor.document) {
                guard exchange.phase == .awaitingReturn, anchor.leftForApp,
                      anchor.recordingController == nil else {
                    rejectDifferentDocument()
                    return
                }
                anchor.returnCandidate = current
            }
            switch exchange.phase {
            case .requested:
                let action = anchor.handoff.next(at: uptime, returned: anchor.leftForApp, retry: retryOpen)
                if action == .manual, anchor.standbyID != nil {
                    discardAnchor()
                    renderIdle()
                    return
                }
                Self.anchor = anchor
                render(action == .manual ? .manual : .connecting)
                if action == .open { openHost(for: anchor) }
            case .starting:
                render(Presentation(
                    title: "正在准备录音",
                    buttonIcon: "ellipsis",
                    canCancel: true
                ))
            case .awaitingReturn:
                guard anchor.leftForApp else { render(.connecting); return }
                guard try bridge.transition(
                    anchor.request, from: .awaitingReturn, to: .returned, lifetime: PhoneBridge.activationWindow
                ) else { return }
                anchor.recordingController = ObjectIdentifier(self)
                Self.anchor = anchor
                notify_post(PhoneBridge.wakeName(anchor.request))
                render(.connecting)
            case .returned:
                render(.connecting)
            case .recording:
                guard anchor.recordingController == nil || anchor.recordingController == ObjectIdentifier(self) else {
                    discardAnchor()
                    renderIdle()
                    return
                }
                anchor.recordingController = ObjectIdentifier(self)
                if exchange.contextKey != nil && !anchor.answeredContext {
                    anchor.answeredContext = true
                    let proxy = textDocumentProxy
                    let eligible = anchor.returnCandidate == nil && proxy.documentIdentifier == anchor.document &&
                        proxy.isSecureTextEntry != true && (proxy.textContentType?.rawValue ?? "").isEmpty &&
                        (proxy.keyboardType == .default || proxy.keyboardType == .asciiCapable)
                    try? bridge.offerContext(anchor.request, text: eligible ? proxy.documentContextBeforeInput : nil)
                    notify_post(PhoneBridge.wakeName(anchor.request))
                }
                Self.anchor = anchor
                render(Presentation(
                    title: "正在听",
                    hint: anchor.returnCandidate == nil ? "说完点勾，整理后填入" : "核对光标，点勾完成听写",
                    buttonIcon: "checkmark",
                    canPress: true,
                    isRecording: true,
                    canCancel: true,
                    confirmHere: anchor.returnCandidate != nil
                ))
                updatePreview(exchange, anchor)
            case .stopRequested, .processing:
                render(Presentation(
                    title: "正在整理",
                    hint: "整理好后自动填入",
                    buttonIcon: "ellipsis",
                    isProcessing: true,
                    canCancel: true
                ))
                updatePreview(exchange, anchor)
            case .failed:
                discardAnchor()
                show(exchange.failure?.message ?? "本次听写已结束。")
            case .completed:
                guard anchor.deliveryController == ObjectIdentifier(self) else {
                    discardAnchor()
                    show("原输入框已离开，本次听写已取消。")
                    return
                }
                let text = try bridge.takeResult(anchor.request, recipient: anchor.recipient)
                Self.anchor = nil
                guard let text, !text.isEmpty, active, view.window != nil,
                      textDocumentProxy.documentIdentifier == anchor.document else {
                    clearPreview()
                    show("听写结果已失效。")
                    return
                }
                textDocumentProxy.insertText(text)
                feedback = nil
                if active, view.window != nil, textDocumentProxy.documentIdentifier == anchor.document {
                    finalCaption = (anchor.document, uptime + 1.5)
                    panel.setPreview(String(text.suffix(100)), final: true)
                }
                renderIdle()
            }
        } catch {
            discardAnchor()
            show("听写连接已中断，请再试一次。")
        }
    }

    private func updatePreview(_ exchange: PhoneBridge.Exchange, _ anchor: Anchor) {
        // The bridge drops live frames on stop. Keep the visible one in this
        // keyboard until a complete transcript or the final replaces it.
        guard let envelope = exchange.preview, envelope != lastPreview else { return }
        lastPreview = envelope
        if let text = try? exchange.previewText(recipient: anchor.recipient) { panel.setPreview(text) }
    }

    private func openHost(for anchor: Anchor) {
        // Only the fixed app link leaves the keyboard. The request stays in the bridge.
        guard let scene = view.window?.windowScene, let url = URL(string: "hushtype://record") else {
            Self.anchor?.handoff.refused()
            render(.manual)
            return
        }
        let id = anchor.request, attempt = anchor.handoff
        scene.open(url, options: nil) { [weak self] accepted in
            guard !accepted, Self.anchor?.request == id, Self.anchor?.handoff == attempt else { return }
            Self.anchor?.handoff.refused()
            self?.refresh()
        }
    }

    @objc private func microphonePressed() {
        guard active, view.window != nil else { return }
        if presentation?.retry == true {
            bridge = nil
            checkUntil = Date().addingTimeInterval(0.6)
            refresh()
            return
        }
        guard hasFullAccess, let bridge else {
            refresh()
            return
        }
        if var anchor = Self.anchor {
            if presentation?.openApp == true {
                refresh(retryOpen: true)
                return
            }
            guard presentation?.isRecording == true else { return }
            guard (anchor.returnCandidate ?? anchor.document) == textDocumentProxy.documentIdentifier else {
                rejectDifferentDocument()
                return
            }
            if let candidate = anchor.returnCandidate {
                guard presentation?.confirmHere == true else { return }
                anchor.document = candidate
                anchor.returnCandidate = nil
            }
            do {
                guard try bridge.transition(
                    anchor.request, from: .recording, to: .stopRequested,
                    lifetime: PhoneBridge.processingWindow
                ) else {
                    refresh()
                    return
                }
                anchor.deliveryController = ObjectIdentifier(self)
                Self.anchor = anchor
                notify_post(PhoneBridge.wakeName(anchor.request))
            } catch {
                discardAnchor()
                show("无法完成听写，请再试一次。")
                return
            }
        } else {
            clearPreview()
            let mode = standby ?? (try? bridge.standby())
            let anchor = Anchor(
                request: UUID(), document: textDocumentProxy.documentIdentifier,
                recipient: Curve25519.KeyAgreement.PrivateKey(), standbyID: mode?.id,
                handoff: KeyboardHandoff(now: uptime, inPlace: mode != nil)
            )
            do {
                try bridge.request(id: anchor.request, recipientKey: anchor.recipient.publicKey, standbyID: mode?.id)
                Self.anchor = anchor
                feedback = nil
                if let mode { notify_post(PhoneBridge.wakeName(mode.id)) }
            } catch PhoneBridge.BridgeError.busy {
                show("上一次听写尚未结束，可稍后再试。")
                return
            } catch {
                show("无法与轻声 App 连接。")
                return
            }
        }
        refresh()
    }

    @objc private func cancelPressed() {
        discardAnchor()
        feedback = nil
        renderIdle()
    }

    @objc private func disconnectPressed() {
        guard let standby, Self.anchor == nil else { return }
        clearPreview()
        try? bridge?.dismiss(standby.id)
        notify_post(PhoneBridge.wakeName(standby.id))
        feedback = nil
        refresh()
    }

    private func discardAnchor() {
        clearPreview()
        if let anchor = Self.anchor {
            Self.anchor = nil
            try? bridge?.discard(anchor.request)
            notify_post(PhoneBridge.wakeName(anchor.request))
            if let id = anchor.standbyID {
                try? bridge?.dismiss(id)
                notify_post(PhoneBridge.wakeName(id))
            }
        }
    }

    private func show(_ message: String) {
        feedback = (message, Date().addingTimeInterval(4))
        renderIdle()
    }

    private func renderIdle() {
        standby = try? bridge?.standby()
        panel.disconnect.isHidden = standby == nil
        if let finalCaption {
            if active, uptime < finalCaption.until, finalCaption.document == textDocumentProxy.documentIdentifier {
                render(Presentation(title: "已整理", hint: standby == nil ? "点麦开启下一句" : "点麦继续说",
                                    buttonIcon: standby == nil ? "mic" : "mic.fill", canPress: true, isFinal: true))
                return
            }
            clearPreview()
        }
        if let (message, expires) = feedback, expires > Date() {
            render(Presentation(title: "轻声听写", hint: message,
                                buttonIcon: standby == nil ? "mic" : "mic.fill", canPress: true))
        } else {
            feedback = nil
            if let standby {
                render(Presentation(title: "点击说话", hint: "已静音 · \(standby.countdown()) 后关闭", canPress: true))
            } else {
                render(.ready)
            }
        }
    }

    private func sendKey(_ text: String) {
        if Self.anchor != nil { cancelPressed() }
        textDocumentProxy.insertText(text)
    }

    @objc private func eraseKey() {
        if Self.anchor != nil { cancelPressed() }
        textDocumentProxy.deleteBackward()
    }

    private func clearPreview() {
        finalCaption = nil
        lastPreview = nil
        panel.setPreview(nil)
    }

    private func render(_ next: Presentation) {
        guard next != presentation else { return }
        presentation = next
        if !next.isRecording { lastPreview = nil }
        panel.setListening(next.isRecording, showCaption: next.isRecording || next.isProcessing || next.isFinal)
        panel.headline.text = next.title
        panel.detail.text = next.hint
        panel.setCancellable(next.canCancel)
        let button = panel.microphone
        let caption = next.confirmHere ? "  填入这里" : next.openApp ? "  打开轻声" : nil
        let symbol = UIImage.SymbolConfiguration(pointSize: caption == nil ? 26 : 16, weight: .semibold)
        button.setTitle(caption, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        button.setImage(UIImage(systemName: next.buttonIcon, withConfiguration: symbol), for: .normal)
        button.tintColor = next.canPress ? .systemBackground : .label
        button.backgroundColor = next.canPress ? .label : .label.withAlphaComponent(0.12)
        button.isEnabled = next.canPress
        button.accessibilityLabel = next.retry ? "重新检查" : next.isRecording ? "完成听写" :
            (next.canPress ? "开始听写" : next.title)
        if next.confirmHere { button.accessibilityLabel = "完成并填入这里" }
        if next.openApp { button.accessibilityLabel = "打开轻声" }
        button.accessibilityHint = next.isRecording ? "关闭麦克风并把文字填入当前输入框" : nil
    }
}
