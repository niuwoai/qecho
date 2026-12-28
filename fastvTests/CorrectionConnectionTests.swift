import Foundation
import os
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

    @Test func preflightChoosesOnlyFirstHealthyOrigin() throws {
        let gate = CorrectionConnectionGate()
        #expect(gate.begin(at: 1))
        let direct = CorrectionOrigin.hangzhou
        let primary = CorrectionOrigin.standard
        let outgoing = SomeIMCorrectionClient.connectionRequest(for: direct)
        #expect(outgoing.url?.absoluteString == "https://og.niuwoai.com/api/v1/public/qecho/correct")
        #expect(outgoing.httpMethod == "OPTIONS" && outgoing.httpBody == nil && outgoing.httpBodyStream == nil)
        #expect(outgoing.allHTTPHeaderFields?.isEmpty ?? true)
        func reply(_ origin: CorrectionOrigin, _ code: Int) -> HTTPURLResponse? {
            HTTPURLResponse(url: origin.endpoint, statusCode: code, httpVersion: nil, headerFields: nil)
        }
        gate.received(reply(direct, 503), from: direct, started: 1)
        gate.received(reply(primary, 204), from: direct, started: 1)
        #expect(gate.selected == primary)
        gate.received(reply(direct, 204), from: direct, started: 1)
        gate.received(reply(primary, 204), from: primary, started: 1)
        #expect(gate.selected == direct)
        #expect(gate.begin(at: 31))
        gate.received(reply(direct, 204), from: direct, started: 1)
        #expect(gate.selected == primary)
        gate.received(reply(primary, 204), from: primary, started: 31)
        gate.received(reply(direct, 204), from: direct, started: 31)
        #expect(gate.selected == primary)
    }

    @Test func onePostToTheWinningOriginEvenOnRejection() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CorrectionRouteMock.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = SomeIMCorrectionClient(session: session)
        CorrectionRouteMock.requests.withLock { $0.removeAll() }
        client.prepareConnection()
        let deadline = ContinuousClock.now + .seconds(3)
        while client.selectedOrigin != .hangzhou && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(client.selectedOrigin == .hangzhou)
        await #expect(throws: SomeIMCorrectionClient.Failure.unavailable) {
            _ = try await client.correct("打开设置", structured: false)
        }
        let posts = CorrectionRouteMock.requests.withLock { $0.filter { $0.httpMethod == "POST" } }
        #expect(posts.count == 1)
        #expect(posts.first?.url == CorrectionOrigin.hangzhou.endpoint)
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
        delegate.recordServer("gw_plan;dur=4, gw_gate;dur=8, gw_auth;dur=3, gw_bill;dur=17, up_first;dur=30, up_first;dur=31, server;dur=49, save;dur=0, " +
            "ai_tcp;dur=12, insert;dur=55, asr;dur=11, random;dur=1, up_dns;dur=-1, up_tls;dur=999999")
        timing.release(at: 1)
        let result = try #require(timing.finish(at: 2))
        #expect(result.ms == ["server": 49, "gw_plan": 4, "gw_gate": 8, "gw_auth": 3, "gw_bill": 17, "up_first": 30, "save": 0, "after_release": 1000])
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
                let direct = client.selectedOrigin == .hangzhou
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
                values["direct"] = direct ? 1 : 0
                readings.append(values)
                try JSONEncoder().encode(readings).write(to: URL(fileURLWithPath: path), options: .atomic)
                try #require(values["server"] != nil && values["ai_ready"] != nil && (values["up_total"] ?? 0) > 0)
                try await PerformanceReportClient.live.uploadStages(VoiceStageBatch(result: result, installID: id))
            }
        }
    }
}

private final class CorrectionRouteMock: URLProtocol, @unchecked Sendable {
    static let requests = OSAllocatedUnfairLock(initialState: [URLRequest]())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        let healthy = request.httpMethod == "OPTIONS" && request.url == CorrectionOrigin.hangzhou.endpoint
        let response = HTTPURLResponse(url: request.url!, statusCode: healthy ? 204 : 503,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
