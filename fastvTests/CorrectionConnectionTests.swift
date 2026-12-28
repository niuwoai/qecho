import Foundation
import Testing
@testable import musetype

struct CorrectionConnectionTests {
    @Test func preconnectCannotSendAnyInput() {
        let request = SomeIMCorrectionClient.connectionRequest()
        #expect(request.httpMethod == "OPTIONS")
        #expect(request.url == SomeIMCorrectionClient.endpoint)
        #expect(request.httpBody == nil)
        #expect(request.httpBodyStream == nil)
        #expect(request.allHTTPHeaderFields?.isEmpty ?? true)
    }

    @Test func recentUseSuppressesRedundantPreconnects() {
        let gate = CorrectionConnectionGate()
        #expect(gate.begin(at: 10))
        #expect(!gate.begin(at: 11))
        gate.used(at: 25)
        #expect(!gate.begin(at: 41))
        #expect(gate.begin(at: 55))
    }

    @Test func serverCanOnlyProvideWhitelistedDurations() throws {
        let timing = VoiceStageTiming(at: 1, previousEnd: nil, generation: 0, model: .init(phase: .ready, variant: .int8))
        let delegate = CorrectionTaskMetrics(timing: timing)
        delegate.recordServer("up_first;dur=30, up_first;dur=31, server;dur=49, save;dur=0, " +
            "ai_tcp;dur=12, insert;dur=55, asr;dur=11, random;dur=1, up_dns;dur=-1, up_tls;dur=999999")
        timing.release(at: 1)
        let result = try #require(timing.finish(at: 2))
        #expect(result.ms == ["server": 49, "up_first": 30, "save": 0, "after_release": 1000])
    }

    @Test("手工对比首次校正和录音期预连接", .enabled(
        if: ProcessInfo.processInfo.environment["QECHO_CORRECTION_PROBE"] == "1", "默认不发送线上请求"
    ))
    func measureConnectionAndModel() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["QECHO_CORRECTION_REPORT"])
        let id = UUID()
        var readings = [[String: Int]]()
        for group in 0..<4 {
            for warm in [group.isMultiple(of: 2), !group.isMultiple(of: 2)] {
                let session = AnonymousHTTPSession.make()
                defer { session.finishTasksAndInvalidate() }
                let client = SomeIMCorrectionClient(session: session)
                let timing = VoiceStageTiming(previousEnd: nil, generation: 0, test: true)
                if warm { client.prepareConnection() }
                try await Task.sleep(for: .milliseconds(1050))
                timing.release()
                try await Task.sleep(for: .milliseconds(300))
                timing.sealed()
                let start = VoiceStageTiming.now
                let output = try await client.correct("打开设置", structured: false, timing: timing)
                timing.elapsed(.ai, since: start)
                try #require(output.contains("打开设置"))
                let storage = NSMutableAttributedString(string: "")
                let insert = VoiceStageTiming.now
                storage.append(NSAttributedString(string: output))
                timing.inserted(since: insert)
                let result = try #require(timing.finish())
                var values = result.ms
                values["preconnected"] = warm ? 1 : 0
                readings.append(values)
                try JSONEncoder().encode(readings).write(to: URL(fileURLWithPath: path), options: .atomic)
                try #require(values["server"] != nil && values["ai_ready"] != nil && (values["up_total"] ?? 0) > 0)
                try await PerformanceReportClient.live.uploadStages(VoiceStageBatch(result: result, installID: id))
            }
        }
    }
}
