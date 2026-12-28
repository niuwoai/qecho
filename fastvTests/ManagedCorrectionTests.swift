import Foundation
import Testing
@testable import musetype

struct ManagedCorrectionTests {
    @MainActor @Test func upgradeSeparatesProvidersAndConsent() throws {
        let suite = "qecho.mode.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("always", forKey: "voiceAITrigger")
        defaults.set(true, forKey: "allowVoiceAIReferenceContext")
        let prefs = InputExperiencePreferences(defaults: defaults)
        #expect(!prefs.developerMode)
        #expect(prefs.aiTrigger == .off)
        #expect(VoiceAIConfiguration.resolve(preferences: prefs) == nil)
        prefs.aiTrigger = .shortcut
        prefs.structuredCorrection = true
        prefs.developerMode = true
        #expect(prefs.aiTrigger == .always)
        #expect(prefs.developerAccess)
        defaults.set(false, forKey: "developerMode")
        #expect(!prefs.developerAccess)
        let restored = InputExperiencePreferences(defaults: defaults)
        #expect(restored.aiTrigger == .shortcut)
        guard case .managed(let structured) = VoiceAIConfiguration.resolve(preferences: restored) else {
            Issue.record("普通模式必须走专用校正接口")
            return
        }
        #expect(structured)
    }

    @MainActor @Test func hidesAdvancedSettingsAndDisablesMCP() throws {
        typealias Tab = SettingsView.SettingsTab
        #expect(Tab.allCases.filter { $0.isVisible(developerMode: false) } ==
                [.typing, .appearance, .voice, .history, .data, .help, .about])
        #expect(Tab.allCases.allSatisfy { $0.isVisible(developerMode: true) })
        let suite = "qecho.mcp.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = UserPreferences(defaults: defaults)
        #expect(!prefs.canUseMCP)
        prefs.enableStdioMCP = true
        #expect(!prefs.canWriteMCP)
        prefs.mcpAllowWrite = true
        #expect(prefs.canWriteMCP)
        defaults.set(false, forKey: "enableStdioMCP")
        #expect(!prefs.canWriteMCP)
    }

    @Test func checksumAndBodyMatchGoHandler() throws {
        let nonce = try #require(UUID(uuidString: "01234567-89ab-4cde-9876-0123456789ab"))
        let request = try SomeIMCorrectionClient.request(text: "明天开会", structured: true,
            now: Date(timeIntervalSince1970: 1_700_000_000), nonce: nonce)
        #expect(request.url?.absoluteString == "https://some.im/api/v1/public/qecho/correct")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "X-QEcho-Timestamp") == "1700000000")
        #expect(request.value(forHTTPHeaderField: "X-QEcho-Nonce") == nonce.uuidString.lowercased())
        #expect(request.value(forHTTPHeaderField: "X-QEcho-Checksum") ==
                "3962e2a9491970b8d512b30cc49614900a0ea008a360c531f1736c9e21bf8113")
        #expect(request.httpBody == Data(#"{"structured":true,"text":"明天开会"}"#.utf8))
        let config = AnonymousHTTPSession.make().configuration
        #expect(config.httpCookieStorage == nil)
        #expect(config.urlCredentialStorage == nil)
        #expect(config.urlCache == nil)
    }

    @Test func rejectsInvalidInputAndUsesFreshNonce() throws {
        let first = try SomeIMCorrectionClient.request(text: "今天", structured: false)
        let next = try SomeIMCorrectionClient.request(text: "今天", structured: false)
        #expect(first.value(forHTTPHeaderField: "X-QEcho-Nonce") != next.value(forHTTPHeaderField: "X-QEcho-Nonce"))
        for text in [" ", "\0", String(repeating: "字", count: 4_001)] {
            #expect(throws: SomeIMCorrectionClient.Failure.invalidInput) {
                _ = try SomeIMCorrectionClient.request(text: text, structured: false)
            }
        }
    }

    @Test func plainTextOnlyAndNoRetryOnRateLimit() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CorrectionReply.self]
        let client = SomeIMCorrectionClient(session: URLSession(configuration: config))
        #expect(try await client.correct("明天开会", structured: false) == "明天开会。")
        for status in [429, 502, 204] {
            config.httpAdditionalHeaders = ["X-Test-Status": String(status)]
            let limited = SomeIMCorrectionClient(session: URLSession(configuration: config))
            await #expect(throws: SomeIMCorrectionClient.Failure.unavailable) {
                _ = try await limited.correct("明天开会", structured: false)
            }
        }
    }
}

private final class CorrectionReply: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let status = Int(request.value(forHTTPHeaderField: "X-Test-Status") ?? "") ?? 200
        let response = HTTPURLResponse(url: SomeIMCorrectionClient.endpoint, statusCode: status,
            httpVersion: nil, headerFields: ["Content-Type": "text/plain; charset=utf-8"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("明天开会。".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
