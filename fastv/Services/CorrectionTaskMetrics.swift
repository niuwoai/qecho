import Foundation
import os

nonisolated final class CorrectionConnectionGate: Sendable {
    private let lastUse = OSAllocatedUnfairLock<Double?>(initialState: nil)
    private static let throttle: Double = 30

    func begin(at now: Double) -> Bool {
        lastUse.withLock { last in
            if let previous = last, now - previous < Self.throttle { return false }
            last = now
            return true
        }
    }

    func used(at now: Double) {
        lastUse.withLock { $0 = now }
    }
}

/// Records only elapsed time for the managed POST. Never retain a URL, headers
/// or response data beyond the callback.
nonisolated final class CorrectionTaskMetrics: NSObject, URLSessionTaskDelegate, Sendable {
    private let timing: VoiceStageTiming
    private static let serverFields: Set<VoiceStageTiming.Stage> = [
        .server, .reserve, .gateway, .save, .upDNS, .upTCP, .upTLS, .upHeaders, .upFirst, .upTotal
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
