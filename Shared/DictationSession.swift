import Foundation

@MainActor
final class DictationSession {
    private let allowLocal: Bool
    private let onStatus: (String) -> Void
    private var frames: AsyncStream<Data>.Continuation?
    private var remote: Task<String, Error>?
    private var socket: URLSessionWebSocketTask?
    private var deadline: Task<Void, Never>?
    private var backup = Data()
    private var total = 0
    private var ended = false
    private var cancelled = false
    private var usingLocal = false
    private var connected = false

    init(allowLocal: Bool, onStatus: @escaping (String) -> Void) {
        self.allowLocal = allowLocal
        self.onStatus = onStatus
    }

    func start() {
        guard !ended, remote == nil else { return }
        guard let token = Pairing.token else {
            Task { [weak self] in self?.lostConnection() }
            return
        }
        onStatus("连接私有服务…")
        let pipe = AsyncStream<Data>.makeStream()
        frames = pipe.continuation
        let client = PinnedTransport.shared.makeSession()
        let ws = client.webSocketTask(with: PinnedTransport.request("dictate", token: token))
        self.socket = ws
        ws.resume()
        setTimeout(allowLocal ? 3 : 5)
        remote = Task { [weak self] in
            defer {
                ws.cancel(with: .normalClosure, reason: nil)
                client.invalidateAndCancel()
                self?.deadline?.cancel()
            }
            do {
                let ready = try await Self.next(ws)
                guard ready.type == "ready" else { throw HushError.unavailable }
                self?.connected = true
                if self?.ended == true {
                    self?.setTimeout(30)
                } else {
                    self?.deadline?.cancel()
                    self?.onStatus("已连接私有服务")
                }
                try await ws.send(.string(#"{"type":"start"}"#))
                for await frame in pipe.stream {
                    try Task.checkCancellation()
                    try await ws.send(.data(frame))
                }
                try Task.checkCancellation()
                try await ws.send(.string(#"{"type":"finish"}"#))
                let reply = try await Self.next(ws)
                guard reply.type == "final", let text = reply.text else { throw HushError.unavailable }
                return text
            } catch {
                if !Task.isCancelled { self?.lostConnection() }
                throw HushError.unavailable
            }
        }
    }

    private struct Event: Decodable { let type: String; let text: String? }
    private static func next(_ socket: URLSessionWebSocketTask) async throws -> Event {
        let data: Data
        switch try await socket.receive() {
        case .data(let d): data = d
        case .string(let s): data = Data(s.utf8)
        @unknown default: throw HushError.unavailable
        }
        return try JSONDecoder().decode(Event.self, from: data)
    }

    private func setTimeout(_ seconds: Int) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.socket?.cancel()
        }
    }

    private func lostConnection() {
        guard !cancelled else { return }
        frames?.finish()
        frames = nil
        #if os(macOS)
        if allowLocal {
            usingLocal = true
            onStatus("本机处理 · 私有服务不可用")
            LocalSpeech.shared.prepare()
            return
        }
        #endif
        onStatus("无法连接私有服务")
    }

    func append(_ pcm: Data) {
        guard !ended, !cancelled, !pcm.isEmpty else { return }
        let remaining = 300 * 32000 - total
        guard remaining > 0 else { return }
        let packet = pcm.prefix(remaining)
        total += packet.count
        if allowLocal { backup.append(packet) }
        frames?.yield(Data(packet))
    }

    func finish() async throws -> String {
        guard !cancelled, !ended else { throw CancellationError() }
        ended = true
        defer {
            backup.removeAll(keepingCapacity: false)
            socket = nil
            remote = nil
            deadline?.cancel()
        }
        frames?.finish()
        frames = nil
        if let task = remote {
            if !usingLocal { onStatus("整理中…") }
            // Releasing the shortcut during a stalled handshake must not
            // turn the short connection deadline into a 30-second wait.
            if connected { setTimeout(30) }
            if let text = try? await task.value {
                try Task.checkCancellation()
                guard !cancelled else { throw CancellationError() }
                return text
            }
        }
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        #if os(macOS)
        if allowLocal {
            onStatus("本机处理 · 正在识别")
            let text = try await LocalSpeech.shared.transcribe(backup)
            guard !cancelled else { throw CancellationError() }
            return text
        }
        #endif
        throw HushError.unavailable
    }

    func cancel() {
        cancelled = true
        deadline?.cancel()
        remote?.cancel()
        frames?.finish()
        socket?.cancel(with: .goingAway, reason: nil)
        frames = nil
        backup.removeAll(keepingCapacity: false)
        #if os(macOS)
        if usingLocal { LocalSpeech.shared.cancel() }
        #endif
    }
}
