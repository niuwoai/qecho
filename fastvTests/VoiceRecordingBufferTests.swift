import Foundation
import Testing
@testable import musetype

@Suite("整段录音完整性")
struct VoiceRecordingBufferTests {
    private static let chunkBytes = 1024 * 1024

    @Test("默认整段录音超过旧 10 MiB 上限后仍保留开头和全部顺序")
    func wholeRecordingKeepsBeginningBeyondLegacyLimit() {
        var recording = VoiceRecordingBuffer()
        let chunkCount = 12
        for index in 0..<chunkCount {
            recording.append(Data(repeating: UInt8(index), count: Self.chunkBytes))
        }
        #expect(recording.byteCount == chunkCount * Self.chunkBytes)
        #expect(recording.buffers.count == chunkCount)
        #expect(recording.buffers.enumerated().allSatisfy { index, data in
            data.count == Self.chunkBytes && data.first == UInt8(index) && data.last == UInt8(index)
        })
    }

    @Test("增量模式继续限制不用于最终转写的整段备份")
    func incrementalBackupRemainsBounded() {
        var recording = VoiceRecordingBuffer(retainsCompleteRecording: false)
        for index in 0..<12 {
            recording.append(Data(repeating: UInt8(index), count: Self.chunkBytes))
        }
        #expect(recording.byteCount == VoiceRecordingBuffer.incrementalBackupByteLimit)
        #expect(recording.buffers.count == 10)
        #expect(recording.buffers.first?.first == 2)
        #expect(recording.buffers.last?.last == 11)
    }
}
