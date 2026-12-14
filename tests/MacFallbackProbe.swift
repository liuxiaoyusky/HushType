import Foundation
import AVFAudio

// The test can use a stalled loopback socket only. No real pairing or outbound traffic.
@MainActor enum Pairing {
    static var token: String? = nil
    static func connection() -> (URLSession, URLRequest)? {
        guard let token else { return nil }
        return (PinnedTransport.shared.makeSession(), PinnedTransport.request("dictate", token:token))
    }
    static func rejected(_ request: URLRequest) { fatalError("unexpected credential use") }
}
enum HushError: Error { case unavailable, offline, audio }
enum PinnedTransport {
    static let shared = PinnedTransport.off
    case off
    func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config)
    }
    static func request(_ route: String, token: String?) -> URLRequest {
        guard let port = UInt16(token ?? "") else { fatalError("invalid test port") }
        return URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/")!)
    }
}

@main struct MacFallbackProbe {
    @MainActor static func main() async {
        do { try await run() }
        catch {
            print("Local probe failed:", error)
            LocalSpeech.shared.cancel()
            exit(1)
        }
    }

    // Simulate the hardware tap with mono/stereo float buffers. No AVAudioEngine
    // is started and no microphone permission is needed.
    static func resample(_ pcm: Data, rate: Double, channels: AVAudioChannelCount) throws -> Data {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels) else {
            throw HushError.audio
        }
        let convert = try PCMRecorder.frameConverter(from: format)
        let words = pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        let total = Int(Double(words.count) * rate / 16000)
        var result = Data()
        for start in stride(from: 0, to: total, by: 2048) {
            let size = min(2048, total - start)
            guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048),
                  let raw = input.floatChannelData else { throw HushError.audio }
            input.frameLength = AVAudioFrameCount(size)
            for i in 0..<size {
                let value = Float(words[Int(Double(start+i)*16000/rate)]) / 32768
                for ch in 0..<Int(channels) { raw[ch][i] = value }
            }
            if let bytes = convert(input) { result.append(bytes) }
        }
        guard abs(result.count - pcm.count) <= 128 else { throw HushError.audio }
        return result
    }

    @MainActor static func run() async throws {
        defer { LocalSpeech.shared.cancel() }
        for (sample, expected) in [("zh", "四点半"), ("mix", "project"), ("en", "Thursday"), ("yue", "聽日")] {
            var statuses: [String] = []
            let session = DictationSession(allowLocal: true) { statuses.append($0) }
            let start = ContinuousClock.now
            session.start()
            let pcm = try Data(contentsOf: URL(fileURLWithPath: ".build/samples/\(sample).pcm"))
            let rate: Double = (sample == "zh" || sample == "en") ? 48000 : 44100
            let channels: AVAudioChannelCount = (sample == "zh" || sample == "yue") ? 1 : 2
            let audio = try resample(pcm, rate: rate, channels: channels)
            for p in stride(from: 0, to: audio.count, by: 3200) {
                session.append(audio.subdata(in: p..<min(p + 3200, audio.count)))
                await Task.yield()
            }
            let result = try await session.finish()
            guard statuses.contains("本机处理 · 私有服务不可用"), result.contains(expected) else {
                print("Failed", sample, "fallback", statuses.contains("本机处理 · 私有服务不可用"))
                throw HushError.offline
            }
            print("Local", sample, Int(rate), "Hz", channels, "channel(s) passed", ContinuousClock.now - start)
        }
        if let port = ProcessInfo.processInfo.environment["HUSH_STALLED_LOOPBACK_PORT"] {
            Pairing.token = port
            let start = ContinuousClock.now
            var delay: Duration?
            let offline = DictationSession(allowLocal: true) {
                if $0 == "本机处理 · 私有服务不可用" { delay = ContinuousClock.now - start }
            }
            offline.start()
            offline.append(Data(repeating: 0, count: 32000))
            let silent = try await offline.finish()
            guard silent.isEmpty, let delay, delay >= .seconds(2), delay < .seconds(5) else {
                throw HushError.unavailable
            }
            print("Stalled handshake switched to Mac in", delay)
            Pairing.token = nil
        }
        let cancelled = DictationSession(allowLocal: true) { _ in }
        cancelled.start()
        cancelled.append(Data(repeating: 0, count: 3200))
        cancelled.cancel()
        do {
            _ = try await cancelled.finish()
            throw HushError.offline
        } catch is CancellationError {
            print("Cancellation passed")
        }
    }
}
