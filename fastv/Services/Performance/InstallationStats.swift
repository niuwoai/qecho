import Foundation
import Combine

nonisolated struct InstallationEvent: Codable, Hashable, Sendable {
    enum Name: String, Codable, Sendable {
        case first = "first_open", existing, active, upgrade, installed = "ime_installed"
        case enabled = "ime_enabled", dictation
    }
    let day: String
    let version: String
    let name: Name

    static func day(_ date: Date) -> String {
        date.formatted(.iso8601.year().month().day())
    }
}

nonisolated struct InstallationClient: Sendable {
    private let session: URLSession
    private let base: URL
    init(session: URLSession = AnonymousHTTPSession.make(),
         base: URL = PerformanceReportClient.endpoint.deletingLastPathComponent().appendingPathComponent("qecho")) {
        self.session = session
        self.base = base
    }

    enum Failure: Error { case retired, invalidReceipt }
    private struct Payload: Encodable {
        let install_id: String
        let events: [InstallationEvent]?
    }
    private struct Receipt: Decodable {
        struct Result: Decodable { let stored, deleted: Bool }
        let code: Int
        let data: Result
    }

    func send(_ id: UUID, events: [InstallationEvent]?) async throws {
        let deleting = events == nil
        let url = base.appendingPathComponent(deleting ? "forget" : "events")
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Payload(install_id: id.uuidString.lowercased(), events: events))
        try Task.checkCancellation()
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw Failure.invalidReceipt }
        if http.statusCode == 410 && !deleting { throw Failure.retired }
        guard http.statusCode == 200 else { throw Failure.invalidReceipt }
        var data = Data()
        for try await byte in stream {
            guard data.count < 4096 else { throw Failure.invalidReceipt }
            data.append(byte)
        }
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.code == 0, receipt.data.stored == !deleting, receipt.data.deleted == deleting else {
            throw Failure.invalidReceipt
        }
    }
}

// One persisted state so the installation ID, enrollment and outstanding events move together.
nonisolated struct InstallationLedger: Codable {
    typealias Event = InstallationEvent
    var id = UUID()
    var previousVersion: String?
    var pending = [Event]()
    private var seen = Set<Event.Name>()
    private var today = ""
    private var enrolled = false
    private var installed = false

    mutating func record(_ names: [Event.Name], version: String, existing: Bool, now: Date) {
        let day = Event.day(now)
        let oldest = Event.day(now.addingTimeInterval(-7 * 86400))
        pending.removeAll { $0.day < oldest || $0.day > day }
        if today != day { seen.removeAll(); today = day }
        if !enrolled && !pending.contains(where: { $0.name == .first || $0.name == .existing }) {
            append(existing || previousVersion != nil ? .existing : .first, version)
        }
        if let previousVersion, previousVersion != version { append(.upgrade, version) }
        previousVersion = version
        for name in names {
            if name == .installed && (installed || pending.contains(where: { $0.name == .installed })) { continue }
            append(name, version)
        }
    }

    private mutating func append(_ name: Event.Name, _ version: String) {
        if seen.insert(name).inserted {
            pending.append(Event(day: today, version: version, name: name))
        }
    }

    mutating func acknowledge(_ events: [Event]) {
        if events.contains(where: { $0.name == .first || $0.name == .existing }) { enrolled = true }
        if events.contains(where: { $0.name == .installed }) { installed = true }
        pending.removeAll { events.contains($0) }
    }

    mutating func stop() {
        pending.removeAll()
        seen.removeAll()
    }
}

@MainActor
final class InstallationStats: ObservableObject {
    static let shared = InstallationStats()
    private static let key = "qecho.usage.v1"
    private struct State: Codable {
        var choice: Bool?
        var ledger: InstallationLedger?
        var existing: Bool?
        var retiring = false
    }
    @Published private var state: State
    @Published private(set) var deleting = false
    @Published private(set) var failed = false
    private let defaults: UserDefaults
    private let client: InstallationClient
    private var task: Task<Void, Never>?
    private var generation = 0
    private var started = false
    private var version = ""
    private var retry = 0

    var choice: Bool? { state.choice }
    var canDelete: Bool { state.ledger != nil }
    var retiring: Bool { state.retiring }

    init(defaults: UserDefaults = .standard, client: InstallationClient = InstallationClient()) {
        self.defaults = defaults
        self.client = client
        state = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        failed = state.retiring
    }

    func start(existing: Bool, version: String, foreground: Bool) {
        guard !started, !version.isEmpty else { return }
        started = true
        self.version = version
        if state.existing == nil { state.existing = existing; save() }
        if foreground { foregroundActivity() }
    }

    func set(_ allowed: Bool) {
        guard !retiring, choice != allowed else { return }
        cancel()
        state.choice = allowed
        if !allowed {
            state.existing = true
            state.ledger?.stop()
        }
        save()
        if allowed { foregroundActivity() }
    }

    func foregroundActivity() {
        guard started, choice == true else { return }
        let installer = InputMethodInstaller.shared
        installer.refresh()
        record([.active] + Self.componentEvents(installer.state))
    }

    static func componentEvents(_ status: InputMethodInstaller.InstallState) -> [InstallationEvent.Name] {
        switch status {
        case .enabled: [.installed, .enabled]
        case .installedDisabled: [.installed]
        case .notInstalled, .embeddedMissing: []
        }
    }

    func record(_ names: [InstallationEvent.Name]) {
        guard started, choice == true, !retiring, !names.isEmpty else { return }
        var ledger = state.ledger ?? InstallationLedger()
        let previous = ledger.pending
        ledger.record(names, version: version, existing: state.existing ?? true, now: Date())
        if ledger.pending != previous || state.ledger?.previousVersion != ledger.previousVersion {
            state.ledger = ledger
            save()
        }
        schedule()
    }

    private func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        retry = 0
    }

    private func schedule() {
        guard task == nil, choice == true, let ledger = state.ledger, !ledger.pending.isEmpty else { return }
        let token = generation
        let backoff = [1, 15, 60, 300, 3600]
        let delay = backoff[min(retry, backoff.count - 1)]
        task = Task {
            do {
                try await Task.sleep(for: .seconds(delay))
                guard generation == token, let batch = state.ledger else { return }
                try await client.send(batch.id, events: batch.pending)
                guard generation == token else { return }
                state.ledger?.acknowledge(batch.pending)
                save()
                retry = 0
            } catch InstallationClient.Failure.retired {
                guard generation == token else { return }
                clear()
            } catch {
                guard generation == token else { return }
                retry += 1
            }
            guard generation == token else { return }
            task = nil
            schedule()
        }
    }

    func delete() async {
        guard !deleting, let id = state.ledger?.id else { return }
        set(false)
        state.retiring = true
        save()
        deleting = true
        failed = false
        defer { deleting = false }
        do {
            try await client.send(id, events: nil)
            clear()
        } catch { failed = true }
    }

    private func clear() {
        state = State(choice: false, existing: true)
        save()
    }

    private func save() {
        do { defaults.set(try JSONEncoder().encode(state), forKey: Self.key) }
        catch { failed = true }
    }
}
