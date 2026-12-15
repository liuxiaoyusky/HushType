import AVFAudio
import SwiftUI

@main
struct HushTypePhoneApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var dictation = PhoneDictation()

    var body: some Scene {
        WindowGroup {
            PhoneHome(dictation: dictation)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    dictation.sceneChanged(phase)
                }
                .onOpenURL(perform: dictation.receiveRecordingURL)
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
                    dictation.audioInterrupted($0)
                }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)) { _ in
                    dictation.audioInterrupted()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                    dictation.cancel()
                }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioApplication.inputMuteStateChangeNotification)) { _ in
                    dictation.muteChanged()
                }
        }
    }
}

private struct PhoneHome: View {
    @ObservedObject var dictation: PhoneDictation
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var pairing = false
    @AppStorage("pictureSessionLength") private var pictureSeconds = 300
    @State private var sampleField = ""
    @FocusState private var fieldFocused: Bool

    private var dark: Bool { colorScheme == .dark }
    private var background: Color {
        dark ? Color(red: 0.07, green: 0.11, blue: 0.10) : Color(red: 0.95, green: 0.96, blue: 0.92)
    }
    private var surface: Color {
        dark ? Color(red: 0.11, green: 0.17, blue: 0.15) : Color(red: 0.99, green: 0.99, blue: 0.96)
    }
    private var accent: Color {
        dark ? Color(red: 0.67, green: 0.87, blue: 0.78) : Color(red: 0.12, green: 0.34, blue: 0.28)
    }
    private var actionInk: Color { dark ? background : .white }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if dictation.pictureEnd != nil {
                    VoicePicturePreview(picture: dictation.picture)
                        .frame(width: 220, height: 108)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
                if dictation.keyboardJob && dictation.shouldReturnToKeyboard {
                    handoff
                } else {
                    header
                    listeningCard
                    pairingRow
                    practice
                    instructions
                }
            }
            .frame(maxWidth: 480)
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background { background.ignoresSafeArea() }
        .tint(accent)
        .sheet(isPresented: $pairing, onDismiss: dictation.refreshPairing) {
            PairingView()
        }
        .onReceive(NotificationCenter.default.publisher(for: MemberAccount.changed)) { _ in
            sampleField = ""
            dictation.accountChanged()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                fieldFocused = false
                sampleField = ""
            }
        }
    }

    private var handoff: some View {
        VStack(alignment: .leading, spacing: 16) {
            let ready = dictation.stage == .returning
            Image(systemName: ready ? "arrow.up.left" : "mic.slash")
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(ready ? "返回聊天框再说" : "正在准备听写")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(ready ? "点左上角回到原 App。键盘显示「正在听」就可以说话，再点一下，文字自动填入。" : "稍等一下，这里不用说话。")
                .foregroundStyle(.secondary)
            if ready {
                if dictation.pictureEnd != nil {
                    Text("免跳转已开启。可把小窗拖到屏幕边缘，下一句直接点麦克风。")
                        .foregroundStyle(accent)
                } else if VoicePicture.supported {
                    pictureControls
                } else if dictation.isWaitingMuted {
                    Text("当前已静音")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(accent)
                    Divider().padding(.top, 8)
                    Toggle("连续听写", isOn: Binding(
                        get: { dictation.standbySeconds > 0 },
                        set: { dictation.standbySeconds = $0 ? 60 : 0 }
                    ))
                    .font(.body.weight(.medium))
                    Text("开启后，下一句可在键盘直接说。等待时静音，橙点可能保留，\(max(1, dictation.standbySeconds / 60)) 分钟后关闭。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("系统暂时无法静音待命，这次说完就会关闭麦克风。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Button("取消听写", role: .cancel, action: dictation.cancel)
                .frame(minHeight: 44)
        }
        .padding(.top, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("轻声")
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("普通话 · 粤语 · English")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var listeningCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: dictation.stage == .recording ? "mic.fill" : "mic")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 50, height: 50)
                    .background(accent.opacity(0.11), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(listeningTitle)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(listeningDetail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            controls
            if let result = dictation.previewResult {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("试音结果")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(result)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .privacySensitive()
                    Button("清除结果", role: .destructive, action: dictation.clearPreview)
                        .font(.subheadline.weight(.medium))
                }
            }
        }
        .padding(18)
        .background(surface, in: RoundedRectangle(cornerRadius: 25))
        .overlay { RoundedRectangle(cornerRadius: 25).strokeBorder(accent.opacity(0.12)) }
    }

    private var listeningTitle: String {
        switch dictation.stage {
        case .idle: dictation.isOffline ? "私有服务不可用" : (dictation.paired ? "在聊天框里听写" : "连接轻声")
        case .starting: "正在准备"
        case .returning: "返回聊天框再说"
        case .standby: dictation.pictureEnd == nil ? "键盘听写已就绪" : "免跳转已开启"
        case .recording: "正在听"
        case .processing: "正在整理"
        }
    }

    private var listeningDetail: String {
        switch dictation.stage {
        case .idle:
            if dictation.isOffline { "手机离线后无法听写，连网后可再试。" }
            else if let notice = dictation.notice { notice }
            else if dictation.paired { "切到轻声键盘，点麦克风说话。说完点勾，文字自动填到光标处。" }
            else if MemberAccount.selected { "请重新登录或切换到个人配对。" }
            else { "语音仅交给你连接的私有服务处理。轻声不保存录音和听写历史。" }
        case .starting: dictation.pictureEnd == nil ? "正在准备麦克风。" : "正在打开画中画。"
        case .returning: "回到键盘后再说。"
        case .standby:
            if dictation.pictureEnd != nil { "回到聊天框，点麦克风说话，再点一下填入。小窗可拖到屏幕边缘。" }
            else { "现在回到聊天框，点实心麦克风直接说。等待时已静音。" }
        case .recording:
            if dictation.keyboardJob { "说完点键盘上的对勾。" }
            else { "说几句话，点完成即可查看本次试音。" }
        case .processing: "已停止收音。"
        }
    }

    private var pictureControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("免跳转时长").font(.subheadline.weight(.semibold))
            Picker("免跳转时长", selection: $pictureSeconds) {
                Text("5 分钟").tag(300)
                Text("12 小时").tag(43200)
                Text("直到关闭").tag(0)
            }
            .pickerStyle(.segmented)
            action("开启免跳转", icon: "pip.enter", disabled: dictation.isOffline) {
                fieldFocused = false
                dictation.startPicture(seconds: pictureSeconds)
            }
            Text("画中画只显示状态。句间关麦，关掉小窗即可结束。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var shortStandby: some View {
        Text("连续听写").font(.subheadline.weight(.semibold))
        Picker("连续听写", selection: $dictation.standbySeconds) {
            Text("每句关闭").tag(0)
            Text("1 分钟").tag(60)
            Text("5 分钟").tag(300)
        }
        .pickerStyle(.segmented)
        if dictation.standbySeconds > 0 {
            Text("每句结束后暂时保留麦克风会话。等待时系统静音，不识别、不上传，橙点可能仍亮。")
                .font(.footnote).foregroundStyle(.secondary)
            action("开启键盘听写", icon: "keyboard", disabled: dictation.isOffline) {
                fieldFocused = false
                dictation.prepareKeyboard()
            }
        } else {
            Text("说完即关麦，下次可能需要再打开轻声。选 1 或 5 分钟可以连续在键盘里说。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var controls: some View {
        if dictation.stage == .idle {
            if dictation.paired {
                if VoicePicture.supported {
                    pictureControls
                    DisclosureGroup("不使用画中画") {
                        VStack(alignment: .leading, spacing: 12) { shortStandby }
                            .padding(.top, 12)
                    }
                    .font(.subheadline)
                } else {
                    shortStandby
                }
                Button("开始试音") {
                    fieldFocused = false
                    dictation.tryMicrophone()
                }
                .font(.subheadline)
                .frame(minHeight: 44)
                .disabled(dictation.isOffline)
            } else {
                action("登录或配对", icon: "link") { pairing = true }
            }
        } else if let standby = dictation.standby {
            HStack {
                if standby.pictureUntil == .distantFuture {
                    Text("关闭小窗或锁屏时结束")
                } else {
                    Text("自动关闭倒计时")
                    Spacer()
                    Text(standby.pictureUntil ?? standby.expires, style: .timer).monospacedDigit().fixedSize()
                }
            }
            .font(.subheadline)
            action(standby.pictureUntil == nil ? "关闭连续听写" : "关闭免跳转", icon: "power", handler: dictation.cancel)
        } else {
            if dictation.stage == .recording && !dictation.keyboardJob {
                action("完成试音", icon: "stop.fill", handler: dictation.finishPreview)
            }
            Button("取消听写", role: .cancel, action: dictation.cancel)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
    }

    private func action(
        _ title: String, icon: String, disabled: Bool = false, handler: @escaping () -> Void
    ) -> some View {
        Button(action: handler) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(actionInk)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(accent, in: RoundedRectangle(cornerRadius: 14))
                .opacity(disabled ? 0.55 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private var pairingRow: some View {
        Button {
            fieldFocused = false
            pairing = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text("账号与连接")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                Text(dictation.paired ? (MemberAccount.current?.method.rawValue ?? "已配对") : "未连接")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 54)
            .background(surface, in: RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(.plain)
        .disabled(dictation.stage != .idle)
    }

    private var practice: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("试用键盘")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            TextField("在这里试填一句话", text: $sampleField)
                .focused($fieldFocused)
                .font(.body)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(surface, in: RoundedRectangle(cornerRadius: 15))
                .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(accent.opacity(0.18)) }
                .privacySensitive()
            Text("切换到轻声键盘，点麦克风。听写完成后，文字会填到这里。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var instructions: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                instruction("keyboard", "首次使用时，在「设置 → 通用 → 键盘 → 键盘」添加「轻声」。")
                instruction("lock.open", "「允许完全访问」只需开启一次，供键盘和轻声交换本次听写。键盘本身不会联网。")
                instruction("mic.fill", "实心麦克风可以直接说。空心麦克风可能先打开轻声，看到「返回聊天框再说」就点左上角。")
                instruction("checkmark", "键盘显示「正在听」后再说，说完点勾。若系统重建了输入框，核对光标后点「填入这里」。不会自动发送。")
                instruction("power", "键盘左上角的电源键可以提前结束连续听写。试音只用于检查麦克风，不会填入其他应用。")
            }
            .padding(.top, 12)
        } label: {
            Label("键盘设置与帮助", systemImage: "questionmark.circle")
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
        }
    }

    private func instruction(_ icon: String, _ content: String) -> some View {
        Label {
            Text(content)
                .frame(maxWidth: .infinity, alignment: .leading)
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(accent)
                .frame(width: 21)
                .accessibilityHidden(true)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}
