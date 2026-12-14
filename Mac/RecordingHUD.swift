import AppKit
import SwiftUI

@MainActor
final class RecordingHUD {
    enum Mode {
        case recording, processing, issue, result
    }

    struct Content {
        var mode: Mode
        var status: String
        var result: String = ""
        var draft: String = ""

        var hasResult: Bool { mode == .result && !result.isEmpty }
        var hasDraft: Bool { mode == .recording && !draft.isEmpty }
    }

    final class Presentation: ObservableObject {
        @Published var content = Content(mode: .recording, status: "")
        @Published var levels = Array(repeating: CGFloat(0), count: 9)
        var started = Date()
    }

    private let presentation = Presentation()
    var content: Content { presentation.content }
    private let finish: () -> Void
    private let cancel: () -> Void
    private let reveal: () -> Void
    private lazy var panel = makePanel()
    private var anchorScreen: NSScreen?
    private var dismissal: Task<Void, Never>?

    init(finish: @escaping () -> Void, cancel: @escaping () -> Void, reveal: @escaping () -> Void) {
        self.finish = finish
        self.cancel = cancel
        self.reveal = reveal
    }

    func complete(_ text: String, needsCopy: Bool, status: String = "请检查输入框，未确认填入") {
        guard needsCopy else { hide(); return }
        show(.init(mode: .result, status: status, result: text))
    }

    func show(_ content: Content) {
        dismissal?.cancel()
        if content.mode == .recording && (self.content.mode != .recording || !panel.isVisible) {
            presentation.started = Date()
            presentation.levels = Array(repeating: 0, count: 9)
        }
        presentation.content = content
        if !panel.isVisible {
            let pointer = NSEvent.mouseLocation
            anchorScreen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main
        }
        guard let frame = (anchorScreen ?? NSScreen.main)?.visibleFrame else { return }
        let width: CGFloat = min(content.hasResult || content.hasDraft ? 422 : 342, frame.width - 24)
        let height: CGFloat
        switch content.mode {
        case .result:
            let lines = content.result.split(separator: "\n", omittingEmptySubsequences: false)
                .reduce(0) { $0 + max(1, ($1.utf16.count + 21) / 22) }
            height = 100 + 23 * CGFloat(min(lines, 5))
        case .issue: height = 76
        case .recording where content.hasDraft: height = 109
        default: height = 68
        }
        let windowFrame = NSRect(x: frame.midX - width / 2, y: frame.minY + 26, width: width, height: height)
        if panel.frame != windowFrame { panel.setFrame(windowFrame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
        let result = content.hasResult
        if result || content.mode == .issue {
            dismissal = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(result ? 5 : 8))
                    if result {
                        self?.panel.orderOut(nil)
                        self?.anchorScreen = nil
                        // The menu can reopen this result for one minute in total.
                        try await Task.sleep(for: .seconds(55))
                    }
                    self?.hide()
                } catch { return }
            }
        }
    }

    func meter(_ data: Data) {
        guard content.mode == .recording else { return }
        let amplitude = data.withUnsafeBytes { raw -> CGFloat in
            let pcm = raw.bindMemory(to: Int16.self)
            let peak = stride(from: 0, to: pcm.count, by: 8).reduce(0) { max($0, abs(Int(pcm[$1]))) }
            return min(1, sqrt(CGFloat(peak) / 14_000))
        }
        presentation.levels = Array(presentation.levels.dropFirst()) + [amplitude]
    }

    func hide() {
        dismissal?.cancel()
        dismissal = nil
        panel.orderOut(nil)
        anchorScreen = nil
        presentation.content = Content(mode: .recording, status: "")
    }

    private func makePanel() -> NSPanel {
        let panel = HUDPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.isRestorable = false
        panel.sharingType = .none
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = HUDHostingView(rootView: HUDView(
            hud: presentation, finish: finish, cancel: cancel, reveal: reveal
        ))
        return panel
    }
}

private final class HUDPanel: NSPanel {
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }
}

