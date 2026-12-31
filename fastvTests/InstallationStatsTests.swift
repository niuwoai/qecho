import Foundation
import Testing
@testable import musetype

@MainActor
struct InstallationStatsTests {
    private let now = Date(timeIntervalSince1970: 1_767_225_600)
    private let version = "2.12.0-rc1"

    @Test func launchAndRelaunchAreCountedOnce() throws {
        var ledger = InstallationLedger()
        ledger.record([.active, .installed, .enabled], version: version, existing: false, now: now)
        #expect(ledger.pending.map(\.name) == [.first, .active, .installed, .enabled])
        ledger.acknowledge(ledger.pending)
        var restored = try JSONDecoder().decode(InstallationLedger.self, from: JSONEncoder().encode(ledger))
        #expect(restored.id == ledger.id)
        restored.record([.active, .installed], version: version, existing: true, now: now)
        #expect(restored.pending.isEmpty)
        restored.record([.active, .installed, .dictation, .dictation], version: "2.13.0", existing: true, now: now.addingTimeInterval(86400))
        #expect(restored.pending.map(\.name) == [.upgrade, .active, .dictation])
    }

    @Test func enrollmentAndAcknowledgement() {
        var ledger = InstallationLedger()
        ledger.record([.active], version: version, existing: true, now: now)
        let sent = ledger.pending
        #expect(sent.map(\.name) == [.existing, .active])
        #expect(sent.first?.day == "2026-01-01")
        ledger.record([.dictation], version: version, existing: true, now: now)
        ledger.acknowledge(sent)
        #expect(ledger.pending.map(\.name) == [.dictation])
        ledger.stop()
        #expect(ledger.pending.isEmpty)
    }

    @Test func staleFirstLaunchDoesNotBecomeTodaysNewInstall() {
        var ledger = InstallationLedger()
        ledger.record([.active], version: version, existing: false, now: now)
        ledger.record([.active], version: version, existing: false, now: now.addingTimeInterval(8 * 86400))
        #expect(ledger.pending.map(\.name) == [.existing, .active])
    }

    @Test func noInstallationIDBeforeConfirmation() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stats = InstallationStats(defaults: defaults)
        stats.start(existing: false, version: version, foreground: true)
        stats.record([.dictation])
        #expect(!stats.canDelete && stats.choice == nil)
        stats.set(true)
        #expect(stats.canDelete)
        stats.set(false)
        let next = InstallationStats(defaults: defaults)
        #expect(next.choice == false && next.canDelete)
        #expect(InstallationStats.componentEvents(.notInstalled).isEmpty)
        #expect(InstallationStats.componentEvents(.installedDisabled) == [.installed])
        #expect(InstallationStats.componentEvents(.enabled) == [.installed, .enabled])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["QECHO_USAGE_PORT"] != nil))
    func loopback() async throws {
        let port = try #require(UInt16(ProcessInfo.processInfo.environment["QECHO_USAGE_PORT"] ?? ""))
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/api/v1/public/telemetry/qecho"))
        let client = InstallationClient(base: url)
        var ledger = InstallationLedger()
        ledger.record([.active, .installed, .dictation], version: version, existing: false, now: Date())
        try await client.send(ledger.id, events: ledger.pending)
        try await client.send(ledger.id, events: ledger.pending)
        try await client.send(ledger.id, events: nil)
        await #expect(throws: InstallationClient.Failure.retired) {
            try await client.send(ledger.id, events: ledger.pending)
        }
    }
}
