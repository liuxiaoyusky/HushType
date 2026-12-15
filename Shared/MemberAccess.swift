import CryptoKit
import Foundation
import Security

enum MemberError: LocalizedError {
    case address, failed, denied, invalidInvite, expired, unreachable, cancelled, keychain
    var errorDescription: String? {
        switch self {
        case .address: return "请输入完整的服务域名，例如 voice.example.org。请勿填写路径或端口。"
        case .failed: return "登录验证失败，请检查服务地址后重试。"
        case .denied: return "此飞书账号不在可用范围内，或未同意授权。"
        case .invalidInvite: return "邀请已过期、已使用或不正确，请向机主申请新邀请。"
        case .expired: return "登录已过期或被撤销，请重新连接。"
        case .unreachable: return "无法连接服务，请检查网络、域名和服务器配置。"
        case .cancelled: return "已取消登录。"
        case .keychain: return "无法更新本机钥匙串，请解锁后重试。"
        }
    }
}

enum LoginMethod: String, Codable {
    case feishu = "飞书"
    case invite = "好友邀请"
}

private func isID(_ value: String) -> Bool {
    value.utf8.count == 64 && value.allSatisfy { "0123456789abcdef".contains($0) }
}

struct MemberOrigin: Codable {
    let address: String

    init(_ input: String) throws {
        var host = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("https://") { host.removeFirst(8) }
        if host.hasSuffix("/") { host.removeLast() }
        let pattern = #"\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z"#
        guard host.utf8.count <= 253, host.range(of: pattern, options: .regularExpression) != nil else {
            throw MemberError.address
        }
        address = "https://" + host
    }

    var host: String { String(address.dropFirst(8)) }
}

/// A managed build stays locked even if its bundled hostname is malformed.
struct EnterprisePolicy {
    let required: Bool
    let site: MemberOrigin?

    init(host: Any?) {
        required = host != nil
        if let host = host as? String, let parsed = try? MemberOrigin(host), parsed.host == host {
            site = parsed
        } else {
            site = nil
        }
    }

    var keychainAccount: String {
        required ? "enterprise:" + (site?.host ?? "invalid") : "active-v1"
    }

    func allows(_ origin: MemberOrigin, _ method: LoginMethod) -> Bool {
        !required || (method == .feishu && site?.address == origin.address)
    }
}

struct LoginProof {
    let verifier: String
    let challenge: String

    init() throws {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw MemberError.failed }
        verifier = bytes.map { String(format: "%02x", $0) }.joined()
        challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func authorize(_ site: MemberOrigin, appID: String, state: String) throws -> URL {
        guard isID(state), appID.range(of: #"\Acli_[a-zA-Z0-9]+\z"#, options: .regularExpression) != nil else {
            throw MemberError.failed
        }
        var url = URLComponents(string: "https://accounts.feishu.cn/open-apis/authen/v1/authorize")!
        url.queryItems = [
            .init(name:"client_id", value:appID), .init(name:"response_type", value:"code"),
            .init(name:"redirect_uri", value:site.address+"/v1/auth/feishu/callback"),
            .init(name:"state", value:state), .init(name:"code_challenge", value:challenge),
            .init(name:"code_challenge_method", value:"S256")
        ]
        guard let link = url.url else { throw MemberError.failed }
        return link
    }

    func ticket(_ url: URL, state: String) throws -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "org.hushtype.login", parts.host == "return", parts.path.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let items = parts.queryItems, items.count == 2,
              items.contains(URLQueryItem(name:"state", value:state)) else { throw MemberError.failed }
        if items.contains(URLQueryItem(name:"error", value:"denied")) { throw MemberError.denied }
        guard let value = items.first(where: { $0.name == "ticket" })?.value, isID(value) else {
            throw MemberError.failed
        }
        return value
    }
}

struct MemberProfile: Codable {
    let origin: MemberOrigin
    let method: LoginMethod
    let account: String
    let token: String
    let expires: Date

    init(origin: MemberOrigin, method: LoginMethod, account: String, token: String, lifetime: Int) throws {
        guard isID(account), isID(token), lifetime > 0, lifetime <= (method == .feishu ? 28800 : 2592000)
        else { throw MemberError.failed }
        self.origin = origin
        self.method = method
        self.account = account
        self.token = token
        expires = Date().addingTimeInterval(Double(lifetime))
    }

    var valid: Bool {
        expires > Date() && isID(account) && isID(token) && (try? MemberOrigin(origin.address))?.address == origin.address
    }

    var scope: String {
        SHA256.hash(data: Data((origin.address + "/" + account).utf8)).map { String(format:"%02x", $0) }.joined()
    }

    var voiceRequest: URLRequest {
        var request = URLRequest(url:URL(string:"wss://\(origin.host)/v1/dictate")!)
        request.setValue("Bearer "+token, forHTTPHeaderField:"Authorization")
        return request
    }
}

/// Only the user-selected origin may receive this membership. OAuth navigation happens
/// in the system browser, never in this authenticated session.
final class MemberTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let site: MemberOrigin
    init(_ site: MemberOrigin) { self.site = site }

    func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.waitsForConnectivity = false
        c.tlsMinimumSupportedProtocolVersion = .TLSv13
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 360
        return URLSession(configuration:c, delegate:self, delegateQueue:nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, space.host == site.host else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private func fetch(_ route: String, body: [String:String]? = nil, token: String? = nil) async throws -> Data {
        var request = URLRequest(url: URL(string:site.address+"/v1/"+route)!)
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField:"Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        if let token { request.setValue("Bearer "+token, forHTTPHeaderField:"Authorization") }
        let client = session()
        defer { client.invalidateAndCancel() }
        let (data, response) = try await client.data(for:request)
        guard let http = response as? HTTPURLResponse, response.url == request.url else { throw MemberError.failed }
        switch http.statusCode {
        case 200: return data
        case 403: throw MemberError.denied
        case 401 where route == "auth/invite": throw MemberError.invalidInvite
        case 401: throw MemberError.expired
        case 404: throw MemberError.failed
        default: throw MemberError.unreachable
        }
    }

    func login(_ method: LoginMethod, invitation: String,
               openBrowser: @MainActor (URL) async throws -> URL) async throws -> MemberProfile {
        struct Start: Decodable { let app_id, state: String }
        struct Result: Decodable { let token, account: String; let expires_in: Int }
        let data: Data
        switch method {
        case .feishu:
            let proof = try LoginProof()
            let reply = try await fetch("auth/feishu/start", body:["challenge":proof.challenge])
            let begin = try JSONDecoder().decode(Start.self, from: reply)
            let url = try proof.authorize(site, appID:begin.app_id, state:begin.state)
            try Task.checkCancellation()
            let ticket = try proof.ticket(try await openBrowser(url), state:begin.state)
            try Task.checkCancellation()
            data = try await fetch("auth/feishu/complete", body:["ticket":ticket, "verifier":proof.verifier])
        case .invite:
            let code = invitation.trimmingCharacters(in:.whitespacesAndNewlines)
            guard isID(code) else { throw MemberError.invalidInvite }
            data = try await fetch("auth/invite", body:["code":code])
        }
        let auth = try JSONDecoder().decode(Result.self, from:data)
        return try MemberProfile(origin:site, method:method, account:auth.account, token:auth.token, lifetime:auth.expires_in)
    }

    func status(token: String) async throws -> Bool {
        struct Status: Decodable { let ready: Bool }
        return try await JSONDecoder().decode(Status.self, from:fetch("status", token:token)).ready
    }

    func logout(token: String) async throws {
        _ = try await fetch("auth/logout", body:[:], token:token)
    }
}
