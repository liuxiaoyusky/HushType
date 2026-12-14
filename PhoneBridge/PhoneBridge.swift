import CryptoKit
import Foundation
import Security

struct PhoneBridge {
    static let activationWindow: TimeInterval = 25
    static let recordingWindow: TimeInterval = 90
    static let processingWindow: TimeInterval = 40
    static let deliveryWindow: TimeInterval = 12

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
        case requested, starting, awaitingReturn, recording, stopRequested, processing, completed, failed
    }

    struct Envelope: Codable, Equatable {
        let senderKey: Data
        let ciphertext: Data
    }

    struct Exchange: Codable, Equatable {
        let id: UUID
        let recipientKey: Data
        var phase: Phase
        var expires: Date
        var failure: Failure?
        var envelope: Envelope?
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

    func request(id: UUID, recipientKey: Curve25519.KeyAgreement.PublicKey) throws {
        try withExchange { current in
            guard current == nil else { throw BridgeError.busy }
            current = Exchange(
                id: id, recipientKey: recipientKey.rawRepresentation,
                phase: .requested, expires: Date().addingTimeInterval(Self.activationWindow)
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
            case .starting, .awaitingReturn, .recording, .stopRequested, .processing:
                current = nil
            default: break
            }
        }
    }

    @discardableResult
    func transition(_ id: UUID, from: Phase, to: Phase, lifetime: TimeInterval) throws -> Bool {
        try withExchange { current in
            guard var exchange = current, exchange.id == id, exchange.phase == from else { return false }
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

    func complete(_ id: UUID, text: String) throws -> Bool {
        try withExchange { current in
            guard var exchange = current, exchange.id == id, exchange.phase == .processing else {
                return false
            }
            let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: exchange.recipientKey)
            let sender = Curve25519.KeyAgreement.PrivateKey()
            let key = try Self.encryptionKey(own: sender, remote: recipient, id: id)
            let sealed = try AES.GCM.seal(Data(text.utf8), using: key)
            guard let ciphertext = sealed.combined else { throw BridgeError.invalidResult }
            exchange.envelope = Envelope(senderKey: sender.publicKey.rawRepresentation, ciphertext: ciphertext)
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
        let sender = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: envelope.senderKey)
        let key = try Self.encryptionKey(own: recipient, remote: sender, id: id)
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.ciphertext), using: key)
        guard let text = String(data: data, encoding: .utf8) else { throw BridgeError.invalidResult }
        return text
    }

    private static func encryptionKey(
        own: Curve25519.KeyAgreement.PrivateKey,
        remote: Curve25519.KeyAgreement.PublicKey,
        id: UUID
    ) throws -> SymmetricKey {
        try own.sharedSecretFromKeyAgreement(with: remote).hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data(id.uuidString.utf8),
            sharedInfo: Data("HushType iOS dictation".utf8), outputByteCount: 32
        )
    }

    // Compare the revision in the same Keychain operation as the write or
    // deletion. The host and extension may both try to expire a transaction.
    private func withExchange<T>(_ update: (inout Exchange?) throws -> T) throws -> T {
        var read = query
        read[kSecReturnAttributes as String] = true
        read[kSecReturnData as String] = true
        var item: CFTypeRef?
        let found = SecItemCopyMatching(read as CFDictionary, &item)
        guard found == errSecSuccess || found == errSecItemNotFound else { throw BridgeError.unavailable }
        let row = item as? [String:Any]
        let data = row?[kSecValueData as String] as? Data
        let previous = data.flatMap { try? JSONDecoder().decode(Exchange.self, from: $0) }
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
