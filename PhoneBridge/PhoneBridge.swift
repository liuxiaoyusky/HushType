import CryptoKit
import Foundation
import Security

// These timers live only in the keyboard process. They never extend a bridge lease.
struct KeyboardHandoff: Equatable {
    enum Action { case waiting, open, manual }
    private enum State: Equatable { case pending(TimeInterval), inPlace(TimeInterval), opening(TimeInterval), manual }
    private var state: State

    init(now: TimeInterval, inPlace: Bool = false) {
        state = inPlace ? .inPlace(now) : .pending(now)
    }

    mutating func next(at now: TimeInterval, returned: Bool, retry: Bool = false) -> Action {
        if !retry {
            switch state {
            case .pending(let start):
                // Give the practice field's foreground host one poll. Never launch
                // from an old tap if iOS suspended or replaced the keyboard.
                guard !returned, now - start < 1 else { state = .manual; return .manual }
                if now - start < 0.24 { return .waiting }
            case .inPlace(let start):
                // A solid mic promises not to take the user out of the chat.
                if !returned, now - start < PhoneBridge.inPlaceWindow { return .waiting }
                state = .manual
                return .manual
            case .opening(let start):
                if now - start < 1.2 { return .waiting }
                state = .manual
                return .manual
            case .manual: return .manual
            }
        }
        state = .opening(now)
        return .open
    }

    mutating func refused() { state = .manual }
}

struct KeyboardReturn {
    private let deadline: TimeInterval
    private var quietUntil: TimeInterval

    init(now: TimeInterval) {
        deadline = now + 0.6
        quietUntil = now + 0.1
    }

    func isPending(at now: TimeInterval) -> Bool { now < quietUntil && now < deadline }

    mutating func changed(at now: TimeInterval) {
        if isPending(at: now) { quietUntil = now + 0.1 }
    }
}

private protocol ExpiringBridgeItem: Codable, Equatable {
    var expires: Date { get }
}

struct PhoneBridge {
    static let activationWindow: TimeInterval = 25
    static let inPlaceWindow: TimeInterval = 1
    static let recordingWindow: TimeInterval = 90
    static let processingWindow: TimeInterval = 40
    static let deliveryWindow: TimeInterval = 12

    // An opaque, single-request wakeup. The authoritative state stays in Keychain.
    static func wakeName(_ id: UUID) -> String {
        "org.hushtype.wake." + Data(SHA256.hash(data: Data(id.uuidString.utf8))).base64EncodedString()
    }

    enum Failure: String, Codable {
        case unavailable, microphone, interrupted, noSpeech, expired

        var message: String {
            switch self {
            case .unavailable: "暂时无法连接，请打开轻声检查网络和登录状态。"
            case .microphone: "无法使用麦克风，请在「设置」中检查权限。"
            case .interrupted: "听写已中断，请重新开始。"
            case .noSpeech: "没有听清，请再试一次。"
            case .expired: "这次听写已超时，请重新开始。"
            }
        }
    }

    enum Phase: String, Codable {
        case requested, starting, awaitingReturn, returned, recording, stopRequested, processing, completed, failed
    }

    struct Envelope: Codable, Equatable {
        let senderKey: Data
        let ciphertext: Data
    }

    private enum Payload: String {
        case result = "HushType iOS dictation"
        case preview = "HushType iOS preview"
        case context = "HushType iOS preceding draft"
    }

    struct Exchange: ExpiringBridgeItem {
        let id: UUID
        let recipientKey: Data
        var standbyID: UUID?
        var phase: Phase
        var expires: Date
        var failure: Failure?
        var envelope: Envelope?
        var preview: Envelope?
        var contextKey: Data?
        var context: Envelope?

        func previewText(recipient: Curve25519.KeyAgreement.PrivateKey) throws -> String? {
            guard phase == .recording || phase == .processing, expires > Date(), let preview else { return nil }
            return try PhoneBridge.open(preview, id: id, recipient: recipient, purpose: .preview)
        }
    }

    // An idle lease holds no result, identity, recording or private key.
    struct Standby: ExpiringBridgeItem {
        let id: UUID
        let expires: Date

        init(seconds: TimeInterval) {
            id = UUID()
            expires = Date().addingTimeInterval(seconds)
        }

        func countdown(at now: Date = Date()) -> String {
            let seconds = max(0, Int(ceil(expires.timeIntervalSince(now))))
            return String(format: "%d:%02d", seconds / 60, seconds % 60)
        }

        func accepts(_ tap: Exchange, now: Date = Date()) -> Bool {
            let remaining = tap.expires.timeIntervalSince(now)
            return tap.phase == .requested && tap.standbyID == id && now < expires &&
                remaining > 0 && remaining <= PhoneBridge.inPlaceWindow
        }
    }

