import XCTest
@testable import HushPhone

final class PrivateStreamTests: XCTestCase {
    /// Opt-in: only a synthetic fixture staged in this app's own test cache.
    @MainActor func testSyntheticDictation() async throws {
        let folder = URL.cachesDirectory.appendingPathComponent("HushTest")
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("zh.pcm").path) else {
            throw XCTSkip("No synthetic audio staged")
        }
        let names = ["zh","en","mix","yue","pause"].filter {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0 + ".pcm").path)
        }
        defer {
            if ProcessInfo.processInfo.environment["HUSH_DEVICE_CHECK"] == "1" {
                for name in names {
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent(name + ".pcm"))
                }
            }
        }
        guard Pairing.isConfigured else { return XCTFail("Device is not paired") }
        let state = try await Pairing.action("status")
        XCTAssertEqual(state,"私有服务已就绪")
        XCTAssertTrue(Set(["zh","en","mix","yue"]).isSubset(of: names))
        for name in names + ["silence"] {
            let bytes = name == "silence" ? Data(count: 32000)
                : try Data(contentsOf: folder.appendingPathComponent(name+".pcm"))
            var status = [String]()
            let session = DictationSession(allowLocal:false) { status.append($0) }
            defer { session.cancel() }
            session.start()
            for index in stride(from:0,to:bytes.count,by:3200) {
                session.append(bytes.subdata(in:index..<min(index+3200,bytes.count)))
                try await Task.sleep(for:.milliseconds(100))
            }
            let start = ContinuousClock.now
            let output = try await session.finish()
            print("Fixture", name, "tail", ContinuousClock.now-start)
            XCTAssertFalse(status.contains("无法连接私有服务"))
            switch name {
            case "zh":
                XCTAssertTrue(output.contains("四点半"))
                XCTAssertTrue(output.contains("明天"))
                XCTAssertFalse(output.contains("三点"))
            case "en":
                XCTAssertTrue(output.contains("Thursday"))
                XCTAssertTrue(output.contains("do not send"))
                XCTAssertFalse(output.contains("Tuesday"))
            case "mix":
                XCTAssertTrue(output.contains("project"))
                XCTAssertTrue(output.contains("不要"))
                XCTAssertTrue(output.contains("还没"))
            case "silence":
                XCTAssertTrue(output.isEmpty)
            default:
                XCTAssertTrue(output.contains("聽日"))
                XCTAssertTrue(output.contains("唔好"))
                XCTAssertTrue(output.contains("冇"))
                XCTAssertFalse(output.contains("今日"))
            }
            if name != "silence" { XCTAssertTrue(status.contains("已连接私有服务")) }
        }
    }
}
