import AppKit
import ApplicationServices
import AVFoundation
import SwiftUI

@MainActor
final class SetupModel: ObservableObject {
    @Published private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published private(set) var accessibility = AXIsProcessTrusted()
    @Published private(set) var paired = Pairing.isConfigured
    @Published var showingPairing = false
    @Published var shortcutAvailable = true
    @Published var reinsertAvailable = false
    @Published var livePreview = UserDefaults.standard.object(forKey:"livePreview") as? Bool ?? true {
        didSet { UserDefaults.standard.set(livePreview, forKey:"livePreview") }
    }
    @Published var connectionLabel = ""
    @Published var allowTemporaryPaste = UserDefaults.standard.object(forKey:"allowTemporaryPaste") as? Bool ?? true {
        didSet { UserDefaults.standard.set(allowTemporaryPaste, forKey:"allowTemporaryPaste") }
    }
    @Published var functionKeyAvailable = false
    var shortcutLabel: String {
        if functionKeyAvailable { return shortcutAvailable ? "Fn 或 ⌃⌥空格" : "Fn" }
        return shortcutAvailable ? "⌃⌥空格" : ""
    }
    @Published var previewing = false
    @Published var busy = false
    @Published var historyRevision = 0
    var showHistory: () -> Void = {}
    var showDictionary: () -> Void = {}
    var tryVoice: () -> Void = {}

    func refresh() {
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        accessibility = AXIsProcessTrusted()
        paired = Pairing.isConfigured
        if let member = MemberAccount.current { connectionLabel = member.method.rawValue + " · " + member.origin.host }
        else if MemberAccount.selected { connectionLabel = "已退出或登录过期，请重新连接" }
        else { connectionLabel = paired ? "个人配对 · 支持本机备用" : "本机识别 · 可登录飞书或接受好友邀请" }
    }

    func grantMicrophone() {
        if microphone == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        } else {
            openPrivacy("Microphone")
        }
    }

    func grantAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { openPrivacy("Accessibility") }
        refresh()
    }

    private func openPrivacy(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 13) {
                Image(systemName: "waveform")
                    .font(.system(size: 23, weight: .semibold))
                    .frame(width: 49, height: 49)
                    .foregroundStyle(Color(red: 0.13, green: 0.36, blue: 0.30))
                    .background(Color(red: 0.70, green: 0.91, blue: 0.83), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("轻声").font(.system(size: 25, weight: .semibold))
                    Text("普通话、粤语和英语听写").foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: model.tryVoice) {
                    Label(model.previewing ? "完成试音" : "开始试音",
                          systemImage: model.previewing ? "checkmark" : "mic.fill")
                        .padding(.horizontal, 4)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.13, green: 0.36, blue: 0.30))
                .disabled(model.microphone != .authorized || model.busy)
            }

            VStack(spacing: 0) {
                setupRow(
                    icon: "mic", title: "麦克风",
                    detail: model.microphone == .authorized ? "已允许 · 只在你开始听写后录音" : "开始听写前需要授权",
                    button: model.microphone == .authorized ? nil : (model.microphone == .notDetermined ? "授权" : "打开设置"),
                    action: model.grantMicrophone
                )
                Divider().padding(.leading, 36)
                setupRow(
                    icon: "text.cursor", title: "辅助功能",
                    detail: model.accessibility ? "已允许 · 可自动填入原来的输入框" : "授权后可自动填入 · 也可在轻声查看文字",
                    button: model.accessibility ? nil : "打开设置", action: model.grantAccessibility
                )
                Divider().padding(.leading, 36)
                setupRow(
                    icon: "link", title: "账号与连接",
                    detail: model.connectionLabel,
                    button: model.paired ? "管理" : "登录或配对"
                ) {
                    model.showingPairing = true
                }
                Divider().padding(.leading, 36)
                setupRow(
                    icon: "clock.arrow.circlepath", title: "听写历史",
                    detail: "仅本机加密保留 · 可搜索、复制和删除",
                    button: "查看", action: model.showHistory
                )
                Divider().padding(.leading, 36)
                setupRow(
                    icon: "character.book.closed", title: "个人词典",
                    detail: "统一专名和英文大小写 · 在线和离线都生效",
                    button: "编辑", action: model.showDictionary
                )
            }

            VStack(alignment: .leading, spacing: 5) {
                Label(model.shortcutLabel.isEmpty ? "快捷键不可用，可从菜单栏开始听写" :
                        "轻按 \(model.shortcutLabel) 开始，再按一次完成",
                      systemImage: "keyboard")
                    .fontWeight(.medium)
                if !model.functionKeyAvailable {
                    Text("Fn 暂不可用，请检查轻声的辅助功能权限。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text("录音时按 Esc 或点「取消」可丢弃。填入后由你确认并发送。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(model.reinsertAvailable ? "换好输入框后，按 ⌃⌥V 补填上一句。" : "可从菜单栏选择「补填上一句」。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle("录音时在浮窗预览草稿（需服务端支持）", isOn:$model.livePreview)
                    .padding(.top, 7)
                Toggle("在微信、飞书等应用允许临时粘贴", isOn:$model.allowTemporaryPaste)
                Text(model.allowTemporaryPaste ? "粘贴后尝试恢复剪贴板。剪贴板工具仍可能留存副本。" : "只尝试直接填入。无法写入时，可在结果卡上点复制。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(26)
        .frame(width: 496)
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
        .sheet(isPresented: $model.showingPairing, onDismiss: model.refresh) {
            PairingView()
        }
    }

    private func setupRow(icon: String, title: String, detail: String, button: String?,
                          action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 25)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if let button {
                Button(button, action: action)
                    .controlSize(.regular)
                    .accessibilityLabel("\(title)，\(button)")
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 11)
    }
}

struct LocalResultView: View {
    let result: String

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("听写结果").font(.title2.weight(.semibold))
                Spacer()
                CopyResultButton(text: result)
            }
            Text("日常听写可从菜单栏的「听写历史」找回。试音结果只显示一次。")
                .foregroundStyle(.secondary)
            ScrollView {
                Text(result)
                    .textSelection(.enabled)
                    .font(.system(size: 16))
                    .lineSpacing(4)
                    .privacySensitive()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(13)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(22)
        .frame(minWidth: 420, minHeight: 230)
    }
}
