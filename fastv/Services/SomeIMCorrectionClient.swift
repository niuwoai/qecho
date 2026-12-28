import CryptoKit
import Foundation

nonisolated struct SomeIMCorrectionClient: Sendable {
    static let live = Self(session: AnonymousHTTPSession.make())
    static let endpoint = CorrectionOrigin.standard.endpoint
    private static let maxCharacters = 4_000
    private static let maxBytes = 32 * 1024
    let session: URLSession
    private let connection = CorrectionConnectionGate()
    var selectedOrigin: CorrectionOrigin { connection.selected }

    init(session: URLSession) {
        self.session = session
    }

    /// Only called after microphone startup for an opted-in managed request.
    /// No audio, text, nonce or identifier, and the correction never waits for it.
    func prepareConnection() {
        let start = VoiceStageTiming.now
        guard connection.begin(at: start) else { return }
        for origin in CorrectionOrigin.allCases {
            let request = Self.connectionRequest(for: origin)
            session.dataTask(with: request) { [connection] _, response, error in
                guard error == nil else { return }
                connection.received(response as? HTTPURLResponse, from: origin, started: start)
            }.resume()
        }
    }

    static func connectionRequest(for origin: CorrectionOrigin = .standard) -> URLRequest {
        var request = URLRequest(url: origin.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        // The public CDN may turn HEAD into GET. OPTIONS returns 204 on this origin.
        request.httpMethod = "OPTIONS"
        return request
    }

    private struct Payload: Encodable {
        let text: String
        let structured: Bool
    }

    static func request(text: String, structured: Bool, now: Date = Date(), nonce: UUID = UUID()) throws -> URLRequest {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.utf8.contains(0), text.unicodeScalars.count <= maxCharacters else { throw Failure.invalidInput }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let body = try encoder.encode(Payload(text: text, structured: structured))
        guard body.count <= maxBytes else { throw Failure.invalidInput }
        let timestamp = String(Int64(now.timeIntervalSince1970))
        let id = nonce.uuidString.lowercased()
        // 校验时间与原始报文的一致性。服务端另外负责请求去重和额度限制。
        let digest = SHA256.hash(data: Data("\(timestamp)\n\(id)\n".utf8) + body)
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/plain", forHTTPHeaderField: "Accept")
        request.setValue(timestamp, forHTTPHeaderField: "X-QEcho-Timestamp")
        request.setValue(id, forHTTPHeaderField: "X-QEcho-Nonce")
        request.setValue(digest.map { String(format: "%02x", $0) }.joined(), forHTTPHeaderField: "X-QEcho-Checksum")
        return request
    }

    func correct(_ text: String, structured: Bool, timing: VoiceStageTiming? = nil) async throws -> String {
        // Snapshot once. A late preflight must never redirect or replay this POST.
        let target = selectedOrigin.endpoint
        var request = try Self.request(text: text, structured: structured)
        request.url = target
        try Task.checkCancellation()
        let delegate = timing.map { CorrectionTaskMetrics(timing: $0) }
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType == "text/plain", http.url == target else { throw Failure.unavailable }
        connection.used(at: VoiceStageTiming.now)
        delegate?.recordServer(http.value(forHTTPHeaderField: "Server-Timing"))
        var body = Data()
        for try await byte in bytes {
            guard body.count < Self.maxBytes else { throw Failure.unavailable }
            body.append(byte)
        }
        guard let output = String(data: body, encoding: .utf8),
              !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !body.contains(0) else { throw Failure.unavailable }
        return output
    }

    enum Failure: LocalizedError {
        case invalidInput, unavailable
        var errorDescription: String? {
            switch self {
            case .invalidInput: NSLocalizedString("qecho.correction.invalid", comment: "")
            case .unavailable: NSLocalizedString("qecho.correction.failed", comment: "")
            }
        }
    }
}
