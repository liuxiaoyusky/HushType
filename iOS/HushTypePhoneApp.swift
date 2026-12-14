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
        }
    }
}

private struct PhoneHome: View {
    @ObservedObject var dictation: PhoneDictation
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var pairing = false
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
                header
                listeningCard
                pairingRow
                practice
                instructions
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
        case .idle: dictation.isOffline ? "私有服务不可用" : "私人听写"
        case .starting: "正在准备"
        case .recording: "正在听"
        case .processing: "正在整理"
        }
    }

    private var listeningDetail: String {
        switch dictation.stage {
        case .idle:
            if dictation.isOffline { "手机离线后无法听写，连网后可再试。" }
            else if let notice = dictation.notice { notice }
            else if let member = MemberAccount.current { "语音仅交给 "+member.origin.host+" 处理。轻声不保存录音和听写历史。" }
            else if MemberAccount.selected { "请重新登录或切换到个人配对。" }
            else { "语音仅交给你连接的私有服务处理。轻声不保存录音和听写历史。" }
        case .starting: dictation.shouldReturnToKeyboard ? "麦克风准备好后再返回。" : "正在准备麦克风和私有连接。"
        case .recording:
            if dictation.shouldReturnToKeyboard { "点左上角返回原 App，或切回原来的输入框。说完点键盘上的对勾。" }
            else if dictation.keyboardJob { "说完点键盘上的对勾。" }
            else { "说几句话，点完成即可查看本次试音。" }
        case .processing: "麦克风已关闭。"
        }
    }

    @ViewBuilder
    private var controls: some View {
        if dictation.stage == .idle {
            if dictation.paired {
                action("开始试音", icon: "waveform", disabled: dictation.isOffline) {
                    fieldFocused = false
                    dictation.tryMicrophone()
                }
            } else {
                action("登录或配对", icon: "link") { pairing = true }
            }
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
                instruction("globe", "点键盘的麦克风。跳到轻声时，看到「正在听」再返回原 App。若未跳转，可点「打开轻声」，或用「打开轻声听写」快捷指令。说完点对勾。")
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
