import AuthenticationServices
import Foundation
import Security

@MainActor
enum MemberAccount {
    static let changed = Notification.Name("HushTypeMemberChanged")
    static let enterprise = EnterprisePolicy(host:Bundle.main.object(forInfoDictionaryKey:"HushEnterpriseHost"))
    private static let flag = "memberAccessSelected"
    private static let query: [String:Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "org.example.hushtype") + ".membership",
        kSecAttrAccount as String: enterprise.keychainAccount,
        kSecAttrSynchronizable as String: false
    ]
    private static var cached: MemberProfile?
    private static var expiry: Task<Void, Never>?

    // Keep this choice even after logout or expiry. Losing Keychain access must
    // never silently send a colleague's next utterance to a personal server.
    static var selected: Bool { enterprise.required || UserDefaults.standard.bool(forKey: flag) }

    static var current: MemberProfile? {
        guard selected else { return nil }
        if let cached { return cached.valid ? cached : nil }
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let profile = try? JSONDecoder().decode(MemberProfile.self, from:data),
              profile.valid, enterprise.allows(profile.origin, profile.method) else { return nil }
        remember(profile)
        return profile
    }

    private static func remember(_ profile: MemberProfile) {
        cached = profile
        expiry?.cancel()
        expiry = Task {
            do { try await Task.sleep(for:.seconds(max(0, profile.expires.timeIntervalSinceNow))) }
            catch { return }
            guard cached?.token == profile.token else { return }
            cached = nil
            NotificationCenter.default.post(name:changed, object:nil)
        }
    }

    static func signIn(_ profile: MemberProfile) throws {
        guard profile.valid, enterprise.allows(profile.origin, profile.method), current == nil else { throw MemberError.failed }
        let data = try JSONEncoder().encode(profile)
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = data
        var result = SecItemAdd(item as CFDictionary, nil)
        if result == errSecDuplicateItem {
            result = SecItemUpdate(query as CFDictionary, [kSecValueData as String:data] as CFDictionary)
        }
        guard result == errSecSuccess else { throw MemberError.keychain }
        if !enterprise.required { UserDefaults.standard.set(true, forKey:flag) }
        remember(profile)
        NotificationCenter.default.post(name:changed, object:nil)
    }

    static func clear(usePersonal: Bool = false) throws {
        guard !enterprise.required || !usePersonal else { throw MemberError.denied }
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw MemberError.keychain }
        expiry?.cancel()
        cached = nil
        if !enterprise.required { UserDefaults.standard.set(!usePersonal, forKey:flag) }
        NotificationCenter.default.post(name:changed, object:nil)
    }
}

@MainActor
final class LoginBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var browser: ASWebAuthenticationSession?
    private var window: ASPresentationAnchor?

    func open(_ url: URL) async throws -> URL {
        #if os(macOS)
        window = NSApp.keyWindow
        #else
        window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow
        #endif
        guard window != nil, browser == nil else { throw MemberError.failed }
        defer { browser = nil; window = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url:url, callbackURLScheme:"org.hushtype.login") { url, _ in
                if let url { continuation.resume(returning:url) }
                else { continuation.resume(throwing:MemberError.cancelled) }
            }
            browser = session
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true
            if !session.start() { continuation.resume(throwing:MemberError.failed) }
        }
    }

    func cancel() { browser?.cancel() }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }
}
