import CryptoKit
import Foundation

enum VoiceModel {
    struct File {
        let name: String
        let size: Int
        let hash: String
    }

    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/HushType/SenseVoiceSmall")
    static let files = [
        File(name: "tokens.txt", size: 315894,
             hash: "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc"),
        File(name: "model.int8.onnx", size: 239233841,
             hash: "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51")
    ]

    static func verified(_ url: URL, file: File) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == file.hash
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 150
        return URLSession(configuration: config)
    }()

    static func download(_ file: File, _ range: Range<Int>) async throws -> Data {
        let base = "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/"
            + "resolve/2365baeacb507f821a0c8120fcee3d484dba7a07/"
        var request = URLRequest(url: URL(string: base + file.name)!)
        let interval = "\(range.lowerBound)-\(range.upperBound - 1)"
        request.setValue("bytes=" + interval, forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https",
              (http.statusCode == 206 && http.value(forHTTPHeaderField: "Content-Range") == "bytes \(interval)/\(file.size)")
                || (http.statusCode == 200 && range == 0..<file.size)
        else { throw URLError(.badServerResponse) }
        return data
    }

    static func install(_ file: File, in folder: URL, chunk: Int = 8 * 1024 * 1024,
                        fetch: (File, Range<Int>) async throws -> Data = download,
                        progress: (Int) async -> Void) async throws {
        let fs = FileManager.default
        try fs.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let final = folder.appendingPathComponent(file.name)
        if try verified(final, file: file) { await progress(file.size); return }
        let part = final.appendingPathExtension("part")
        if !fs.fileExists(atPath: part.path) {
            try Data().write(to: part, options: .withoutOverwriting)
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        var offset = Int(try handle.seekToEnd())
        if offset > file.size { try handle.truncate(atOffset: 0); offset = 0 }
        await progress(offset)
        while offset < file.size {
            try Task.checkCancellation()
            let range = offset..<min(offset + chunk, file.size)
            let data = try await fetch(file, range)
            guard data.count == range.count else { throw URLError(.badServerResponse) }
            try handle.write(contentsOf: data)
            offset += data.count
            await progress(offset)
        }
        try handle.close()
        guard try verified(part, file: file) else {
            try fs.removeItem(at: part)
            throw URLError(.cannotDecodeContentData)
        }
        if fs.fileExists(atPath: final.path) { _ = try fs.replaceItemAt(final, withItemAt: part) }
        else { try fs.moveItem(at: part, to: final) }
    }
}
