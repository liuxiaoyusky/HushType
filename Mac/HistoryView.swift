import SwiftUI

struct HistoryView: View {
    let archive: HistoryArchive
    @ObservedObject var model: SetupModel
    @State private var items: [HistoryArchive.Entry] = []
    @State private var query = ""
    @State private var pending: [UUID] = []
    @State private var notice = ""
    @State private var loading = true

    private var visible: [HistoryArchive.Entry] {
        query.isEmpty ? items : items.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("听写历史").font(.system(size: 23, weight: .semibold))
                    Label("仅在这台 Mac 加密保留，直到你删除", systemImage: "lock.fill")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("清空历史…") { pending = items.map(\.id) }
                    .disabled(items.isEmpty || !query.isEmpty || !notice.isEmpty)
                    .help(query.isEmpty ? "删除全部听写记录" : "请先清除搜索条件")
            }
            .padding(.bottom, 17)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索听写内容", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("清除搜索")
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
            .padding(.bottom, 12)
            if !notice.isEmpty {
                Text(notice).foregroundStyle(.secondary).padding(.vertical, 8)
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visible.isEmpty {
                ContentUnavailableView(query.isEmpty ? "还没有听写记录" : "没有匹配的记录",
                                       systemImage: query.isEmpty ? "waveform" : "magnifyingglass",
                                       description: Text(query.isEmpty ? "按 Fn 开始听写，完成后就能在这里找到。" : "换个关键词试试。"))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(visible) { entry in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(entry.date.formatted(.dateTime.year().month().day().hour().minute().second()
                                        .locale(Locale(identifier: "zh_CN"))))
                                        .font(.callout).foregroundStyle(.secondary)
                                    Spacer()
                                    CopyResultButton(text: entry.text)
                                    Button { pending = [entry.id] } label: {
                                        Image(systemName: "trash").frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(.plain).foregroundStyle(.secondary)
                                    .accessibilityLabel("删除这条记录").help("删除这条记录")
                                }
                                Text(entry.text).font(.system(size: 16)).lineSpacing(4)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled).privacySensitive()
                            }
                            .padding(.vertical, 14)
                            Divider()
                        }
                    }
                }
            }
        }
        .padding(24).frame(minWidth: 460, minHeight: 380)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: model.historyRevision) {
            do {
                let result = try await archive.read()
                try Task.checkCancellation()
                items = result.entries
                notice = result.unreadable == 0 ? "" : "有 \(result.unreadable) 条记录暂时无法读取，已保留加密文件。"
            } catch {
                if !Task.isCancelled { notice = "暂时无法读取本机历史，请稍后重试。" }
            }
            loading = false
        }
        .alert(pending.count == 1 ? "删除这条听写记录？" : "清空全部听写历史？",
               isPresented: Binding(get: { !pending.isEmpty }, set: { if !$0 { pending = [] } }),
               presenting: pending) { ids in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                Task {
                    do {
                        try await archive.remove(ids)
                        model.historyRevision += 1
                    } catch { notice = "删除未完成，请重试。" }
                }
            }
        } message: { _ in
            Text("删除后无法恢复。已填入其他应用的文字不会被删除。")
        }
    }
}
