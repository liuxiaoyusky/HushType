import CryptoKit
import Foundation

@main
struct MacDictionaryProbe {
    static func main() async throws {
        var words = PersonalDictionary()
        try words.set("HushType", heard: "hush type")
        try words.set("Mac")
        try words.set("星河", heard: "行合")
        try words.set("星河研究院", heard: "行合研究院")
        try words.set("Gemini", heard: "杰面奶")
        try words.set("Nova", heard: "Gemini")
        try words.set("C++", heard: "C plus plus")
        precondition(words.applying(to: "用HUSH TYPE和mac。") == "用 HushType 和 Mac。")
        precondition(words.applying(to: "我哋去行合研究院。") == "我哋去星河研究院。")
        precondition(words.applying(to: "先试杰面奶，再试 Gemini。") == "先试 Gemini，再试 Nova。")
        precondition(words.applying(to: "1. 打开 mac\n2. c plus plus") == "1. 打开 Mac\n2. C++")
        let protected = "macOS mac_2 mac2 iMac mac@example.org https://a.test/mac www.example.com/mac mac.dev example.org/mac \u{60}mac\u{60}。"
        precondition(words.applying(to: protected) == protected)
        precondition(words.applying(to: "明天三点先不要重置两个账号。") == "明天三点先不要重置两个账号。")
        let original = words
        for (target, source) in [(" ", "word"), ("Other", " HUSH TYPE "), ("X", "12"), ("a\nb", "word"),
                                 ("a\u{2028}b", "word"), ("Label", "x\u{2029}y"),
                                 ("晓月", ""), ("晓月", "晓月")] {
            do { try words.set(target, heard: source); fatalError("Invalid entry accepted") }
            catch { precondition(words == original) }
        }
        let entry = words.entries.first { $0.preferred == "Mac" }!
        try words.set("macOS", heard: "苹果系统", replacing: entry.id)
        precondition(words.applying(to: "mac 和苹果系统") == "mac 和 macOS")
        words.remove(id: words.entries.first { $0.preferred == "macOS" }!.id)
        precondition(words.applying(to: "苹果系统") == "苹果系统")
        print("Passed: wording, casing, boundaries, single pass, editing and removal")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let secret = SymmetricKey(size: .bits256)
        func archive(_ scope: String?) -> HistoryArchive {
            HistoryArchive(scope: scope, folder: root, key: { secret })
        }
        let first = archive("alpha")
        let other = archive("beta")
        let prior = try await first.add("杰面奶")
        try await first.saveDictionary(words)
        let stored = try await archive("alpha").dictionary()
        let b = try await other.dictionary()
        let a = try await archive(nil).dictionary()
        precondition(stored == words && b.entries.isEmpty && a.entries.isEmpty)
        let history = try await first.read()
        precondition(history.entries == [prior] && history.unreadable == 0)
        try await first.remove([prior.id])
        let stillStored = try await first.dictionary()
        precondition(stillStored == words)
        let folder = root.appendingPathComponent("Members/alpha")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys:nil)
        precondition(files.count == 1)
        let bytes = try Data(contentsOf:files[0])
        precondition(bytes.range(of:Data("Gemini".utf8)) == nil)
        let mode = try FileManager.default.attributesOfItem(atPath:files[0].path)[.posixPermissions] as? Int
        precondition(mode == 0o600)
        let wrong = HistoryArchive(scope:"alpha", folder:root, key:{ SymmetricKey(size:.bits256) })
        do { _ = try await wrong.dictionary(); fatalError("Accepted wrong key") } catch {}
        try await other.saveDictionary(words)
        let beta = root.appendingPathComponent("Members/beta").appendingPathComponent(files[0].lastPathComponent)
        try bytes.write(to:beta)
        do { _ = try await other.dictionary(); fatalError("Moved file crossed scopes") } catch {}
        var tampered = bytes
        tampered[0] ^= 1
        try tampered.write(to:files[0])
        do { _ = try await first.dictionary(); fatalError("Tampered dictionary accepted") } catch {}
        let fallback = await first.applyingDictionary(to:"杰面奶")
        precondition(fallback == "杰面奶")
        let after = try Data(contentsOf:files[0])
        precondition(after == tampered)
        print("Passed: encrypted persistence, scope binding, history isolation and corrupt-file fallback")
    }
}
