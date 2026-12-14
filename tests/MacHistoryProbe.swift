import Foundation
import CryptoKit

@main
struct MacHistoryProbe {
    static func main() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let key = SymmetricKey(size: .bits256)
        let a = HistoryArchive(scope: "alice", folder: temp, key: { key })
        let b = HistoryArchive(scope: "bob", folder: temp, key: { key })
        let list = "1. 整理合同。\n2. Check the budget.\n3. 聽日覆阿明。"
        let test = try await a.add(list)
        let fromA = try await a.entry(test.id)
        let fromB = try await b.entry(test.id)
        let listB = try await b.read()
        precondition(fromA == test && fromA?.text == list && fromB == nil && listB.entries.isEmpty)
        try await a.remove([test.id])
        let removed = try await a.entry(test.id)
        precondition(removed == nil)
        print("Passed: different member folders, no replay of deleted sentences")
        let history = HistoryArchive(folder: temp, key: { key })
        let first = try await history.add("明天下午四点半见。", at: Date(timeIntervalSince1970: 100))
        let second = try await history.add("聽日先覆 Alice，唔好改時間。")
        let reopened = HistoryArchive(folder: temp, key: { key })
        let records = try await reopened.read().entries
        precondition(records == [second, first])
        let files = try FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "hush" }
        precondition(files.count == 2)
        for file in files {
            let data = try Data(contentsOf: file)
            for record in records {
                precondition(data.range(of: Data(record.text.utf8)) == nil)
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            precondition((attrs[.posixPermissions] as? Int) == 0o600)
        }
        print("Passed: encrypted records survive restart and have no expiry")
        let other = HistoryArchive(folder: temp, key: { SymmetricKey(size: .bits256) })
        let locked = try await other.read()
        precondition(locked.entries.isEmpty && locked.unreadable == 2)
        let unrelated = temp.appendingPathComponent("unrelated.txt")
        try Data([42]).write(to: unrelated)
        try await reopened.remove([first.id])
        let left = try await history.read().entries
        precondition(left == [second])
        let item = files.first { FileManager.default.fileExists(atPath: $0.path) }!
        var tampered = try Data(contentsOf: item)
        tampered[0] ^= 1
        try tampered.write(to: item)
        let intact = try await history.add("The other records should be readable.")
        let partial = try await history.read()
        precondition(partial.entries == [intact] && partial.unreadable == 1)
        try await history.remove([second.id, intact.id])
        let empty = try await history.read().entries
        precondition(empty.isEmpty && FileManager.default.fileExists(atPath: unrelated.path))
        let unavailable = HistoryArchive(folder: temp, key: { throw CocoaError(.fileReadNoPermission) })
        do {
            _ = try await unavailable.add("must never be written without encryption")
            fatalError("Plaintext fallback")
        } catch {}
        let finalFiles = try FileManager.default.contentsOfDirectory(atPath: temp.path)
        precondition(finalFiles.sorted() == ["Members","unrelated.txt"])
        print("Passed: wrong key and tampering rejected, scoped deletion, no plaintext fallback")
    }
}
