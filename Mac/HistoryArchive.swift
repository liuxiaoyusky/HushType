import CryptoKit
import Foundation
import Security

actor HistoryArchive {
    struct Entry: Codable, Identifiable, Equatable {
        let id: UUID
        let date: Date
        let text: String
    }

    private let folder: URL
    private let key: () throws -> SymmetricKey
    private let dictionaryContext: Data

    init(scope: String? = nil,
         folder: URL = URL.applicationSupportDirectory.appendingPathComponent((Bundle.main.bundleIdentifier ?? "org.example.hushtype.mac") + "/History"),
         key: (() throws -> SymmetricKey)? = nil) {
        self.folder = scope.map { folder.appendingPathComponent("Members").appendingPathComponent($0) } ?? folder
        self.dictionaryContext = Data(("dictionary-v1/" + (scope ?? "local-v1")).utf8)
        self.key = key ?? { try HistoryArchive.localKey(account:scope ?? "local-v1") }
    }

    private static func localKey(account: String) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "org.example.hushtype.mac") + ".history",
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
        var read = query
        read[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &item)
        if status == errSecSuccess, let bytes = item as? Data, bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard status == errSecItemNotFound else { throw CocoaError(.fileReadNoPermission) }
        let fresh = SymmetricKey(size: .bits256)
        var add = query
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecValueData as String] = fresh.withUnsafeBytes { Data($0) }
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else {
            throw CocoaError(.fileWriteNoPermission)
        }
        return fresh
    }

    private func file(_ id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString).appendingPathExtension("hush")
    }

    func entry(_ id: UUID) throws -> Entry? {
        let url = file(id)
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        return decode(url, key:try key())
    }

    private func decode(_ url: URL, key: SymmetricKey) -> Entry? {
        let name = url.deletingPathExtension().lastPathComponent
        guard let data = try? Data(contentsOf:url),
              let box = try? AES.GCM.SealedBox(combined:data),
              let clear = try? AES.GCM.open(box, using:key, authenticating:Data(name.utf8)),
              let entry = try? JSONDecoder().decode(Entry.self, from:clear),
              entry.id.uuidString == name else { return nil }
        return entry
    }

    @discardableResult
    func add(_ text: String, at date: Date = Date()) throws -> Entry {
        let entry = Entry(id: UUID(), date: date, text: text)
        try write(JSONEncoder().encode(entry), to: file(entry.id), context: Data(entry.id.uuidString.utf8))
        return entry
    }

    private var dictionaryFile: URL { folder.appendingPathComponent("dictionary.enc") }

    func dictionaryData() throws -> Data? {
        guard FileManager.default.fileExists(atPath: dictionaryFile.path) else { return nil }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: dictionaryFile))
        return try AES.GCM.open(box, using: key(), authenticating: dictionaryContext)
    }

    func writeDictionaryData(_ data: Data) throws {
        try write(data, to: dictionaryFile, context: dictionaryContext)
    }

    private func write(_ data: Data, to url: URL, context: Data) throws {
        let box = try AES.GCM.seal(data, using: key(), authenticating: context)
        guard let bytes = box.combined else { throw CocoaError(.fileWriteUnknown) }
        var directory = folder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        try bytes.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func read() throws -> (entries: [Entry], unreadable: Int) {
        guard FileManager.default.fileExists(atPath: folder.path) else { return ([], 0) }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "hush" }
        guard !files.isEmpty else { return ([], 0) }
        let secret = try key()
        var entries: [Entry] = []
        for url in files {
            try Task.checkCancellation()
            if let entry = decode(url, key:secret) { entries.append(entry) }
        }
        return (entries.sorted { $0.date > $1.date }, files.count - entries.count)
    }

    func remove(_ ids: [UUID]) throws {
        for id in ids { try FileManager.default.removeItem(at: file(id)) }
    }
}
