import SwiftUI

struct PersonalDictionaryView: View {
    let archive: HistoryArchive
    @State private var words = PersonalDictionary()
    @State private var preferred = ""
    @State private var heard = ""
    @State private var sample = ""
    @State private var editing: String?
    @State private var deleting: PersonalDictionary.Entry?
    @State private var loading = true
    @State private var saving = false
    @State private var readFailed = false
    @State private var notice = ""
    @FocusState private var focusPreferred: Bool

    private var draft: Result<PersonalDictionary, Error> {
        Result {
            var proposed = words
            try proposed.set(preferred, heard: heard, replacing: editing)
            return proposed
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("个人词典").font(.system(size: 23, weight: .semibold))
                    Label("仅在这台 Mac 加密保存，按账号分开使用", systemImage: "lock.fill")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if !loading && !readFailed {
                    Text("\(words.entries.count) 个词条").foregroundStyle(.secondary)
                }
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if readFailed {
                ContentUnavailableView("暂时无法读取词典", systemImage: "lock.trianglebadge.exclamationmark",
                                       description: Text("原文件已保留。请解锁后重新打开词典。"))
            } else {
                editor
                Divider()
                if words.entries.isEmpty {
                    ContentUnavailableView("还没有词条", systemImage: "character.book.closed",
                        description: Text("添加后，在线和离线听写都会在填入前使用你的写法。"))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(words.entries) { item in
                                row(item)
                                Divider()
                            }
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(minWidth: 520, minHeight: 450)
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(saving)
        .task {
            do { words = try await archive.dictionary() }
            catch { readFailed = true }
            loading = false
            focusPreferred = true
        }
        .alert("删除这个词条？", isPresented: Binding(get: { deleting != nil },
                set: { if !$0 { deleting = nil } }), presenting: deleting) { entry in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                var next = words
                next.remove(id: entry.id)
                save(next, clear: editing == entry.id)
            }
        } message: { entry in
            Text("今后不再自动改成「\(entry.preferred)」。已有的听写历史不变。")
        }
    }

    private var editor: some View {
        let proposed = draft
        let next = try? proposed.get()
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading) {
                    Text("希望写成").fontWeight(.medium)
                    TextField("例如 HushType", text: $preferred)
                        .focused($focusPreferred).accessibilityLabel("希望写成")
                }
                VStack(alignment: .leading) {
                    Text("常听成（选填）").fontWeight(.medium)
                    TextField("例如 hush type", text: $heard).accessibilityLabel("常听成")
                }
                if editing != nil {
                    Button("取消", action: reset)
                }
                Button(editing == nil ? "添加" : "保存") {
                    if let next { save(next, clear: true) }
                }
                .buttonStyle(.borderedProminent).disabled(next == nil)
                .keyboardShortcut(.defaultAction)
            }
            if !notice.isEmpty {
                Text(notice).foregroundStyle(.red)
            } else if case .failure(let error) = proposed, !preferred.isEmpty {
                Text(error.localizedDescription).foregroundStyle(.red)
            } else {
                Text("中文专名请填写常见错词。只改英文大小写时可留空。").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 7) {
                Label("试一句", systemImage: "text.magnifyingglass").fontWeight(.medium)
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("原句").foregroundStyle(.secondary)
                        TextField("输入一句话，预览保存后的效果", text: $sample)
                            .textFieldStyle(.roundedBorder).accessibilityLabel("试一句")
                    }
                    GridRow {
                        Text("效果").foregroundStyle(.secondary)
                        Text(sample.isEmpty ? "试写内容不会保存" : (next ?? words).applying(to: sample))
                            .foregroundStyle(sample.isEmpty ? Color.secondary : Color.primary)
                            .lineLimit(3).textSelection(.enabled).privacySensitive().padding(.leading, 6)
                    }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
        }
        .controlSize(.large)
        .autocorrectionDisabled()
    }

    private func row(_ item: PersonalDictionary.Entry) -> some View {
        HStack(spacing: 10) {
            if !item.heard.isEmpty {
                Text(item.heard).foregroundStyle(.secondary).privacySensitive()
                Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Text(item.preferred).fontWeight(.medium).privacySensitive()
            Spacer()
            Button {
                editing = item.id
                preferred = item.preferred
                heard = item.heard
                notice = ""
                focusPreferred = true
            } label: { Image(systemName: "pencil").frame(width: 28, height: 28) }
                .accessibilityLabel("编辑词条").help("编辑")
            Button { deleting = item } label: { Image(systemName: "trash").frame(width: 28, height: 28) }
                .accessibilityLabel("删除词条").help("删除")
        }
        .buttonStyle(.plain).padding(.vertical, 6)
    }

    private func reset() {
        editing = nil
        preferred = ""
        heard = ""
        notice = ""
        focusPreferred = true
    }

    private func save(_ value: PersonalDictionary, clear: Bool) {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await archive.saveDictionary(value)
                words = value
                notice = ""
                if clear { reset() }
            } catch {
                notice = "未能保存词典，请重试。"
            }
        }
    }
}
