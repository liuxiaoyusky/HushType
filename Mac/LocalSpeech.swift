import Foundation

/// Load SenseVoice as soon as the private server fails. PCM goes
/// through a pipe, never through a file, command argument or environment.
@MainActor
final class LocalSpeech {
    static let shared = LocalSpeech()
    static var bundledPython: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("runtime/bin/python3.12"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }
    private var worker: Process?
    private var input: Pipe?
    private var output: Pipe?
    private var expiry: Task<Void, Never>?

    func prepare() {
        expiry?.cancel()
        if worker?.isRunning == true { return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let runtime = Self.bundledPython ?? home.appendingPathComponent("Library/Application Support/HushType/SenseVoiceSmall/bin/python")
        guard FileManager.default.isExecutableFile(atPath: runtime.path),
              let script = Bundle.main.url(forResource: "offline", withExtension: "py", subdirectory: "processing")
        else { return }
        let process = Process()
        let stdin = Pipe(), stdout = Pipe()
        process.executableURL = runtime
        process.arguments = ["-I", "-B", script.path, "--worker"]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.environment = ["HOME":home.path, "PATH":"/opt/homebrew/bin:/usr/bin:/bin", "LANG":"en_US.UTF-8"]
        if Self.bundledPython != nil {
            process.environment?["HUSH_MODEL_DIR"] = VoiceModel.directory.path
        }
        process.currentDirectoryURL = home
        do {
            try process.run()
            worker = process
            input = stdin
            output = stdout
        } catch { cancel() }
    }

    func transcribe(_ data: Data) async throws -> String {
        prepare()
        guard let process = worker, let writer = input?.fileHandleForWriting,
              let reader = output?.fileHandleForReading else { throw HushError.offline }
        let timer = Task {
            try await Task.sleep(for: .seconds(125))
            if process.isRunning { process.terminate() }
        }
        defer {
            timer.cancel()
            if worker === process {
                expiry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(180)) } catch { return }
                    self?.cancel()
                }
            }
        }
        return try await Task.detached(priority: .userInitiated) {
            do {
                func read(_ count: Int) throws -> Data {
                    var bytes = Data()
                    while bytes.count < count {
                        guard let fragment = try reader.read(upToCount: count - bytes.count),
                              !fragment.isEmpty else { throw HushError.offline }
                        bytes.append(fragment)
                    }
                    return bytes
                }
                var size = UInt32(data.count).bigEndian
                try writer.write(contentsOf: withUnsafeBytes(of: &size) { Data($0) })
                try writer.write(contentsOf: data)
                let count = try read(4).reduce(0) { $0 * 256 + Int($1) }
                guard count <= 262144, let text = String(data: try read(count), encoding: .utf8)
                else { throw HushError.offline }
                return text
            } catch { throw HushError.offline }
        }.value
    }

    func cancel() {
        expiry?.cancel()
        if let process = worker, process.isRunning { process.terminate() }
        worker = nil
        input = nil
        output = nil
    }
}
