import Foundation

/// 所有权、tap 内拷贝、切段与交接共享同一串行边界。
/// 交接发生在完整 buffer 之间，不以 AVAudioTime 对单个 buffer 内的帧再切分。
/// 此队列内绝不能停止引擎或移除 tap（Core Audio 可能同步等待 tap 返回）。
nonisolated final class VoiceCaptureBufferStore: @unchecked Sendable {
    static let backupLimitBytes = 10 * 1024 * 1024
    private static let systemLimitBytes = 3 * 1024 * 1024
    private static let systemLimitBuffers = 50

    struct AudioEvent: Sendable {
        let sessionID: UUID
        let engineID: UUID
        let isFirst: Bool
        let rms: Float
        let durationSeconds: TimeInterval
        let blockSeconds: TimeInterval
        let captureStart: ContinuousClock.Instant
    }

    enum Event: Sendable {
        case audio(AudioEvent)
        case failure(UUID, VoiceCaptureError)
    }

    private final class Capture {
        let sessionID: UUID
        let engineID: UUID
        let sampleRate: Double
        let retainsCompleteRecording: Bool
        let captureStart: ContinuousClock.Instant
        var buffers: [Data] = []
        var bytes = 0
        var segmentBuffers: [Data] = []
        var segmentStart: Int64 = 0
        var endFrame: Int64 = 0

        init(sessionID: UUID, engineID: UUID, sampleRate: Double, retainsCompleteRecording: Bool, captureStart: ContinuousClock.Instant) {
            self.sessionID = sessionID
            self.engineID = engineID
            self.sampleRate = sampleRate
            self.retainsCompleteRecording = retainsCompleteRecording
            self.captureStart = captureStart
        }
    }

    private let queue = DispatchQueue(label: "voiceInput.captureBuffers")
    private var capture: Capture?
    private var systemToken: UUID?
    private var systemBuffers: [Data] = []
    private var systemBytes = 0

    /// 返回旧会话的完整录音或滚动备份；验证失败时不会改动任何缓冲。
    /// systemToken 在同一个串行边界失效，旧系统音频来源的迟到块无法进入新会话。
    func begin(
        sessionID: UUID, engineID: UUID, sampleRate: Double,
        replacing: UUID?, retainsCompleteRecording: Bool, systemToken: UUID = UUID()
    ) throws -> VoiceCaptureSnapshot? {
        try queue.sync {
            guard sampleRate.isFinite, sampleRate > 0 else { throw VoiceCaptureError.invalidAudioFormat }
            var previous: VoiceCaptureSnapshot?
            if let current = capture {
                guard replacing != nil else { throw VoiceCaptureError.alreadyRecording }
                guard replacing == current.sessionID, current.engineID == engineID,
                      current.sampleRate == sampleRate, sessionID != current.sessionID else {
                    throw VoiceCaptureError.ownershipMismatch
                }
                previous = current.retainsCompleteRecording
                    ? snapshot(current, handedOff: true)
                    : VoiceCaptureSnapshot(sessionID: current.sessionID, engineID: current.engineID,
                        buffers: current.segmentBuffers, sampleRate: current.sampleRate,
                        startFrame: current.segmentStart, endFrame: current.endFrame, wasHandedOff: true)
            } else if replacing != nil {
                throw VoiceCaptureError.ownershipMismatch
            }
            capture = Capture(sessionID: sessionID, engineID: engineID, sampleRate: sampleRate,
                              retainsCompleteRecording: retainsCompleteRecording, captureStart: ContinuousClock.now)
            self.systemToken = systemToken
            clearSystemBuffers()
            return previous
        }
    }

    /// producer 必须同步拷贝 tap 的 PCM；封存会等待已经进入这个边界的拷贝完成。
    /// 引擎 generation 检查发生在拷贝之前，旧引擎迟到块不会写进新会话。
    func append(engineID: UUID, sampleRate: Double, pcm producer: () throws -> Data) -> Event? {
        queue.sync {
            guard let current = capture, current.engineID == engineID else { return nil }
            guard sampleRate == current.sampleRate else {
                return .failure(current.sessionID, .invalidAudioFormat)
            }
            let data: Data
            do {
                data = try producer()
            } catch {
                return .failure(current.sessionID, .invalidAudioFormat)
            }
            guard data.count % MemoryLayout<Float>.size == 0 else {
                return .failure(current.sessionID, .invalidAudioFormat)
            }
            guard !data.isEmpty else { return nil }
            let mixed = mixSystemAudio(into: data)
            let isFirst = current.endFrame == 0
            current.buffers.append(mixed)
            current.bytes += mixed.count
            current.segmentBuffers.append(mixed)
            current.endFrame += Int64(mixed.count / MemoryLayout<Float>.size)
            if !current.retainsCompleteRecording {
                trimBackup(current)
            }
            capture = current
            // first_audio 只能在实际存入有效 PCM 后发出，静音的全零 PCM 也算有效。
            let blockSeconds = Double(mixed.count / MemoryLayout<Float>.size) / current.sampleRate
            return .audio(AudioEvent(sessionID: current.sessionID, engineID: engineID,
                                    isFirst: isFirst, rms: VoiceCapturePCM.rms(mixed),
                                    durationSeconds: Double(current.endFrame) / current.sampleRate,
                                    blockSeconds: blockSeconds, captureStart: current.captureStart))
        }
    }

    /// 系统音频只接受与麦克风相同的采样率。不同设备时钟不在这里做猜测性混合。
    func appendSystem(token: UUID, sampleRate: Double, pcm producer: () throws -> Data) {
        queue.sync {
            guard token == systemToken, let current = capture,
                  current.sampleRate == sampleRate,
                  let data = try? producer(), !data.isEmpty,
                  data.count % MemoryLayout<Float>.size == 0 else { return }
            guard data.count <= Self.systemLimitBytes else { return }
            while !systemBuffers.isEmpty &&
                    (systemBuffers.count >= Self.systemLimitBuffers || systemBytes + data.count > Self.systemLimitBytes) {
                systemBytes -= systemBuffers.removeFirst().count
            }
            systemBuffers.append(data)
            systemBytes += data.count
        }
    }

    /// 整段会话返回完整录音；增量会话只返回尚未被 takeSegment 消费的末段，
    /// 避免松键时把前面已经识别过的音频再识别一遍。
    func seal(sessionID: UUID) -> VoiceCaptureSnapshot? {
        queue.sync {
            guard let current = capture, current.sessionID == sessionID else { return nil }
            let result: VoiceCaptureSnapshot
            if current.retainsCompleteRecording {
                result = snapshot(current, handedOff: false)
            } else {
                result = VoiceCaptureSnapshot(sessionID: sessionID, engineID: current.engineID,
                    buffers: current.segmentBuffers, sampleRate: current.sampleRate,
                    startFrame: current.segmentStart, endFrame: current.endFrame, wasHandedOff: false)
            }
            capture = nil
            systemToken = nil
            clearSystemBuffers()
            return result
        }
    }

    func takeSegment(sessionID: UUID) -> VoiceCaptureSnapshot? {
        queue.sync {
            guard let current = capture, current.sessionID == sessionID else { return nil }
            guard current.segmentStart < current.endFrame else { return nil }
            let result = VoiceCaptureSnapshot(sessionID: sessionID, engineID: current.engineID,
                buffers: current.segmentBuffers, sampleRate: current.sampleRate,
                startFrame: current.segmentStart, endFrame: current.endFrame, wasHandedOff: false)
            current.segmentBuffers = []
            current.segmentStart = current.endFrame
            capture = current
            return result
        }
    }

    @discardableResult
    func cancel(sessionID: UUID) -> Bool {
        queue.sync {
            guard capture?.sessionID == sessionID else { return false }
            capture = nil
            systemToken = nil
            clearSystemBuffers()
            return true
        }
    }

    func hasAudio(sessionID: UUID, engineID: UUID) -> Bool {
        queue.sync {
            capture?.sessionID == sessionID && capture?.engineID == engineID && (capture?.endFrame ?? 0) > 0
        }
    }

    private func snapshot(_ current: Capture, handedOff: Bool) -> VoiceCaptureSnapshot {
        VoiceCaptureSnapshot(sessionID: current.sessionID, engineID: current.engineID,
            buffers: current.buffers, sampleRate: current.sampleRate,
            startFrame: current.endFrame - Int64(current.bytes / MemoryLayout<Float>.size),
            endFrame: current.endFrame, wasHandedOff: handedOff)
    }

    private func trimBackup(_ current: Capture) {
        while current.bytes > Self.backupLimitBytes, let first = current.buffers.first {
            let excess = current.bytes - Self.backupLimitBytes
            if first.count <= excess {
                current.buffers.removeFirst()
                current.bytes -= first.count
            } else {
                current.buffers[0] = Data(first.dropFirst(excess))
                current.bytes -= excess
            }
        }
    }

    private func clearSystemBuffers() {
        systemBuffers = []
        systemBytes = 0
    }

    private func mixSystemAudio(into microphone: Data) -> Data {
        guard !systemBuffers.isEmpty else { return microphone }
        var result = microphone
        var offset = 0
        result.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
            while offset < output.count, let first = systemBuffers.first {
                let count = min(first.count, output.count - offset)
                first.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                    for byte in stride(from: 0, to: count, by: MemoryLayout<Float>.size) {
                        let mic = output.loadUnaligned(fromByteOffset: offset + byte, as: Float.self)
                        let system = input.loadUnaligned(fromByteOffset: byte, as: Float.self)
                        output.storeBytes(of: (mic + system) * 0.5, toByteOffset: offset + byte, as: Float.self)
                    }
                }
                systemBuffers.removeFirst()
                systemBytes -= count
                if count < first.count {
                    systemBuffers.insert(Data(first.dropFirst(count)), at: 0)
                }
                offset += count
            }
        }
        return result
    }
}
