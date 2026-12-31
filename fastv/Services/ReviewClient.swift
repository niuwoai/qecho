import CryptoKit
import Foundation

nonisolated struct ReviewClient: Sendable {
    private let base: URL
    private let session: URLSession
    private let uploadHeader = "X-QEcho-Upload"
    private let deletionHeader = "X-QEcho-Delete"

    init(session: URLSession = AnonymousHTTPSession.make(), base: URL = CorrectionOrigin.standard.endpoint.deletingLastPathComponent()) {
        self.base = base.appendingPathComponent("anomalies")
        self.session = session
    }

    struct Ticket: Sendable {
        let value: String
        let expires: Date
    }
    private struct Candidate: Codable { let id, start, end, priority: Int }
    private struct Request: Encodable { let text, language: String; let candidates: [Candidate] }
    private struct Reply: Decodable {
        struct Match: Decodable { let id: Int }
        let match: Match?
        let expires_in_seconds: Int?
    }
    private struct Metadata: Encodable {
        let report_id, text, language, model, app_version: String
        let candidate_id = 1
        let consent_version = 1
        let start, end, start_ms, end_ms: Int
    }

    func detect(_ proposal: ReviewProposal, language: String) async throws -> Ticket? {
        let range = proposal.range
        let candidate = Candidate(id: 1, start: range.lowerBound, end: range.upperBound, priority: proposal.priority)
        let body = try JSONEncoder().encode(Request(text: proposal.sentence, language: language, candidates: [candidate]))
        var request = URLRequest(url: base.appendingPathComponent("detect"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let timestamp = String(Int(Date().timeIntervalSince1970))
        let nonce = UUID().uuidString.lowercased()
        let digest = SHA256.hash(data: Data("\(timestamp)\n\(nonce)\n".utf8) + body)
        request.setValue(timestamp, forHTTPHeaderField: "X-QEcho-Timestamp")
        request.setValue(nonce, forHTTPHeaderField: "X-QEcho-Nonce")
        request.setValue(digest.map { String(format: "%02x", $0) }.joined(), forHTTPHeaderField: "X-QEcho-Checksum")
        let (data, http) = try await send(request, accepting: [200])
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.match?.id == candidate.id, let ttl = reply.expires_in_seconds, (1...120).contains(ttl),
              let token = http.value(forHTTPHeaderField: uploadHeader), Self.valid(token) else { return nil }
        return Ticket(value: token, expires: Date().addingTimeInterval(Double(ttl)))
    }

    func upload(_ clip: ReviewClip, ticket: Ticket, id: String, language: String, model: String,
                version: String, deletion: String) async throws {
        guard ticket.expires > Date(), Self.valid(deletion), !clip.pcm.isEmpty, clip.pcm.count <= 192_000 else {
            throw URLError(.badURL)
        }
        let meta = Metadata(report_id: id, text: clip.text, language: language, model: model,
                            app_version: version, start: clip.range.lowerBound, end: clip.range.upperBound,
                            start_ms: clip.time.lowerBound, end_ms: clip.time.upperBound)
        let boundary = UUID().uuidString
        var request = URLRequest(url: base.appendingPathComponent("reports"), timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue(ticket.value, forHTTPHeaderField: uploadHeader)
        request.setValue(deletion, forHTTPHeaderField: deletionHeader)
        var data = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"metadata\"\r\n\r\n".utf8)
        data.append(try JSONEncoder().encode(meta))
        data.append(Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"clip.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        data.append(VoiceEvaluationSession.wav(pcm: clip.pcm, sampleRate: ReviewCapture.sampleRate, channels: 1))
        data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = data
        let (_, http) = try await send(request, accepting: [200, 201])
        guard http.value(forHTTPHeaderField: deletionHeader) == deletion else { throw URLError(.badServerResponse) }
    }

    func withdraw(id: String, deletion: String) async throws {
        guard UUID(uuidString: id) != nil, Self.valid(deletion) else { throw URLError(.badURL) }
        var request = URLRequest(url: base.appendingPathComponent("reports").appendingPathComponent(id))
        request.httpMethod = "DELETE"
        request.setValue(deletion, forHTTPHeaderField: deletionHeader)
        _ = try await send(request, accepting: [204])
    }

    private static func valid(_ token: String) -> Bool {
        token.utf8.count == 64 && token.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    private func send(_ request: URLRequest, accepting codes: Set<Int>) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, codes.contains(http.statusCode),
              http.url == request.url else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in stream {
            guard data.count < 4096 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return (data, http)
    }
}
