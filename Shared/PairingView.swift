import SwiftUI

@MainActor
struct PairingView: View {
    @Environment(\.dismiss) private var dismiss
    private let enterprise = MemberAccount.enterprise
    @State private var member = MemberAccount.current
    @State private var memberMode = MemberAccount.selected
    @State private var method: LoginMethod? = MemberAccount.selected || PinnedTransport.certificate == nil ? .feishu : nil
    @State private var address = MemberAccount.current?.origin.host ?? ""
    @State private var invitation = ""
    @State private var message = ""
    @State private var busy = false
    @State private var task: Task<Void, Never>?
    @State private var browser = LoginBrowser()

    var body: some View {
        VStack(alignment:.leading, spacing:20) {
            HStack(spacing:10) {
                Image(systemName:"lock.shield.fill").foregroundStyle(.teal).font(.title2)
                Text(enterprise.required ? "轻声 · 企业版" : "账号与连接").font(.title2.bold())
                Spacer()
                Button(enterprise.required && member == nil ? "稍后" : "完成") { dismiss() }.disabled(busy)
            }
            #if os(macOS)
            content
            #else
            ScrollView { content }
                .scrollDismissesKeyboard(.interactively)
            #endif
        }
        .padding(24)
        .tint(.teal)
        .interactiveDismissDisabled(busy)
        #if os(macOS)
        .frame(width:460)
        #endif
        .onReceive(NotificationCenter.default.publisher(for:MemberAccount.changed)) { _ in
            member = MemberAccount.current
            memberMode = MemberAccount.selected
            invitation = ""
        }
        .onDisappear { task?.cancel(); browser.cancel() }
    }

    private var content: some View {
        VStack(alignment:.leading, spacing:16) {
            if let member {
                Label("\(member.method.rawValue) · 已连接", systemImage:"checkmark.shield.fill")
                    .font(.headline).foregroundStyle(.teal)
                VStack(alignment:.leading, spacing:7) {
                    Text(member.origin.host).font(.headline)
                    Text("账号 \(member.account.prefix(8)) · \(member.expires.formatted(date:.abbreviated, time:.shortened)) 到期")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth:.infinity, alignment:.leading).padding(14)
                .background(.quaternary.opacity(0.5), in:RoundedRectangle(cornerRadius:12))
                Text("语音只发给上面的服务。退出后，本设备会清除登录凭据和当前结果。")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("测试连接") { testConnection() }
                    Spacer()
                    Button("退出登录", role:.destructive) { signOut(member) }
                }.disabled(busy)
            } else if enterprise.required {
                if let site = enterprise.site {
                    VStack(alignment:.leading, spacing:7) {
                        Text("使用公司飞书账号登录").font(.headline)
                        Text(site.host).font(.callout).textSelection(.enabled)
                    }
                    Text("飞书只用于验证身份。听写时，录音会加密传到上面的企业服务。")
                        .font(.callout).foregroundStyle(.secondary)
                    Button { signIn(.feishu) } label: {
                        Label("使用飞书登录", systemImage:"building.2").frame(maxWidth:.infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(busy)
                } else {
                    Text("企业服务地址配置有误，请联系管理员。").foregroundStyle(.secondary)
                }
            } else {
                Picker("连接方式", selection:$method) {
                    if PinnedTransport.certificate != nil {
                        Text("个人配对").tag(LoginMethod?.none)
                    }
                    #if os(macOS)
                    if PinnedTransport.certificate == nil {
                        Text("本机听写").tag(LoginMethod?.none)
                    }
                    #endif
                    Text("飞书登录").tag(LoginMethod?.some(.feishu))
                    Text("好友邀请").tag(LoginMethod?.some(.invite))
                }
                .pickerStyle(.segmented).labelsHidden().disabled(busy)
                .onChange(of:method) { _, _ in message = ""; invitation = "" }
                if let method {
                    Text(method == .feishu ? "用企业飞书账号登录，无需安装 Tailscale。" : "向机主索取服务域名和一次性邀请，无需飞书账号。")
                        .font(.headline)
                    VStack(alignment:.leading, spacing:8) {
                        Text("服务域名").font(.callout).foregroundStyle(.secondary)
                        TextField("voice.example.org", text:$address)
                            #if os(iOS)
                            .keyboardType(.URL).textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled().textFieldStyle(.roundedBorder)
                        if method == .invite {
                            SecureField("粘贴一次性邀请", text:$invitation)
                                .textFieldStyle(.roundedBorder).privacySensitive()
                        }
                    }
                    .disabled(busy)
                    Text("登录后，录音会加密发往这个域名。请先和管理员或机主核对地址。")
                        .font(.callout).foregroundStyle(.secondary)
                    Button { signIn(method) } label: {
                        Label(method == .feishu ? "使用飞书登录" : "接受邀请",
                              systemImage:method == .feishu ? "building.2" : "person.badge.plus")
                            .frame(maxWidth:.infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(busy || address.isEmpty || (method == .invite && invitation.isEmpty))
                } else if memberMode {
                    Text(PinnedTransport.certificate == nil ? "切换后使用本机模型，恢复本机听写历史。" : "切换后会恢复本设备的个人配对和本机历史。")
                    Button("切换到个人模式") {
                        do { try MemberAccount.clear(usePersonal:true) }
                        catch { message = MemberError.keychain.localizedDescription }
                    }.buttonStyle(.borderedProminent).disabled(busy)
                } else if PinnedTransport.certificate == nil {
                    Text("在设置中下载本机听写模型后，即可离线使用，无需登录。")
                } else {
                    PersonalPairing(busy:$busy)
                }
            }
            if busy && (method != nil || member != nil) { ProgressView().controlSize(.small) }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal:false, vertical:true)
        .frame(maxWidth:.infinity, alignment:.leading)
        .controlSize(.large)
    }

    private func run(_ work: @escaping @MainActor () async throws -> String) {
        busy = true
        message = ""
        task = Task {
            defer { busy = false; task = nil }
            do { message = try await work() }
            catch { message = (error as? MemberError ?? .unreachable).localizedDescription }
        }
    }

    private func signIn(_ method: LoginMethod) {
        run {
            let site = try enterprise.site ?? MemberOrigin(address)
            guard enterprise.allows(site, method) else { throw MemberError.denied }
            let profile = try await MemberTransport(site).login(method, invitation:invitation, openBrowser:browser.open)
            do {
                try Task.checkCancellation()
                try MemberAccount.signIn(profile)
            } catch {
                try? await MemberTransport(site).logout(token:profile.token)
                throw error
            }
            invitation = ""
            address = site.host
            return "已登录，可以开始听写。"
        }
    }

    private func testConnection() {
        run { try await Pairing.action("status") }
    }

    private func signOut(_ profile: MemberProfile) {
        run {
            try MemberAccount.clear()
            do { try await MemberTransport(profile.origin).logout(token:profile.token) }
            catch { return "已退出本机。服务端暂时无法撤销，请联系管理员或等待会话到期。" }
            return "已退出登录。"
        }
    }
}
