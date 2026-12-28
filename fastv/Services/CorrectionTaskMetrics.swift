import Foundation
import os

nonisolated enum CorrectionOrigin: CaseIterable, Sendable {
    case standard, hangzhou

    var endpoint: URL {
        switch self {
        case .standard: URL(string: "https://some.im/api/v1/public/qecho/correct")!
        case .hangzhou: URL(string: "https://og.niuwoai.com/api/v1/public/qecho/correct")!
        }
    }
}

nonisolated final class CorrectionConnectionGate: Sendable {
    private struct State {
        var lastUse: Double?
        var probeStart: Double?
        var winner: CorrectionOrigin?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private static let throttle: Double = 30

    func begin(at now: Double) -> Bool {
        state.withLock { state in
            if let previous = state.lastUse, now - previous < Self.throttle { return false }
            state = State(lastUse: now, probeStart: now)
            return true
        }
    }

    // No URL from an HTTP response can become the destination of a correction.
    func received(_ response: HTTPURLResponse?, from origin: CorrectionOrigin, started: Double) {
        guard let response, response.statusCode == 204, response.url == origin.endpoint else { return }
        state.withLock { state in
            guard state.probeStart == started, state.winner == nil else { return }
            state.winner = origin
        }
    }

    var selected: CorrectionOrigin {
        state.withLock { $0.winner ?? .standard }
    }

    func used(at now: Double) {
        state.withLock { $0.lastUse = now }
    }
}

/// Records only elapsed time for the managed POST. Never retain a URL, headers
/// or response data beyond the callback.
nonisolated final class CorrectionTaskMetrics: NSObject, URLSessionTaskDelegate, Sendable {
    private let timing: VoiceStageTiming
    private static let serverFields: Set<VoiceStageTiming.Stage> = [
        .server, .reserve, .gateway, .save, .gwAuth, .gwPlan, .gwGate, .gwBill,
        .upDNS, .upTCP, .upTLS, .upHeaders, .upFirst, .upTotal
    ]

    init(timing: VoiceStageTiming) {
        self.timing = timing
    }

    func recordServer(_ header: String?) {
        guard let header, header.utf8.count < 1024 else { return }
        var seen = Set<VoiceStageTiming.Stage>()
        for item in header.split(separator: ",") {
            let pair = item.trimmingCharacters(in: .whitespaces).components(separatedBy: ";dur=")
            guard pair.count == 2, let stage = VoiceStageTiming.Stage(rawValue: pair[0]),
                  Self.serverFields.contains(stage), let ms = Int(pair[1]), (0...60_000).contains(ms),
                  seen.insert(stage).inserted else { continue }
            timing.add(stage, seconds: Double(ms) / 1000)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let t = metrics.transactionMetrics.last else { return }
        record(.aiReady, t.fetchStartDate, t.requestStartDate)
        record(.aiWait, t.requestEndDate, t.responseStartDate)
        if !t.isReusedConnection {
            record(.aiDNS, t.domainLookupStartDate, t.domainLookupEndDate)
            record(.aiTCP, t.connectStartDate, t.secureConnectionStartDate ?? t.connectEndDate)
            record(.aiTLS, t.secureConnectionStartDate, t.secureConnectionEndDate)
        }
    }

    private func record(_ stage: VoiceStageTiming.Stage, _ start: Date?, _ end: Date?) {
        if let start, let end { timing.add(stage, seconds: end.timeIntervalSince(start)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
