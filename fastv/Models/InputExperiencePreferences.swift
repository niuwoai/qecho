import Combine
import Foundation

enum VoiceAITrigger: String, CaseIterable, Identifiable {
    case off, shortcut, always
    var id: String { rawValue }
    var titleKey: String { "experience.ai.\(rawValue)" }
    func shouldProcess(isAIShortcut: Bool) -> Bool {
        self == .always || (self == .shortcut && isAIShortcut)
    }
}

/// 首次引导只预选，不绑定运行中的服务。退出或返回上一步都不授权联网。
struct InitialCorrectionChoice {
    var trigger: VoiceAITrigger = .always
    var structured = false
}

/// 每次录音开始时固定转写策略，普通语音和 AI 语音都必须尊重分段开关。
nonisolated struct VoiceTranscriptionPolicy: Equatable, Sendable {
    static let defaultIncrementalEnabled = false

    let usesIncremental: Bool
    let usesLiveInsertion: Bool

    init(incrementalEnabled: Bool, needsAI: Bool) {
        usesIncremental = incrementalEnabled
        usesLiveInsertion = incrementalEnabled && !needsAI
    }
}

nonisolated enum AudioRetentionPolicy: String, CaseIterable, Identifiable, Codable, Sendable {
    case recent500, fiveGB
    var id: String { rawValue }
    var titleKey: String { "experience.retention.\(rawValue)" }
    var countLimit: Int { self == .recent500 ? 500 : Int.max }
    static let byteLimit: Int64 = 5_000_000_000
}

@MainActor
final class InputExperiencePreferences: ObservableObject {
    static let shared = InputExperiencePreferences()
    private let defaults: UserDefaults
    @Published var developerMode: Bool {
        didSet { defaults.set(developerMode, forKey: "developerMode") }
    }
    // stdio 子进程可能比设置窗口活得更久，每次调用重新检查持久化状态。
    var developerAccess: Bool { developerMode && defaults.bool(forKey: "developerMode") }
    @Published var structuredCorrection: Bool {
        didSet { defaults.set(structuredCorrection, forKey: "structuredCorrection") }
    }
    @Published var performanceReportsEnabled: Bool {
        didSet { defaults.set(performanceReportsEnabled, forKey: "performanceReportsEnabled") }
    }
    @Published private var customTrigger: VoiceAITrigger {
        didSet { defaults.set(customTrigger.rawValue, forKey: "voiceAITrigger") }
    }
    @Published private var managedTrigger: VoiceAITrigger {
        didSet { defaults.set(managedTrigger.rawValue, forKey: "someIMCorrectionTrigger") }
    }
    var aiTrigger: VoiceAITrigger {
        get { developerMode ? customTrigger : managedTrigger }
        set {
            if developerMode { customTrigger = newValue } else { managedTrigger = newValue }
        }
    }

    var needsInitialCorrectionChoice: Bool {
        !developerMode && !defaults.bool(forKey: "hasCompletedOnboarding")
            && defaults.integer(forKey: "inputExperienceOnboardingVersion") == 0
            && defaults.object(forKey: "someIMCorrectionTrigger") == nil
    }

    func confirmInitialCorrection(_ choice: InitialCorrectionChoice) {
        // 其他窗口可能已保存设置，旧引导页面不可再次覆盖。
        guard needsInitialCorrectionChoice else { return }
        if choice.trigger != .off { structuredCorrection = choice.structured }
        managedTrigger = choice.trigger
    }
    @Published var retainAudio: Bool {
        didSet {
            defaults.set(retainAudio, forKey: "retainEvaluationAudio")
            if !retainAudio { consentGeneration += 1 }
        }
    }
    @Published var retention: AudioRetentionPolicy {
        didSet { defaults.set(retention.rawValue, forKey: "evaluationAudioRetention") }
    }
    @Published var allowReferenceContext: Bool {
        didSet { defaults.set(allowReferenceContext, forKey: "allowVoiceAIReferenceContext") }
    }
    private(set) var consentGeneration = 0

