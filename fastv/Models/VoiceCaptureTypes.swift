import Foundation

/// 封存后的 Float32 单声道音频。数据与格式均属于原会话，不读取当前录音服务状态。
nonisolated struct VoiceCaptureSnapshot: Sendable {
    let sessionID: UUID
    let engineID: UUID
    let buffers: [Data]
    let sampleRate: Double
    let startFrame: Int64
    let endFrame: Int64
    let wasHandedOff: Bool

    var frameCount: Int64 { endFrame - startFrame }
    var durationSeconds: TimeInterval { sampleRate > 0 ? Double(frameCount) / sampleRate : 0 }
    var isEmpty: Bool { frameCount <= 0 || buffers.allSatisfy(\.isEmpty) }
}

nonisolated enum VoiceCaptureError: LocalizedError, Equatable, Sendable {
    case alreadyRecording
    case ownershipMismatch
    case permissionPending
    case firstBufferTimedOut
    case invalidAudioFormat

    var errorDescription: String? {
        let key: String
        switch self {
        case .alreadyRecording: key = "voice.capture.alreadyActive"
        case .ownershipMismatch: key = "voice.capture.sessionChanged"
        case .permissionPending: key = "voice.capture.permissionPending"
        case .firstBufferTimedOut: key = "voice.capture.noFrames"
        case .invalidAudioFormat: key = "voice.capture.invalidFormat"
        }
        return NSLocalizedString(key, comment: "")
    }
}

/// 同步采集控制边界：封存/交接不等待转码、ASR 或 AI。
@MainActor
protocol VoiceCaptureSource: AnyObject {
    var onFirstAudioBuffer: ((UUID) -> Void)? { get set }
    var onSessionAudioData: ((UUID, Float, TimeInterval) -> Void)? { get set }
    var onCaptureFailure: ((UUID, VoiceCaptureError) -> Void)? { get set }
    func beginCapture(sessionID: UUID, replacing: UUID?, retainsCompleteRecording: Bool) throws -> VoiceCaptureSnapshot?
    func sealCapture(sessionID: UUID) -> VoiceCaptureSnapshot?
    func takeSegment(sessionID: UUID) -> VoiceCaptureSnapshot?
    func cancelCapture(sessionID: UUID)
}
