import SwiftUI
import Security

enum HushError: LocalizedError {
    case unpaired, unavailable, offline, badCode, keychain, tooLong, audio, noSpeech
    var errorDescription: String? {
        switch self {
        case .unpaired: return "请先在轻声中配对这台设备。"
        case .unavailable: return "无法连接私有服务，请确认 Tailscale 已连接。"
        case .offline: return "本机识别未就绪，请检查语音模型和运行环境。"
        case .badCode: return "配对码无效或已过期，请在 Mac 重新生成。"
        case .keychain: return "无法保存设备凭据，请解锁后重试。"
        case .tooLong: return "本次听写已达到 5 分钟上限。"
        case .audio: return "麦克风不可用，请检查权限和输入设备。"
        case .noSpeech: return "没有识别到文字，请再试一次。"
        }
    }
}

/// The app trusts one private certificate. A proxy, browser login or redirect
/// must never receive a device credential, even on another trusted network.
final class PinnedTransport: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = PinnedTransport()
    static let host = Bundle.main.object(forInfoDictionaryKey: "HushHost") as? String ?? "dictation.example.invalid"
    static let certificate = Bundle.main.url(forResource: "public", withExtension: "cer")
        .flatMap { try? Data(contentsOf: $0) }

    func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 360
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == Self.host, let trust = space.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first, SecCertificateCopyData(leaf) as Data == Self.certificate,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func request(_ route: String, token: String?) -> URLRequest {
        let scheme = route == "dictate" ? "wss" : "https"
        var req = URLRequest(url: URL(string: "\(scheme)://\(host):47351/v1/\(route)")!)
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return req
    }
}

@MainActor
enum Pairing {
    private static let query: [String:Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "org.example.hushtype") + ".private",
        kSecAttrAccount as String: PinnedTransport.host
    ]

    static var token: String? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data, let value = String(data: data, encoding: .utf8) { return value }
        #if os(macOS)
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support")
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "org.example.hushtype.mac")
        #else
        let folder = URL.cachesDirectory
        #endif
        let file = folder.appendingPathComponent("device.onetime")
        guard let value = try? String(contentsOf: file, encoding: .utf8), value.count == 64,
              value.allSatisfy({ $0.isHexDigit }), (try? save(value)) != nil else { return nil }
        try? FileManager.default.removeItem(at: file)
        return value
    }

    static var isConfigured: Bool { MemberAccount.selected ? MemberAccount.current != nil : token != nil }

    static func connection() -> (URLSession, URLRequest)? {
        if MemberAccount.selected {
            guard let member = MemberAccount.current else { return nil }
            return (MemberTransport(member.origin).session(), member.voiceRequest)
        }
        guard let token else { return nil }
        return (PinnedTransport.shared.makeSession(), PinnedTransport.request("dictate", token:token))
    }

    static func rejected(_ request: URLRequest) {
        guard let profile = MemberAccount.current, request.url == profile.voiceRequest.url,
              request.value(forHTTPHeaderField:"Authorization") == "Bearer "+profile.token else { return }
        try? MemberAccount.clear()
    }

    private static func save(_ value: String) throws {
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = Data(value.utf8)
        var result = SecItemAdd(item as CFDictionary, nil)
        if result == errSecDuplicateItem {
            result = SecItemUpdate(query as CFDictionary,
                [kSecValueData as String: Data(value.utf8)] as CFDictionary)
        }
        guard result == errSecSuccess else { throw HushError.keychain }
    }

    static func action(_ route: String, code: String = "") async throws -> String {
        if MemberAccount.selected {
            guard route == "status", let profile = MemberAccount.current else { throw MemberError.expired }
            do {
                let ready = try await MemberTransport(profile.origin).status(token:profile.token)
                return ready ? "服务已就绪" : "已连接，模型正在准备"
            } catch MemberError.expired {
                rejected(profile.voiceRequest)
                throw MemberError.expired
            }
        }
        let bearer = route == "pair" ? nil : token
        if route != "pair" && bearer == nil { throw HushError.unpaired }
        var req = PinnedTransport.request(route, token: bearer)
        req.timeoutInterval = 6
        if route != "status" {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(["code":code])
        }
        let session = PinnedTransport.shared.makeSession()
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String:Any] else {
            throw route == "pair" ? HushError.badCode : HushError.unavailable
        }
        if route == "pair", let value = json["token"] as? String, value.count == 64 {
            try save(value)
            return "配对成功"
        }
        if route == "invite", let code = json["code"] as? String { return code }
        return json["ready"] as? Bool == true ? "私有服务已就绪" : "私有服务已连接，模型正在准备"
    }
}

@MainActor
struct PersonalPairing: View {
    @Binding var busy: Bool
    @State private var code = ""
    @State private var message = ""
    @State private var paired = Pairing.isConfigured
    @State private var expires = Date.distantPast
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(paired ? "此设备已配对 · 私有服务" : "与私有服务配对").font(.headline)
            #if os(macOS)
            Text("在 iPhone 上打开轻声，选择配对并输入下方的限时码。两台设备都需要连接 Tailscale。")
            if !code.isEmpty {
                TimelineView(.periodic(from: .now, by: 1)) { time in
                    if time.date < expires {
                        Text(code.prefix(4) + "  " + code.suffix(4)).font(.largeTitle.monospacedDigit().bold())
                        Text("剩余 \(Int(expires.timeIntervalSince(time.date))) 秒 · 仅使用一次").foregroundStyle(.secondary)
                    } else { Text("配对码已过期") }
                }
            }
            Button("生成 iPhone 配对码") { run("invite") }.disabled(busy || !paired).buttonStyle(.borderedProminent)
            #else
            Text("连接 Tailscale，再输入 Mac 上「轻声 → 账号与连接 → 个人配对」生成的 8 位配对码。")
            SecureField("8 位配对码", text:$code).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                .onChange(of: code) { _, text in code = String(text.filter(\.isNumber).prefix(8)) }
            Button("配对这台 iPhone") { run("pair") }.disabled(busy || code.count != 8).buttonStyle(.borderedProminent)
            #endif
            HStack {
                Button("测试连接") { run("status") }.disabled(busy || !paired)
                if busy { ProgressView().controlSize(.small) }
            }
            Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func run(_ route: String) {
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                let result = try await Pairing.action(route, code: code)
                if route == "invite" { code = result; expires = Date().addingTimeInterval(180) }
                else { message = result }
                if route == "pair" { paired = true; code = "" }
            } catch { message = (error as? HushError ?? .unavailable).localizedDescription }
        }
    }
}
