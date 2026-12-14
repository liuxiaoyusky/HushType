import AVFAudio
import Foundation

/// Convert hardware input once, on the tap queue. Callers own mic permission
/// and (on iPhone) AVAudioSession activation and deactivation.
final class PCMRecorder {
    private let engine = AVAudioEngine()
    private var active = false
    private let lock = NSLock()
    private var receiver: ((AVAudioPCMBuffer) -> Void)?

    // Each utterance owns its converter and callback. A delayed buffer cannot
    // become part of the next utterance. With no receiver the tap reads nothing.
    func route(to onFrame: @escaping (Data) -> Void) throws {
        let convert = try Self.frameConverter(from: engine.inputNode.outputFormat(forBus: 0))
        lock.withLock {
            receiver = { [weak self] input in
                guard let frame = convert(input) else { return }
                DispatchQueue.main.async {
                    if self?.active == true { onFrame(frame) }
                }
            }
        }
    }

    func pauseInput() {
        lock.withLock { receiver = nil }
    }

    func start(onFrame: @escaping (Data) -> Void) throws {
        guard !active else { throw HushError.audio }
        try route(to: onFrame)
        try prepareInput()
    }

    var isRunning: Bool { active && engine.isRunning }

    func prepareInput() throws {
        guard !active else { throw HushError.audio }
        let node = engine.inputNode
        let source = node.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0 else { throw HushError.audio }
        let size = AVAudioFrameCount(ceil(source.sampleRate / 10))
        if #available(macOS 27.0, iOS 27.0, *) {
            try node.installAudioTap(onBus: 0, bufferSize: size, format: source) { [weak self] input, _ in
                guard let self, let receive = self.lock.withLock({ self.receiver }) else { return }
                receive(AVAudioPCMBuffer(copying: input))
            }
        } else {
            node.installTap(onBus: 0, bufferSize: size, format: source) { [weak self] input, _ in
                guard let self, let receive = self.lock.withLock({ self.receiver }) else { return }
                receive(input)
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
        pauseInput()
        active = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
    deinit { stop() }
}