    func invalidatePendingRecordings() { consentGeneration += 1 }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        developerMode = defaults.bool(forKey: "developerMode")
        structuredCorrection = defaults.bool(forKey: "structuredCorrection")
        performanceReportsEnabled = defaults.bool(forKey: "performanceReportsEnabled")
        // 旧服务的选择不代表允许把转写发给新服务。
        managedTrigger = defaults.string(forKey: "someIMCorrectionTrigger").flatMap(VoiceAITrigger.init) ?? .off
        let migrated: VoiceAITrigger = defaults.bool(forKey: "hasCompletedOnboarding") ? .shortcut : .off
        customTrigger = defaults.string(forKey: "voiceAITrigger").flatMap(VoiceAITrigger.init) ?? migrated
        retainAudio = defaults.bool(forKey: "retainEvaluationAudio")
        retention = defaults.string(forKey: "evaluationAudioRetention").flatMap(AudioRetentionPolicy.init) ?? .recent500
        allowReferenceContext = defaults.bool(forKey: "allowVoiceAIReferenceContext")
        defaults.set(customTrigger.rawValue, forKey: "voiceAITrigger")
    }
}

/// 本次处理使用的配置快照。设置测试与真实输入共用解析和执行入口。
enum VoiceAIConfiguration {
    case managed(structured: Bool)
    case custom(DeveloperVoiceAIConfiguration)

    var serviceName: String {
        switch self {
        case .managed: "some.im"
        case .custom(let config): config.profile.name
        }
    }

    var model: String {
        switch self {
        case .managed: "QEcho"
        case .custom(let config): config.model
        }
    }

    @MainActor
    static func resolve(preferences: InputExperiencePreferences = .shared) -> Self? {
        guard preferences.aiTrigger != .off else { return nil }
        if preferences.developerMode {
            return DeveloperVoiceAIConfiguration.resolve().map(Self.custom)
        }
        return .managed(structured: preferences.structuredCorrection)
    }

    @MainActor
    func optimizeWithOutcome(_ text: String, timing: VoiceStageTiming? = nil) async throws -> OllamaService.OptimizationSanitizeOutcome {
        let preferences = InputExperiencePreferences.shared
        guard preferences.aiTrigger != .off else { throw CancellationError() }
        switch self {
        case .managed(let structured) where !preferences.developerMode:
            let output = try await SomeIMCorrectionClient.live.correct(text, structured: structured, timing: timing)
            return OllamaService.evaluateOptimizationOutput(output, originalText: text)
        case .custom(let config) where preferences.developerAccess:
            return try await config.optimizeWithOutcome(text)
        default:
            throw CancellationError()
        }
    }
}

struct DeveloperVoiceAIConfiguration {
    let profile: AIServiceProfile
    let model: String
    let timeout: Double
    let prompt: String
    let referenceContext: String?

    @MainActor
    static func resolve() -> DeveloperVoiceAIConfiguration? {
        let preferences = UserPreferences.shared
        let config = preferences.getActiveConfig()
        guard let url = URL(string: config.profile.effectiveEndpoint),
              ["http", "https"].contains(url.scheme ?? ""), url.host != nil,
              !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let prompt = ContextProfileManager.shared.resolveSystemPrompt(
            defaultPrompt: preferences.aiSystemPrompt,
            context: AppContextResolver.shared.resolve(), transcript: "{transcript}"
        )
        return DeveloperVoiceAIConfiguration(profile: config.profile, model: config.model, timeout: config.timeout,
            prompt: prompt, referenceContext: InputExperiencePreferences.shared.allowReferenceContext
                ? ActiveTextInputContextService.shared.captureShortReferenceContext() : nil)
    }

    @MainActor
    func optimizeWithOutcome(_ text: String) async throws -> OllamaService.OptimizationSanitizeOutcome {
        let outcome = try await OllamaService.shared.optimizeTranscriptWithOutcome(
            text: text, profile: profile, model: model, timeout: timeout,
            systemPrompt: prompt.replacingOccurrences(of: "{transcript}", with: text),
            useMistakes: true, useHighFrequencyWords: true, referenceContext: referenceContext)
        guard !outcome.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NSError(domain: "VoiceAI", code: 1,
                userInfo: [NSLocalizedDescriptionKey: NSLocalizedString("experience.ai.empty", comment: "")])
        }
        return outcome
    }

    @MainActor
    func optimize(_ text: String) async throws -> String {
        try await optimizeWithOutcome(text).text
    }
}
