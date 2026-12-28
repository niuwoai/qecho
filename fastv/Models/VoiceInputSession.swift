import Foundation

/// 一个按键周期的全部可变状态；采集、转写、AI 和 UI 都不能通过全局字段串入下一轮。
@MainActor
final class VoiceInputSession {
    let capture: VoiceCaptureSession
    let shortcutType: ShortcutType
    let startedAt = Date()
    let language: TranscriptLanguage
    let needsAI: Bool
    let usesIncremental: Bool
    let usesLiveInsertion: Bool
    var aiConfiguration: VoiceAIConfiguration?
    var evaluation: VoiceEvaluationSession?
    let silenceDetector = SilenceDetector()
    var incrementalTask: Task<Void, Never>?
    var segments: [IncrementalSegmentInfo] = []
    var carryOver: VoiceRecording?
    var insertedText = ""
    var audioSeconds: TimeInterval = 0
    var transcriptionSeconds: TimeInterval = 0
    var batchTasks: [Task<Void, Never>] = []
    var batchPartition: [Range<Int>] = []
    var batchTexts: [String?] = []

    init(shortcutType: ShortcutType, needsAI: Bool, language: TranscriptLanguage, policy: VoiceTranscriptionPolicy) {
        capture = VoiceCaptureSession(retainsCompleteRecording: !policy.usesIncremental,
                                      timing: PerformanceWatchdog.shared.beginVoiceTiming())
        self.shortcutType = shortcutType
        self.needsAI = needsAI
        self.language = language
        usesIncremental = policy.usesIncremental
        usesLiveInsertion = policy.usesLiveInsertion
    }
}

struct IncrementalSegmentInfo {
    let audio: VoiceRecording
    let transcript: String
}