private final class HUDHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct CopyResultButton: View {
    let text: String
    var didCopy: (() -> Void)? = nil
    @State private var copied = false

    // Manual only. Mark as sensitive for cooperating clipboard managers
    // and exclude this copy from Universal Clipboard.
    static func write(_ text: String, to board: NSPasteboard, didCopy: (() -> Void)? = nil) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return false }
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else { return false }
        didCopy?()
        return true
    }

    var body: some View {
        Button {
            copied = Self.write(text, to: .general, didCopy: didCopy)
        } label: {
            Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 12)
                .frame(height: 30)
                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                .background(Color.primary, in: Capsule())
        }
        .buttonStyle(.plain)
        .help("仅在这台 Mac 上复制")
        .onChange(of: text) { _, _ in copied = false }
    }
}

private struct HUDView: View {
    @ObservedObject var hud: RecordingHUD.Presentation
    let finish: () -> Void
    let cancel: () -> Void
    let reveal: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var recording: Bool { hud.content.mode == .recording }
    private let mint = Color(red: 0.58, green: 0.93, blue: 0.82)

    var body: some View {
        Group {
            if hud.content.hasResult {
                resultCard
            } else if hud.content.hasDraft {
                VStack(spacing: 7) {
                    controls.frame(height: 48)
                    HStack(spacing: 8) {
                        Text("预览").font(.system(size: 11, weight: .medium)).foregroundStyle(mint)
                        Text(hud.content.draft).privacySensitive()
                            .font(.system(size: 14)).lineLimit(2).truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(.horizontal, 20)
                }
            } else {
                controls
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(Color(red: 0.105, green: 0.11, blue: 0.12).opacity(0.98),
                    in: RoundedRectangle(cornerRadius: hud.content.hasResult ? 21 : 30, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: hud.content.hasResult ? 21 : 30, style: .continuous)
                .strokeBorder(.white.opacity(0.13))
        }
        .environment(\.colorScheme, .dark)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            close
            if hud.content.mode == .issue {
                Text(hud.content.status).font(.system(size: 14, weight: .medium))
                    .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                if recording {
                    HStack(spacing: 3) {
                        ForEach(hud.levels.indices, id: \.self) { index in
                            Capsule().frame(width: 3, height: 4 + 28 * hud.levels[index])
                        }
                    }
                    .animation(reduceMotion ? nil : .linear(duration: 0.09), value: hud.levels)
                    .foregroundStyle(mint)
                    .accessibilityHidden(true)
                } else {
                    ProgressView().controlSize(.small).frame(width: 40)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(recording ? "正在听" : "正在整理").font(.system(size: 15, weight: .semibold))
                        if recording {
                            Text(hud.started, style: .timer)
                                .font(.system(size: 13, design: .rounded)).monospacedDigit()
                                .foregroundStyle(.white.opacity(0.78))
                        }
                    }
                    Text(hud.content.status).font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.69)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if recording {
                    Button(action: finish) {
                        Image(systemName: "checkmark").font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.black).frame(width: 52, height: 40)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("完成听写")
                    .help("完成听写")
                }
            }
        }
        .padding(.horizontal, 15)
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "text.alignleft")
                    .foregroundStyle(mint)
                Text(hud.content.status).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                Spacer()
                close
            }
            Button(action: reveal) {
                Text(hud.content.result)
                    .font(.system(size: 16, weight: .medium))
                    .lineSpacing(3)
                    .lineLimit(5)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .privacySensitive()
            }
            .buttonStyle(.plain)
            .accessibilityHint("打开本次听写全文")
            HStack(spacing: 16) {
                Spacer()
                Button("展开全文", action: reveal).buttonStyle(.plain).font(.system(size: 13, weight: .medium))
                CopyResultButton(text: hud.content.result, didCopy: cancel)
            }
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 10)
    }

    private var close: some View {
        let label = (recording || hud.content.mode == .processing) && !hud.content.hasResult ? "取消听写" : "关闭"
        return Button(action: cancel) {
            Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 30).background(.white.opacity(0.10), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}
