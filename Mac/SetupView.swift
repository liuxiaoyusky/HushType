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
    @Published var functionKeyAvailable = false
    var shortcutLabel: String {
        if functionKeyAvailable { return shortcutAvailable ? "Fn 或 ⌃⌥空格" : "Fn" }
        return shortcutAvailable ? "⌃⌥空格" : ""
    }
    @Published var previewing = false
    @Published var busy = false
    @Published var historyRevision = 0
    var showHistory: () -> Void = {}
    var tryVoice: () -> Void = {}

    func refresh() {
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        accessibility = AXIsProcessTrusted()
        paired = Pairing.isConfigured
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
                    icon: "link", title: "配对",
                    detail: model.paired ? "已配置 · 有需要时可在 Mac 本机识别" : "还未配对 · 可尝试 Mac 本机识别",
                    button: model.paired ? "管理" : "配对"
                ) {
                    model.showingPairing = true
                }
                Divider().padding(.leading, 36)
                setupRow(
                    icon: "clock.arrow.circlepath", title: "听写历史",
                    detail: "仅本机加密保留 · 可搜索、复制和删除",
                    button: "查看", action: model.showHistory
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
                Text("部分应用会临时粘贴并恢复剪贴板。未能填入时可一键复制。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("试音不计入历史。")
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
