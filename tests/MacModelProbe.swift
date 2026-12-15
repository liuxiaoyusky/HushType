import Foundation

@main struct ModelProbe {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = Data("abc".utf8)
        let file = VoiceModel.File(name: "model", size: 3,
            hash: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let target = dir.appendingPathComponent("model")
        let part = dir.appendingPathComponent("model.part")
        do {
            try await VoiceModel.install(file, in: dir, chunk: 2, fetch: { _, range in
                if range.lowerBound > 0 { throw URLError(.timedOut) }
                return data[range]
            }) { _ in }
            fatalError("Expected interruption")
        } catch URLError.timedOut {}
        precondition(!FileManager.default.fileExists(atPath: target.path))
        let saved = try Data(contentsOf: part)
        precondition(saved == data.prefix(2))
        try await VoiceModel.install(file, in: dir, chunk: 2, fetch: { _, range in
            precondition(range == 2..<3)
            return data[range]
        }) { _ in }
        try await VoiceModel.install(file, in: dir, fetch: { _, _ in fatalError("Already installed") }) { _ in }
        try Data("bad".utf8).write(to: target)
        do {
            try await VoiceModel.install(file, in: dir, fetch: { _, _ in Data("bad".utf8) }) { _ in }
            fatalError("Corrupt data accepted")
        } catch URLError.cannotDecodeContentData {}
        precondition(!FileManager.default.fileExists(atPath: part.path))
        try await VoiceModel.install(file, in: dir, fetch: { _, _ in data }) { _ in }
        let actual = try Data(contentsOf: target)
        precondition(actual == data)
        print("Passed: interrupted download, resume, verified reuse, checksum rejection and repair")
        if CommandLine.arguments.contains("--online") {
            for asset in VoiceModel.files {
                try await VoiceModel.install(asset, in:dir) { count in
                    if count == asset.size { print("Downloaded", asset.name, count) }
                }
            }
            print("Verified model and vocabulary")
        }
    }
}