    enum BridgeError: Error {
        case unavailable, busy, invalidResult
    }

    private let query: [String:Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrAccessGroup as String: Bundle.main.object(forInfoDictionaryKey: "HushKeychainGroup") as? String ?? "",
        kSecAttrService as String: "org.example.hushtype.live",
        kSecAttrAccount as String: "utterance",
        kSecAttrSynchronizable as String: false
    ]

    init() throws {
        _ = try current()
    }

    func standby() throws -> Standby? {
        try withRecord(account: "keyboard-standby") { (value: inout Standby?) in value }
    }

    func publish(_ mode: Standby) throws {
        try withRecord(account: "keyboard-standby") { (value: inout Standby?) in value = mode }
    }

    func dismiss(_ id: UUID) throws {
        try withRecord(account: "keyboard-standby") { (value: inout Standby?) in
            if value?.id == id { value = nil }
        }
    }

    func request(id: UUID, recipientKey: Curve25519.KeyAgreement.PublicKey, standbyID: UUID? = nil) throws {
        try withExchange { current in
            guard current == nil else { throw BridgeError.busy }
            let lifetime = standbyID == nil ? Self.activationWindow : Self.inPlaceWindow
            current = Exchange(
                id: id, recipientKey: recipientKey.rawRepresentation, standbyID: standbyID,
                phase: .requested, expires: Date().addingTimeInterval(lifetime)
            )
        }
    }

    func current() throws -> Exchange? {
        try withExchange { $0 }
    }

    // A newly launched host has no recorder for a previous in-flight request.
    // Preserve new keyboard requests and results still waiting to be picked up.
    func discardInterruptedJob() throws {
        try withExchange { current in
            switch current?.phase {
            case .starting, .awaitingReturn, .returned, .recording, .stopRequested, .processing:
                current = nil
            default: break
            }
        }
    }

    @discardableResult
    func transition(_ id: UUID, from: Phase, to: Phase, lifetime: TimeInterval) throws -> Bool {
        try withExchange { current in
            guard var exchange = current, exchange.id == id, exchange.phase == from else { return false }
            exchange.preview = nil
            exchange.contextKey = nil
            exchange.context = nil
            exchange.phase = to
            exchange.expires = Date().addingTimeInterval(lifetime)
            current = exchange
            return true
        }
    }

    func fail(_ id: UUID, _ failure: Failure) throws {
        try withExchange { current in
            guard var exchange = current, exchange.id == id, exchange.phase != .completed else { return }
            exchange.phase = .failed
            exchange.preview = nil
            exchange.contextKey = nil
            exchange.context = nil
            exchange.failure = failure
            exchange.expires = Date().addingTimeInterval(Self.deliveryWindow)
            current = exchange
        }
    }

    func discard(_ id: UUID) throws {
        try withExchange { current in
            if current?.id == id { current = nil }
        }
    }

    static func draftSuffix(_ before: String?) -> String? {
        guard let line = before?.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last else { return nil }
        let sensitive = #"密码|密碼|验证码|驗證碼|口令|密钥|金鑰|秘钥|私钥|pass(word|code)|bearer|secret|token|api[-_ ]?key|sk-|otp|://|[0-9]{4,}|[a-z0-9_-]{24,}"#
        guard line.range(of: sensitive, options: [.caseInsensitive, .regularExpression]) == nil else { return nil }
        let text = String(line.suffix(80)).trimmingCharacters(in: .whitespaces)
        return text.isEmpty || text.utf8.count > 320 ? nil : text
    }

    // The host's ephemeral private key never leaves memory. A recording can
    // proceed with no answer, including when iOS withholds the document.
    func requestContext(_ id: UUID, key: Curve25519.KeyAgreement.PublicKey) throws {
        try withExchange { current in
            guard var exchange = current, exchange.id == id, exchange.phase == .recording else { return }
            exchange.contextKey = key.rawRepresentation
            current = exchange
        }
    }

    func offerContext(_ id: UUID, text: String?) throws {
        try withExchange { current in
            guard var exchange = current, exchange.id == id, exchange.phase == .recording,
                  let key = exchange.contextKey else { return }
            exchange.contextKey = nil
            if let text = Self.draftSuffix(text) {
                exchange.context = try Self.seal(text, for: exchange, purpose: .context, recipientKey: key)
            }
            current = exchange
        }
    }

    func takeContext(_ id: UUID, recipient: Curve25519.KeyAgreement.PrivateKey) throws -> String? {
        let envelope = try withExchange { current -> Envelope? in
            guard var exchange = current, exchange.id == id, exchange.phase == .recording else { return nil }
            let value = exchange.context
            exchange.context = nil
            current = exchange
            return value
        }
        guard let envelope else { return nil }
        return try Self.open(envelope, id: id, recipient: recipient, purpose: .context)
    }

