import ActivityKit
import SwiftUI
import WidgetKit

@main
struct HushActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivity.self) { context in
            let view = ListeningStatus(context: context)
            HStack(spacing: 13) {
                view.symbol.font(.title2).frame(width: 32)
                view.label
                Spacer(minLength: 6)
                view.time
                view.stop
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .foregroundStyle(.white)
            .activityBackgroundTint(Color(red: 0.045, green: 0.085, blue: 0.079))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let view = ListeningStatus(context: context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 10) {
                        view.symbol.font(.title3)
                        view.label
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 12) {
                        view.time
                        view.stop
                    }
                    .padding(.trailing, 4)
                }
            } compactLeading: {
                view.symbol
            } compactTrailing: {
                view.compact
            } minimal: {
                view.symbol
            }
            .keylineTint(view.tint)
        }
    }
}

private struct ListeningStatus {
    let context: ActivityViewContext<DictationActivity>
    private var state: DictationActivity.ContentState { context.state }

    var tint: Color {
        if context.isStale { return .gray }
        return state.phase == .recording ? .orange : Color(red: 0.58, green: 0.92, blue: 0.77)
    }

    private var title: String {
        if context.isStale { return "已超时" }
        switch state.phase {
        case .returning: return "返回键盘"
        case .recording: return "正在听"
        case .processing: return "正在整理"
        case .standby: return "已静音"
        }
    }

    private var icon: String {
        if context.isStale { return "mic.slash" }
        switch state.phase {
        case .returning: return "arrow.uturn.backward"
        case .recording: return "waveform"
        case .processing: return "text.alignleft"
        case .standby: return "mic.slash.fill"
        }
    }

    var symbol: some View {
        Image(systemName: icon)
            .foregroundStyle(tint)
            .accessibilityLabel("轻声，\(title)")
    }

    var label: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("轻声").font(.caption).foregroundStyle(.secondary)
            Text(title).font(.headline).lineLimit(1)
        }
    }

    @ViewBuilder var compact: some View {
        if !context.isStale, state.phase == .recording || state.phase == .standby {
            time
        } else {
            Text(context.isStale ? "结束" : state.phase == .processing ? "整理" : "返回")
                .font(.caption.weight(.medium)).foregroundStyle(tint)
        }
    }

    @ViewBuilder var time: some View {
        if !context.isStale && state.phase != .processing {
            Text(timerInterval: state.start...state.end, countsDown: state.phase != .recording, showsHours: false)
                .font(.system(.subheadline, design: .rounded).weight(.medium))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 46)
                .foregroundStyle(tint)
        }
    }

    var stop: some View {
        Button(intent: StopDictationIntent(session: context.attributes.session)) {
            Image(systemName: "power")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.16), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("结束轻声听写")
    }
}
