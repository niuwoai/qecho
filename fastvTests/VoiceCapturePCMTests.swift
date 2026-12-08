import AVFoundation
import Foundation
import Testing
@testable import musetype

@Suite("VoiceCapturePCM")
nonisolated struct VoiceCapturePCMTests {
    private func makeBuffer(sampleRate: Double, channels: AVAudioChannelCount,
                            interleaved: Bool, format: AVAudioCommonFormat = .pcmFormatFloat32,
                            values: [[Float]]) throws -> AVAudioPCMBuffer {
        let frames = values[0].count
        let audioFormat = try #require(AVAudioFormat(commonFormat: format, sampleRate: sampleRate,
                                                     channels: channels, interleaved: interleaved))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        guard frames > 0 else { return buffer }
        if interleaved {
            let pointer = try #require(buffer.floatChannelData?[0])
            for frame in 0..<frames {
                for channel in 0..<Int(channels) {
                    pointer[frame * Int(channels) + channel] = values[channel][frame]
                }
            }
        } else {
            for channel in 0..<Int(channels) {
                let pointer = try #require(buffer.floatChannelData?[channel])
                for frame in 0..<frames { pointer[frame] = values[channel][frame] }
            }
        }
        return buffer
    }

    private func samples(_ data: Data) -> [Float] {
        data.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: MemoryLayout<Float>.size).map {
                bytes.loadUnaligned(fromByteOffset: $0, as: Float.self)
            }
        }
    }

    private func snapshot(sampleRate: Double, buffers: [Data]) -> VoiceCaptureSnapshot {
        VoiceCaptureSnapshot(sessionID: UUID(), engineID: UUID(), buffers: buffers, sampleRate: sampleRate,
                             startFrame: 0, endFrame: Int64(buffers.reduce(0) { $0 + $1.count } / 4),
                             wasHandedOff: false)
    }

    @Test("Float32 非交错多声道在 tap 内混合为单声道")
    func copiesNonInterleavedStereoAsMono() throws {
        let buffer = try makeBuffer(sampleRate: 48_000, channels: 2, interleaved: false,
                                    values: [[0.5, -0.5], [0.25, 0.25]])
        let data = try VoiceCapturePCM.copyMono(buffer)
        #expect(samples(data) == [0.375, -0.125])
        #expect(VoiceCapturePCM.rms(data) > 0)
    }

    @Test("Float32 交错多声道按 frame*channels 取出并平均")
    func copiesInterleavedStereoAsMono() throws {
        let buffer = try makeBuffer(sampleRate: 48_000, channels: 2, interleaved: true,
                                    values: [[1, -1], [0, 0]])
        #expect(samples(try VoiceCapturePCM.copyMono(buffer)) == [0.5, -0.5])
    }

    @Test("Int16 非交错按满量程归一化")
    func copiesInt16AsFloat() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                                channels: 1, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
        buffer.frameLength = 2
        let pointer = try #require(buffer.int16ChannelData?[0])
        pointer[0] = 16_384
        pointer[1] = -16_384
        #expect(samples(try VoiceCapturePCM.copyMono(buffer)) == [0.5, -0.5])
    }

    @Test("零帧返回空数据，不产生首帧")
    func emptyBufferReturnsEmptyData() throws {
        let buffer = try makeBuffer(sampleRate: 48_000, channels: 1, interleaved: false, values: [[]])
        #expect(try VoiceCapturePCM.copyMono(buffer).isEmpty)
    }

    @MainActor
    @Test("48kHz 多块快照转 16kHz 单声道，包含尾帧且不吞错误")
    func convertsSnapshotAtSixteenKilohertz() async throws {
        let rate = 48_000.0
        let totalFrames = 4_800
        var buffers: [Data] = []
        for start in stride(from: 0, to: totalFrames, by: 1_000) {
            var chunk = Data()
            for frame in start..<min(start + 1_000, totalFrames) {
                let value = Float(sin(2 * Double.pi * 440 * Double(frame) / rate))
                var sample = value
                chunk.append(withUnsafeBytes(of: &sample) { Data($0) })
            }
            buffers.append(chunk)
        }
        let source = snapshot(sampleRate: rate, buffers: buffers)
        let converted = try await VoiceInputService.recording(from: source)
        let recording = try #require(converted)
        #expect(recording.sampleRate == 16_000)
        #expect(recording.channelCount == 1)
        // 100ms 输入应同时得到输入侧转换与已排空的末尾输出，允许滤波器边界少量差异。
        #expect(abs(recording.durationSeconds - 0.1) < 0.01)
        #expect(recording.pcmData.count % 2 == 0)
        let peak = recording.normalizedSamples().map(abs).max() ?? 0
        #expect(peak > 0.5)
    }

    @Test("快照长度与 frameRange 不一致时拒绝转码")
    func rejectsMismatchedFrameRange() {
        var source = snapshot(sampleRate: 48_000, buffers: [Data(repeating: 0, count: 8)])
        source = VoiceCaptureSnapshot(sessionID: source.sessionID, engineID: source.engineID,
            buffers: source.buffers, sampleRate: source.sampleRate,
            startFrame: 0, endFrame: 3, wasHandedOff: false)
        #expect(throws: VoiceCaptureError.invalidAudioFormat) {
            try VoiceCapturePCM.convert(source)
        }
    }

    @Test("空快照与非法采样率明确返回 nil 或错误")
    func emptyAndInvalidFormats() throws {
        let empty = VoiceCaptureSnapshot(sessionID: UUID(), engineID: UUID(), buffers: [],
            sampleRate: 48_000, startFrame: 0, endFrame: 0, wasHandedOff: false)
        #expect(try VoiceCapturePCM.convert(empty) == nil)
        let invalid = VoiceCaptureSnapshot(sessionID: UUID(), engineID: UUID(),
            buffers: [Data(repeating: 0, count: 4)], sampleRate: 0,
            startFrame: 0, endFrame: 1, wasHandedOff: false)
        #expect(throws: VoiceCaptureError.invalidAudioFormat) {
            try VoiceCapturePCM.convert(invalid)
        }
    }
}
