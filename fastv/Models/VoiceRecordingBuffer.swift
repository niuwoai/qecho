import Foundation

/// 整段识别保留完整录音；增量识别仅保留有限的整段备份，分段缓冲由录音服务管理。
/// 由 VoiceInputService 的 recordingDataQueue 串行访问。
nonisolated struct VoiceRecordingBuffer {
    static let incrementalBackupByteLimit = 10 * 1024 * 1024

    let retainsCompleteRecording: Bool
    private(set) var buffers: [Data] = []
    private(set) var byteCount = 0

    init(retainsCompleteRecording: Bool = true) {
        self.retainsCompleteRecording = retainsCompleteRecording
    }

    mutating func append(_ data: Data) {
        if !retainsCompleteRecording {
            while byteCount + data.count > Self.incrementalBackupByteLimit, !buffers.isEmpty {
                byteCount -= buffers.removeFirst().count
            }
        }
        buffers.append(data)
        byteCount += data.count
    }
}
