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
    let review: ReviewCapture?
    let silenceDetector = SilenceDetector()
    var pauseDetected = false
    var trigger = DictationWindowTrigger()
    lazy var stream = DictationStream(language: language, timing: capture.timing)
    var insertedText = ""

    init(shortcutType: ShortcutType, needsAI: Bool, language: TranscriptLanguage, policy: VoiceTranscriptionPolicy) {
        capture = VoiceCaptureSession(retainsCompleteRecording: !policy.usesIncremental,
                                      timing: PerformanceWatchdog.shared.beginVoiceTiming())
        self.shortcutType = shortcutType
        self.needsAI = needsAI
        self.language = language
        review = ReviewSharing.shared.begin(language: language.rawValue)
        usesIncremental = policy.usesIncremental
        usesLiveInsertion = policy.usesLiveInsertion
    }
}
