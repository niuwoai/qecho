import Foundation
import os

/// A synchronous view of model state. Reading it must never queue behind a cold
/// ONNX load: that would turn a warming model into an apparent cache hit.
nonisolated struct VoiceModelState: Sendable {
    enum Phase: String { case cold, warming, ready }
    var phase: Phase = .cold
    var variant: SpeechModelVariant?
    var load: Double?
    var warmup: Double?
    var readyAt: Double?
    static let current = OSAllocatedUnfairLock(initialState: VoiceModelState())
}

nonisolated final class VoiceStageTiming: Sendable {
    enum Stage: String, CaseIterable, Sendable {
        case firstFrame = "mic_first", tail, prepare, load, warmup
        case modelWait = "model_wait", inference, asr, ai, insert
        case aiReady = "ai_ready", aiDNS = "ai_dns", aiTCP = "ai_tcp", aiTLS = "ai_tls", aiWait = "ai_wait"
        case server, reserve, gateway, save
        case gwAuth = "gw_auth", gwPlan = "gw_plan", gwGate = "gw_gate", gwBill = "gw_bill"
        case upDNS = "up_dns", upTCP = "up_tcp", upTLS = "up_tls"
        case upHeaders = "up_headers", upFirst = "up_first", upTotal = "up_total"
        case afterRelease = "after_release", audio, idle, preloadAge = "preload_age"
    }

    struct Result: Sendable {
        let id: UUID
        let phase: String
        let model: SpeechModelVariant
        let succeeded: Bool
        let ms: [String: Int]
    }

    private struct State {
        var durations: [Stage: Double] = [:]
        var release: Double?
        var deliveredAt: Double?
        var model: SpeechModelVariant?
    }

    @TaskLocal static var active: VoiceStageTiming?
    static let resumeInterval: TimeInterval = 300
    static var now: Double { PerformanceCPUTrigger.monotonicTime }
    private let state = OSAllocatedUnfairLock(initialState: State())
    let generation: Int
    let start: Double
    let phase: String
    let id = UUID()

    init(at start: Double = VoiceStageTiming.now, previousEnd: Double?, generation: Int,
         model: VoiceModelState = VoiceModelState.current.withLock { $0 }, test: Bool = false) {
        self.start = start
        self.generation = generation
        let idle = previousEnd.map { max(0, start - $0) }
        let context = idle.map { $0 >= Self.resumeInterval ? "resumed" : "repeat" } ?? "first"
        phase = (test ? "test." : "") + context + "." + model.phase.rawValue
        if let idle { add(.idle, seconds: idle) }
        if let ready = model.readyAt, ready <= start { add(.preloadAge, seconds: start - ready) }
        if previousEnd == nil || model.phase != .ready {
            recordModel(model)
        } else {
            state.withLock { $0.model = model.variant }
        }
    }

    func recordModel(_ model: VoiceModelState) {
        state.withLock { value in
            value.model = model.variant
            if let load = model.load { value.durations[.load] = load }
            if let warmup = model.warmup { value.durations[.warmup] = warmup }
        }
    }

    func recordRefresh(_ model: VoiceModelState) {
        state.withLock { value in
            value.model = model.variant
            value.durations[.load] = nil
            value.durations[.warmup] = model.warmup
        }
    }

    func add(_ stage: Stage, seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        state.withLock { $0.durations[stage, default: 0] += seconds }
    }

    func elapsed(_ stage: Stage, since: Double) {
        add(stage, seconds: Self.now - since)
    }

    func release(at time: Double = VoiceStageTiming.now) {
        state.withLock { $0.release = time }
    }

    func sealed(at time: Double = VoiceStageTiming.now) {
        state.withLock { value in
            if let release = value.release { value.durations[.tail] = max(0, time - release) }
        }
    }

    func inserted(since: Double, at time: Double = VoiceStageTiming.now) {
        state.withLock { value in
            value.durations[.insert, default: 0] += max(0, time - since)
            value.deliveredAt = time
        }
    }

    func finish(at end: Double = VoiceStageTiming.now) -> Result? {
        let value = state.withLock { $0 }
        guard let release = value.release else { return nil }
        let final = value.deliveredAt.flatMap { $0 >= release ? $0 : nil } ?? end
        var durations = value.durations
        durations[.afterRelease] = max(0, final - release)
        let ms = durations.reduce(into: [String: Int]()) { result, item in
            result[item.key.rawValue] = Int((min(item.value, 86400) * 1000).rounded())
        }
        return Result(id: id, phase: phase, model: value.model ?? SpeechModelLocator.resolvedVariant() ?? .preferred,
                      succeeded: value.deliveredAt != nil, ms: ms)
    }
}

nonisolated struct VoiceStageBatch: Encodable, Sendable {
    struct Event: Encodable, Sendable {
        let event_id = UUID().uuidString.lowercased()
        let event_name = "voice_stage"
        let app_id = SomeIMUpdateConfiguration.appID
        let app_version: String
        let os_name = "macos"
        let os_version: String
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        let occurred_at_ms: Int64
        let request_id: String
        let install_id: String
        let value_count: Int
        let surface: String
        let resolved_model: String
        let status: String
        let feature: String
        let duration_ms: Int
    }

    let events: [Event]

    init(result: VoiceStageTiming.Result, installID: UUID, at date: Date = Date()) {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        events = VoiceStageTiming.Stage.allCases.compactMap { stage in
            guard let ms = result.ms[stage.rawValue] else { return nil }
            return Event(app_version: version, os_version: "\(os.majorVersion).\(os.minorVersion)",
                         occurred_at_ms: Int64(date.timeIntervalSince1970 * 1000),
                         request_id: result.id.uuidString.lowercased(), install_id: installID.uuidString.lowercased(),
                         value_count: build, surface: result.phase, resolved_model: result.model.rawValue,
                         status: result.succeeded ? "succeeded" : "failed", feature: stage.rawValue, duration_ms: ms)
        }
    }
}