    func publishPreview(_ id: UUID, text: String, transcript: Bool = false) throws {
        try withExchange { current in
            guard var exchange = current, exchange.id == id,
                  exchange.phase == (transcript ? .processing : .recording) else { return }
            exchange.preview = try Self.seal(text, for: exchange, purpose: .preview)
            current = exchange
        }
    }

    func complete(_ id: UUID, text: String) throws -> Bool {
        try withExchange { current in
            guard var exchange = current, exchange.id == id, exchange.phase == .processing else {
                return false
            }
            exchange.envelope = try Self.seal(text, for: exchange, purpose: .result)
            exchange.preview = nil
            exchange.phase = .completed
            exchange.expires = Date().addingTimeInterval(Self.deliveryWindow)
            current = exchange
            return true
        }
    }

    func takeResult(_ id: UUID, recipient: Curve25519.KeyAgreement.PrivateKey) throws -> String? {
        let envelope = try withExchange { current -> Envelope? in
            guard let exchange = current, exchange.id == id, exchange.phase == .completed else { return nil }
            current = nil
            return exchange.envelope
        }
        guard let envelope else { return nil }
        return try Self.open(envelope, id: id, recipient: recipient, purpose: .result)
    }

    private static func seal(_ text: String, for exchange: Exchange, purpose: Payload, recipientKey: Data? = nil) throws -> Envelope {
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipientKey ?? exchange.recipientKey)
        let sender = Curve25519.KeyAgreement.PrivateKey()
        let key = try encryptionKey(own: sender, remote: recipient, id: exchange.id, purpose: purpose)
        let sealed = try AES.GCM.seal(Data(text.utf8), using: key)
        guard let ciphertext = sealed.combined else { throw BridgeError.invalidResult }
        return Envelope(senderKey: sender.publicKey.rawRepresentation, ciphertext: ciphertext)
    }

    private static func open(
        _ envelope: Envelope, id: UUID, recipient: Curve25519.KeyAgreement.PrivateKey, purpose: Payload
    ) throws -> String {
        let sender = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: envelope.senderKey)
        let key = try encryptionKey(own: recipient, remote: sender, id: id, purpose: purpose)
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.ciphertext), using: key)
        guard let text = String(data: data, encoding: .utf8) else { throw BridgeError.invalidResult }
        return text
    }

    private static func encryptionKey(
        own: Curve25519.KeyAgreement.PrivateKey,
        remote: Curve25519.KeyAgreement.PublicKey,
        id: UUID, purpose: Payload
    ) throws -> SymmetricKey {
        try own.sharedSecretFromKeyAgreement(with: remote).hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data(id.uuidString.utf8),
            sharedInfo: Data(purpose.rawValue.utf8), outputByteCount: 32
        )
    }

    private func withExchange<T>(_ update: (inout Exchange?) throws -> T) throws -> T {
        // A preview may race the keyboard's stop or cancel. Recheck the
        // request ID and phase against the winning revision before retrying.
        do { return try withRecord(account: "utterance", update) }
        catch BridgeError.busy { return try withRecord(account: "utterance", update) }
    }

    // Compare the revision in the same Keychain operation as the write or
    // deletion. The host and extension may both try to expire a transaction.
    private func withRecord<Item: ExpiringBridgeItem, T>(
        account: String, _ update: (inout Item?) throws -> T
    ) throws -> T {
        var query = self.query
        query[kSecAttrAccount as String] = account
        var read = query
        read[kSecReturnAttributes as String] = true
        read[kSecReturnData as String] = true
        var item: CFTypeRef?
        let found = SecItemCopyMatching(read as CFDictionary, &item)
        guard found == errSecSuccess || found == errSecItemNotFound else { throw BridgeError.unavailable }
        let row = item as? [String:Any]
        let data = row?[kSecValueData as String] as? Data
        let previous = data.flatMap { try? JSONDecoder().decode(Item.self, from: $0) }
        var current = previous.flatMap { $0.expires > Date() ? $0 : nil }
        let value = try update(&current)
        guard current != previous || (found == errSecSuccess && previous == nil) else { return value }
        var match = query
        if let revision = row?[kSecAttrGeneric as String] as? Data {
            match[kSecAttrGeneric as String] = revision
        } else if found == errSecSuccess { throw BridgeError.unavailable }
        let result: OSStatus
        if let current {
            var fields: [String:Any] = [
                kSecValueData as String: try JSONEncoder().encode(current),
                kSecAttrGeneric as String: Data(UUID().uuidString.utf8)
            ]
            if found == errSecItemNotFound {
                fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                result = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
            } else {
                result = SecItemUpdate(match as CFDictionary, fields as CFDictionary)
            }
        } else {
            result = SecItemDelete(match as CFDictionary)
        }
        guard result == errSecSuccess else { throw BridgeError.busy }
        return value
    }
}
