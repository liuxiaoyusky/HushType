import Foundation

@MainActor
final class DictationSession {
    private let allowLocal: Bool
    private let onStatus: (String) -> Void
    private let onPreview: ((String) -> Void)?
    private let onTranscript: ((String) -> Void)?
    private var frames: AsyncStream<URLSessionWebSocketTask.Message>.Continuation?
    private var acceptsContext = false
    private var remote: Task<String, Error>?
    private var socket: URLSessionWebSocketTask?
    private var deadline: Task<Void, Never>?
    private var backup = Data()
    private var total = 0
    private var ended = false
    private var cancelled = false
    private var usingLocal = false
    private var connected = false

    init(allowLocal: Bool, onPreview: ((String) -> Void)? = nil,
         onTranscript: ((String) -> Void)? = nil, onStatus: @escaping (String) -> Void) {
        self.allowLocal = allowLocal
        self.onPreview = onPreview
        self.onTranscript = onTranscript
        self.onStatus = onStatus
    }

    func start(requestContext: (() -> Void)? = nil) {
        guard !ended, remote == nil else { return }
        guard let (client, request) = Pairing.connection() else {
            Task { [weak self] in self?.lostConnection() }
            return
        }
        onStatus("连接私有服务…")
        let pipe = AsyncStream<URLSessionWebSocketTask.Message>.makeStream()
        frames = pipe.continuation
        let ws = client.webSocketTask(with: request)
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
                let captions = self?.onTranscript != nil && self?.onPreview != nil
                let start = captions ? #"{"type":"start","preview":true,"captions":true}"# :
                    (self?.onPreview == nil ? #"{"type":"start"}"# : #"{"type":"start","preview":true}"#)
                try await ws.send(.string(start))
                if captions, ready.draftContext == true, self?.ended == false, !Task.isCancelled {
                    self?.acceptsContext = true
                    requestContext?()
                }
                let upload = Task {
                    do {
                        for await frame in pipe.stream {
                            try Task.checkCancellation()
                            try await ws.send(frame)
                        }
                        try Task.checkCancellation()
                        try await ws.send(.string(#"{"type":"finish"}"#))
                    } catch {
                        ws.cancel()
                        throw error
                    }
                }
                defer { upload.cancel() }
                while true {
                    let reply = try await Self.next(ws)
                    try Task.checkCancellation()
                    guard let text = reply.text else { throw HushError.unavailable }
                    if reply.type == "partial" {
                        if self?.ended == false { self?.onPreview?(String(text.suffix(100))) }
                        continue
                    }
                    if reply.type == "transcript" {
                        if self?.ended == true && !text.isEmpty { self?.onTranscript?(String(text.suffix(100))) }
                        continue
                    }
                    guard reply.type == "final", self?.ended == true else { throw HushError.unavailable }
                    try await upload.value
                    return text
                }
            } catch {
                if (ws.response as? HTTPURLResponse)?.statusCode == 401 { Pairing.rejected(request) }
                if !Task.isCancelled { self?.lostConnection() }
                throw HushError.unavailable
            }
        }
    }

    private struct Event: Decodable { let type: String; let text: String?; let draftContext: Bool? }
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
        frames?.yield(.data(Data(packet)))
    }

    func provideContext(_ text: String) {
        guard acceptsContext, !ended, !cancelled, total < 5 * 32000 else { return }
        acceptsContext = false
        guard !text.isEmpty, text.count <= 80, text.utf8.count <= 320,
              let body = try? JSONEncoder().encode(["type":"context", "text":text]) else { return }
        frames?.yield(.string(String(decoding: body, as: UTF8.self)))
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
