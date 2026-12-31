import Combine
import CryptoKit
import Foundation
import LocalAuthentication
import Security

private enum ReviewKeychain {
    private static func query(_ id: String) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "QEcho.VoiceReview.withdrawal",
         kSecAttrAccount as String: id,
         kSecUseAuthenticationContext as String: context]
    }

    static func create(_ id: String) throws -> String {
        var random = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        let secret = random.map { String(format: "%02x", $0) }.joined()
        var item = query(id)
        item.removeValue(forKey: kSecUseAuthenticationContext as String)
        item[kSecValueData as String] = Data(secret.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
        return secret
    }

    static func secret(_ id: String) throws -> String {
        var item = query(id)
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            throw CocoaError(.fileReadUnknown)
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func remove(_ id: String) -> Bool {
        let status = SecItemDelete(query(id) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

@MainActor
final class ReviewSharing: ObservableObject {
    /// Deleting a report must not restore upload quota or resubmit the same word.
    struct Budget: Codable {
        let day: Date
        private var words = Set<Data>()
        private var explored = false
        var full: Bool { words.count >= 5 }

        init(day: Date = Date()) { self.day = day }

        func permits(_ word: String, priority: Int) -> Bool {
            !full && !words.contains(fingerprint(word)) && (priority >= 60 || !explored)
        }

        mutating func reserve(_ word: String, priority: Int) {
            words.insert(fingerprint(word))
            if priority < 60 { explored = true }
        }

        private func fingerprint(_ word: String) -> Data {
            Data(SHA256.hash(data: Data("\(day.timeIntervalSince1970)|\(word.lowercased())".utf8)))
        }
    }

    struct Receipt: Identifiable, Codable {
        let id: String
        let date: Date
        var confirmed = false
    }
    static let shared = ReviewSharing()
    private static let choiceKey = "voiceReviewConsentV1"
    private static let reportsKey = "voiceReviewReports"
    private static let budgetKey = "voiceReviewBudget"
    private var budget: Budget
    private let defaults: UserDefaults
    private let client: ReviewClient
    @Published private(set) var choice: Bool?
    @Published private(set) var reports: [Receipt]
    @Published private(set) var activeID: String?
    @Published var failed = false
    private var generation = 0
    private var job: Task<Void, Never>?
    private var sampler: ReviewSampler?
    private let captures = NSHashTable<ReviewCapture>.weakObjects()

    init(defaults: UserDefaults = .standard, client: ReviewClient = ReviewClient()) {
        self.defaults = defaults
        self.client = client
        budget = defaults.data(forKey: Self.budgetKey).flatMap { try? JSONDecoder().decode(Budget.self, from: $0) } ?? Budget()
        choice = defaults.object(forKey: Self.choiceKey) as? Bool
        reports = defaults.data(forKey: Self.reportsKey).flatMap { try? JSONDecoder().decode([Receipt].self, from: $0) } ?? []
        expire()
    }

    func set(_ enabled: Bool) {
        guard choice != enabled else { return }
        choice = enabled
        defaults.set(enabled, forKey: Self.choiceKey)
        defaults.set(Date(), forKey: "voiceReviewChosenAt")
        generation += 1
        job?.cancel()
        sampler = nil
        captures.allObjects.forEach { $0.discard() }
    }

    func begin(language: String) -> ReviewCapture? {
        guard choice == true, ["zh", "auto", "yue"].contains(language) else { return nil }
        let capture = ReviewCapture(language: language, generation: generation)
        captures.add(capture)
        return capture
    }

    func submit(_ capture: ReviewCapture?, raw: String, ai: String?) {
        guard let capture, allowed(capture), !raw.isEmpty, job == nil else { return }
        expire()
        guard !budget.full, let model = SpeechModelLocator.resolvedVariant()?.rawValue,
              let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return }
        let known = CommonMistakeManager.shared.mistakes.filter(\.isEnabled).flatMap { [$0.wrong, $0.correct] }
            + AIVocabularyManager.shared.words.filter(\.isEnabled).flatMap { [$0.word] + $0.similarSounds }
        let resource = InputMethodInstaller.shared.embeddedIMEURL?.appendingPathComponent("Contents/Resources/RimeData/pinyin_simp.dict.yaml")
        let worker = sampler ?? ReviewSampler(resource: resource)
        sampler = worker
        job = Task(priority: .utility) {
            defer { job = nil; activeID = nil }
            guard allowed(capture),
                  let proposal = await worker.propose(capture.take(), raw: raw, known: Set(known), ai: ai, excluded: []),
                  allowed(capture), budget.permits(proposal.word, priority: proposal.priority) else { return }
            await send(proposal, capture: capture, model: model, version: version)
        }
    }

    private func allowed(_ capture: ReviewCapture) -> Bool {
        choice == true && capture.generation == generation && !Task.isCancelled
    }

    private func send(_ proposal: ReviewProposal, capture: ReviewCapture, model: String, version: String) async {
        do {
            guard let ticket = try await client.detect(proposal, language: capture.language), allowed(capture) else { return }
            let id = UUID().uuidString.lowercased()
            // Persist withdrawal capability before sending any bytes, including if the response is lost.
            let secret = try ReviewKeychain.create(id)
            activeID = id
            reports.insert(Receipt(id: id, date: Date()), at: 0)
            budget.reserve(proposal.word, priority: proposal.priority)
            defaults.set(try JSONEncoder().encode(budget), forKey: Self.budgetKey)
            try save()
            guard allowed(capture) else { return }
            try await client.upload(proposal.clip, ticket: ticket, id: id, language: capture.language,
                                    model: model, version: version, deletion: secret)
            if let i = reports.firstIndex(where: { $0.id == id }) {
                reports[i].confirmed = true
                try save()
                failed = false
            }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    func withdraw(_ receipt: Receipt) async {
        guard activeID != receipt.id else { return }
        do {
            try await client.withdraw(id: receipt.id, deletion: ReviewKeychain.secret(receipt.id))
            guard ReviewKeychain.remove(receipt.id) else { throw CocoaError(.fileWriteUnknown) }
            reports.removeAll { $0.id == receipt.id }
            try save()
        } catch { failed = true }
    }

    private func expire() {
        if !Calendar.current.isDateInToday(budget.day) {
            defaults.removeObject(forKey: Self.budgetKey)
            budget = Budget()
        }
        let deadline = Date().addingTimeInterval(-30 * 86400)
        let count = reports.count
        reports.removeAll { $0.date <= deadline && ReviewKeychain.remove($0.id) }
        if reports.count != count {
            do { try save() } catch { failed = true }
        }
    }

    private func save() throws {
        defaults.set(try JSONEncoder().encode(reports), forKey: Self.reportsKey)
    }
}
