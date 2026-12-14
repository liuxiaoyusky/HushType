import AVFAudio
import Foundation

/// Convert hardware input once, on the tap queue. Callers own mic permission
/// and (on iPhone) AVAudioSession activation and deactivation.
final class PCMRecorder {
    private let engine = AVAudioEngine()
    private var active = false

    func start(onFrame: @escaping (Data) -> Void) throws {
        guard !active else { throw HushError.audio }
        let node = engine.inputNode
        let source = node.outputFormat(forBus: 0)
        try Self.install(on: node, format: source) { [weak self] frame in
            DispatchQueue.main.async {
                if self?.active == true { onFrame(frame) }
            }
        }
        active = true
        do {
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw HushError.audio
        }
    }

    static func install(on node: AVAudioNode, format: AVAudioFormat,
                        receive: @escaping (Data) -> Void) throws {
        let convert = try frameConverter(from: format)
        let size = AVAudioFrameCount(ceil(format.sampleRate / 10))
        if #available(macOS 27.0, iOS 27.0, *) {
            try node.installAudioTap(onBus: 0, bufferSize: size, format: format) { input, _ in
                if let frame = convert(AVAudioPCMBuffer(copying: input)) { receive(frame) }
            }
        } else {
            node.installTap(onBus: 0, bufferSize: size, format: format) { input, _ in
                if let frame = convert(input) { receive(frame) }
            }
        }
    }

    // Retain a single resampler for all the input callbacks of this utterance.
    static func frameConverter(from source: AVAudioFormat) throws -> (AVAudioPCMBuffer) -> Data? {
        guard source.sampleRate > 0, source.channelCount > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
                                         channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: output) else { throw HushError.audio }
        converter.primeMethod = .none
        return { input in
            let length = ceil(Double(input.frameLength) * 16000 / source.sampleRate) + 32
            guard let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(length)) else { return nil }
            var consumed = false
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error) { _, flag in
                guard !consumed else { flag.pointee = .noDataNow; return nil }
                consumed = true
                flag.pointee = .haveData
                return input
            }
            guard status != .error, buffer.frameLength > 0,
                  let samples = buffer.int16ChannelData?[0] else { return nil }
            return Data(bytes: samples, count: Int(buffer.frameLength) * 2)
        }
    }

    func stop() {
        guard active else { return }
        active = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
    deinit { stop() }
}
