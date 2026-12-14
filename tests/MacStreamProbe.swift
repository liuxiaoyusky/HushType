import Foundation

// This binary is built without any production credentials, microphone or network configuration.
enum HushError: Error { case unavailable }
@MainActor enum Pairing {
    static func connection() -> (URLSession, URLRequest)? {
        guard let port = UInt16(CommandLine.arguments.last ?? "") else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        return (URLSession(configuration:config), URLRequest(url:URL(string:"ws://127.0.0.1:\(port)/")!))
    }
    static func rejected(_ request: URLRequest) { fatalError("Unexpected authentication") }
}
@MainActor final class LocalSpeech {
    static let shared = LocalSpeech()
    func cancel() { fatalError() }
    func prepare() { fatalError() }
    func transcribe(_ data: Data) async throws -> String { fatalError() }
}

@main
struct MacStreamProbe {
    @MainActor static func main() async throws {
        var previews: [String] = []
        let session = DictationSession(allowLocal:false, onPreview:{ previews.append($0) }, onStatus:{ _ in })
        session.start()
        session.append(Data(repeating:1, count:3200))
        for _ in 0..<80 where previews.isEmpty { try await Task.sleep(for:.milliseconds(50)) }
        precondition(previews == ["draft"])
        let result = try await session.finish()
        precondition(result == "Final." && previews == ["draft"])
        let legacy = DictationSession(allowLocal:false) { _ in }
        legacy.start()
        legacy.append(Data(repeating:1, count:3200))
        let plain = try await legacy.finish()
        precondition(plain == "Final.")
        print("Passed: preview while recording, late drafts ignored, final-only compatibility")
    }
}
