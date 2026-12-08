import AVFoundation
import Foundation

/// tap 缓冲只在回调内读取，快照统一为 native-endian Float32 单声道。
nonisolated enum VoiceCapturePCM {
    static let outputSampleRate: Double = 16_000
    private static let conversionChunkFrames = 4_096
    private static let maximumSampleRate: Double = 768_000

    static func copyMono(_ buffer: AVAudioPCMBuffer) throws -> Data {
        let format = buffer.format
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
            throw VoiceCaptureError.invalidAudioFormat
        }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return Data() }
        let channels = Int(format.channelCount)
        let sampleBytes: Int
        switch format.commonFormat {
        case .pcmFormatFloat32, .pcmFormatInt32: sampleBytes = 4
        case .pcmFormatFloat64: sampleBytes = 8
        case .pcmFormatInt16: sampleBytes = 2
        default: throw VoiceCaptureError.invalidAudioFormat
        }
        let audioBuffers = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let interleaved = format.isInterleaved
        guard audioBuffers.count >= (interleaved ? 1 : channels) else {
            throw VoiceCaptureError.invalidAudioFormat
        }
        for channel in 0..<(interleaved ? 1 : channels) {
            guard audioBuffers[channel].mData != nil,
                  Int(audioBuffers[channel].mDataByteSize) >= frames * (interleaved ? channels : 1) * sampleBytes else {
                throw VoiceCaptureError.invalidAudioFormat
            }
        }
        var result = Data(count: frames * MemoryLayout<Float>.size)
        result.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
            for frame in 0..<frames {
                var sum: Double = 0
                for channel in 0..<channels {
                    let pointer = audioBuffers[interleaved ? 0 : channel].mData!
                    let offset = (interleaved ? frame * channels + channel : frame) * sampleBytes
                    let value: Double
                    switch format.commonFormat {
                    case .pcmFormatFloat32: value = Double(pointer.loadUnaligned(fromByteOffset: offset, as: Float.self))
                    case .pcmFormatFloat64: value = pointer.loadUnaligned(fromByteOffset: offset, as: Double.self)
                    case .pcmFormatInt16:
                        value = Double(pointer.loadUnaligned(fromByteOffset: offset, as: Int16.self)) / 32_768
                    case .pcmFormatInt32:
                        value = Double(pointer.loadUnaligned(fromByteOffset: offset, as: Int32.self)) / 2_147_483_648
                    default: value = 0 // 已在上方拒绝其他格式。
                    }
                    sum += value.isFinite ? value : 0
                }
                output.storeBytes(of: Float(sum / Double(channels)), toByteOffset: frame * 4, as: Float.self)
            }
        }
        return result
    }

    static func rms(_ data: Data) -> Float {
        guard !data.isEmpty else { return 0 }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var sum: Double = 0
            for offset in stride(from: 0, to: bytes.count, by: MemoryLayout<Float>.size) {
                let value = Double(bytes.loadUnaligned(fromByteOffset: offset, as: Float.self))
                sum += value * value
            }
            return Float(sqrt(sum / Double(bytes.count / MemoryLayout<Float>.size)))
        }
    }

    /// 每次转换独占 converter，输入耗尽后发送 endOfStream，继续读取直至排空尾帧。
    /// 只访问快照，不读取服务当前格式、会话或可变回调。
    static func convert(_ snapshot: VoiceCaptureSnapshot) throws -> Data? {
        guard snapshot.sampleRate.isFinite, (1...maximumSampleRate).contains(snapshot.sampleRate),
              snapshot.startFrame >= 0, snapshot.endFrame >= snapshot.startFrame else {
            throw VoiceCaptureError.invalidAudioFormat
        }
        var actualFrames: Int64 = 0
        for buffer in snapshot.buffers {
            guard buffer.count % MemoryLayout<Float>.size == 0 else { throw VoiceCaptureError.invalidAudioFormat }
            let (sum, overflow) = actualFrames.addingReportingOverflow(Int64(buffer.count / MemoryLayout<Float>.size))
            guard !overflow else { throw VoiceCaptureError.invalidAudioFormat }
            actualFrames = sum
        }
        guard actualFrames == snapshot.frameCount else { throw VoiceCaptureError.invalidAudioFormat }
        guard actualFrames > 0 else { return nil }
        guard let sourceFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                sampleRate: snapshot.sampleRate, channels: 1, interleaved: false),
              let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                sampleRate: outputSampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: sourceFormat, to: outputFormat),
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat,
                frameCapacity: AVAudioFrameCount(conversionChunkFrames)) else {
            throw VoiceCaptureError.invalidAudioFormat
        }
        var bufferIndex = 0
        var byteOffset = 0
        var allocationFailed = false
        let inputBlock: AVAudioConverterInputBlock = { requestedFrames, status in
            while bufferIndex < snapshot.buffers.count && byteOffset == snapshot.buffers[bufferIndex].count {
                bufferIndex += 1
                byteOffset = 0
            }
            guard bufferIndex < snapshot.buffers.count else {
                status.pointee = .endOfStream
                return nil
            }
            let available = (snapshot.buffers[bufferIndex].count - byteOffset) / MemoryLayout<Float>.size
            let count = min(Int(requestedFrames), conversionChunkFrames, available)
            guard count > 0, let input = AVAudioPCMBuffer(pcmFormat: sourceFormat,
                    frameCapacity: AVAudioFrameCount(count)), let destination = input.floatChannelData?[0] else {
                allocationFailed = true
                status.pointee = .endOfStream
                return nil
            }
            let byteCount = count * MemoryLayout<Float>.size
            snapshot.buffers[bufferIndex].withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                _ = memcpy(destination, source.baseAddress!.advanced(by: byteOffset), byteCount)
            }
            input.frameLength = AVAudioFrameCount(count)
            byteOffset += byteCount
            status.pointee = .haveData
            return input
        }
        let estimatedPasses = ceil(Double(actualFrames) * max(1, outputSampleRate / snapshot.sampleRate)
                                  / Double(conversionChunkFrames))
        guard estimatedPasses < Double(Int.max - snapshot.buffers.count - 32) else {
            throw VoiceCaptureError.invalidAudioFormat
        }
        let maximumPasses = Int(estimatedPasses) + snapshot.buffers.count + 32
        var result = Data()
        var emptyPasses = 0
        for _ in 0..<maximumPasses {
            output.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: output, error: &error, withInputFrom: inputBlock)
            if let error { throw error }
            guard !allocationFailed, status != .error else { throw VoiceCaptureError.invalidAudioFormat }
            if output.frameLength > 0, let samples = output.int16ChannelData?[0] {
                result.append(Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size))
                emptyPasses = 0
            } else {
                emptyPasses += 1
            }
            if status == .endOfStream { return result }
            // 没有 noDataNow 输入；连续无输出或超过按输入长度计算的上限均为转换失败。
            guard emptyPasses < 3 else { throw VoiceCaptureError.invalidAudioFormat }
        }
        throw VoiceCaptureError.invalidAudioFormat
    }
}
