import Foundation
import Testing
@testable import musetype

@Suite("VoiceCaptureBufferStore")
nonisolated struct VoiceCaptureBufferStoreTests {
    private func pcm(_ samples: [Float]) -> Data {
        samples.withUnsafeBytes { Data($0) }
    }

    private func checkLength(_ snapshot: VoiceCaptureSnapshot) {
        #expect(snapshot.buffers.reduce(0) { $0 + $1.count } == Int(snapshot.frameCount) * MemoryLayout<Float>.size)
    }

    @Test("增量会话交接时，旧会话只带走未消费的末段")
    func incrementalHandoffReturnsOnlyTail() throws {
        let store = VoiceCaptureBufferStore()
        let a = UUID(), b = UUID(), engine = UUID()
        _ = try store.begin(sessionID: a, engineID: engine, sampleRate: 16_000,
                            replacing: nil, retainsCompleteRecording: false)
        _ = store.append(engineID: engine, sampleRate: 16_000) { pcm([0.1, 0.2]) }
        _ = store.takeSegment(sessionID: a)
        _ = store.append(engineID: engine, sampleRate: 16_000) { pcm([0.3]) }
        let tail = try #require(try store.begin(sessionID: b, engineID: engine, sampleRate: 16_000,
                                                replacing: a, retainsCompleteRecording: false))
        #expect(tail.sessionID == a)
        #expect(tail.wasHandedOff)
        #expect(tail.buffers == [pcm([0.3])])
        #expect(tail.startFrame == 2)
        checkLength(tail)
    }

    @Test("连续交接在相同引擎保留 A，B 从空缓冲开始")
    func handoffKeepsOldRecording() throws {
        let store = VoiceCaptureBufferStore()
        let a = UUID(), b = UUID(), engine = UUID()
        _ = try store.begin(sessionID: a, engineID: engine, sampleRate: 48_000,
                            replacing: nil, retainsCompleteRecording: true)
        let aData = pcm([0.1, 0.2, 0.3])
        _ = store.append(engineID: engine, sampleRate: 48_000) { aData }
        let aSnapshot = try #require(try store.begin(sessionID: b, engineID: engine, sampleRate: 48_000,
                                                replacing: a, retainsCompleteRecording: true))
        #expect(aSnapshot.sessionID == a)
        #expect(aSnapshot.engineID == engine)
        #expect(aSnapshot.wasHandedOff)
        #expect(aSnapshot.buffers == [aData])
        #expect(aSnapshot.startFrame == 0)
        #expect(aSnapshot.endFrame == 3)
        let bData = pcm([0.4, 0.5])
        let event = store.append(engineID: engine, sampleRate: 48_000) { bData }
        guard case .audio(let audio) = event else { Issue.record("缺少 B 首帧事件"); return }
        #expect(audio.sessionID == b)
        #expect(audio.isFirst)
        let bSnapshot = try #require(store.seal(sessionID: b))
        #expect(bSnapshot.buffers == [bData])
        #expect(bSnapshot.startFrame == 0)
        #expect(bSnapshot.endFrame == 2)
        #expect(!bSnapshot.wasHandedOff)
        checkLength(aSnapshot)
        checkLength(bSnapshot)
    }

    @Test("旧会话的 seal/cancel/take 和错误交接都不影响 B")
    func staleOwnershipIsHarmless() throws {
        let store = VoiceCaptureBufferStore()
        let a = UUID(), b = UUID(), engine = UUID()
        _ = try store.begin(sessionID: a, engineID: engine, sampleRate: 16_000,
                            replacing: nil, retainsCompleteRecording: true)
        _ = try store.begin(sessionID: b, engineID: engine, sampleRate: 16_000,
                            replacing: a, retainsCompleteRecording: true)
        #expect(store.seal(sessionID: a) == nil)
        #expect(!store.cancel(sessionID: a))
        #expect(store.takeSegment(sessionID: a) == nil)
        #expect(throws: VoiceCaptureError.ownershipMismatch) {
            try store.begin(sessionID: UUID(), engineID: engine, sampleRate: 16_000,
                            replacing: a, retainsCompleteRecording: true)
        }
        #expect(throws: VoiceCaptureError.alreadyRecording) {
            try store.begin(sessionID: UUID(), engineID: engine, sampleRate: 16_000,
                            replacing: nil, retainsCompleteRecording: true)
        }
        _ = store.append(engineID: engine, sampleRate: 16_000) { pcm([0.7]) }
        #expect(store.seal(sessionID: b)?.frameCount == 1)
    }

    @Test("冷启动后的旧引擎迟到块在拷贝前被拒绝")
    func staleGenerationCannotWrite() throws {
        let store = VoiceCaptureBufferStore()
        let a = UUID(), b = UUID(), oldEngine = UUID(), newEngine = UUID()
        _ = try store.begin(sessionID: a, engineID: oldEngine, sampleRate: 48_000,
                            replacing: nil, retainsCompleteRecording: true)
        #expect(store.cancel(sessionID: a))
        _ = try store.begin(sessionID: b, engineID: newEngine, sampleRate: 16_000,
                            replacing: nil, retainsCompleteRecording: true)
        let stale = store.append(engineID: oldEngine, sampleRate: 48_000) {
            Issue.record("不应拷贝旧引擎的数据")
            return pcm([1])
        }
        #expect(stale == nil)
        _ = store.append(engineID: newEngine, sampleRate: 16_000) { pcm([0.2]) }
        let result = try #require(store.seal(sessionID: b))
        #expect(result.sampleRate == 16_000)
        #expect(result.buffers == [pcm([0.2])])
    }

    @Test("连续切段与尾段无重复、无空洞，整段仍完整")
    func segmentRangesCoverRecording() throws {
        let store = VoiceCaptureBufferStore()
        let session = UUID(), engine = UUID()
        _ = try store.begin(sessionID: session, engineID: engine, sampleRate: 48_000,
                            replacing: nil, retainsCompleteRecording: true)
        #expect(store.takeSegment(sessionID: session) == nil)
        let chunks = [pcm([1, 2]), pcm([3]), pcm([4, 5, 6])]
        _ = store.append(engineID: engine, sampleRate: 48_000) { chunks[0] }
        let first = try #require(store.takeSegment(sessionID: session))
        #expect(store.takeSegment(sessionID: session) == nil)
        _ = store.append(engineID: engine, sampleRate: 48_000) { chunks[1] }
        let second = try #require(store.takeSegment(sessionID: session))
        _ = store.append(engineID: engine, sampleRate: 48_000) { chunks[2] }
        let tail = try #require(store.takeSegment(sessionID: session))
        let full = try #require(store.seal(sessionID: session))
        #expect(first.startFrame == 0)
        #expect(first.endFrame == second.startFrame)
        #expect(second.endFrame == tail.startFrame)
        #expect(tail.endFrame == full.endFrame)
        #expect(first.buffers + second.buffers + tail.buffers == full.buffers)
        #expect(full.buffers == chunks)
        for snapshot in [first, second, tail, full] { checkLength(snapshot) }
    }

    @Test("非空全零 PCM 产生首帧；空与畸形 PCM 不产生首帧")
    func firstAudioRequiresStoredFrames() throws {
        let store = VoiceCaptureBufferStore()
        let session = UUID(), engine = UUID()
        _ = try store.begin(sessionID: session, engineID: engine, sampleRate: 16_000,
                            replacing: nil, retainsCompleteRecording: true)
        #expect(store.append(engineID: engine, sampleRate: 16_000) { Data() } == nil)
        guard case .failure(let failedID, .invalidAudioFormat) = store.append(engineID: engine, sampleRate: 16_000,
            pcm: { Data([0, 1, 2]) }) else { Issue.record("畸形 PCM 应失败"); return }
        #expect(failedID == session)
        #expect(!store.hasAudio(sessionID: session, engineID: engine))
        guard case .audio(let first) = store.append(engineID: engine, sampleRate: 16_000,
            pcm: { pcm([0, 0]) }) else { Issue.record("静音也应产生首帧"); return }
        #expect(first.sessionID == session)
        #expect(first.engineID == engine)
        #expect(first.isFirst)
        #expect(first.rms == 0)
        #expect(store.hasAudio(sessionID: session, engineID: engine))
        guard case .audio(let next) = store.append(engineID: engine, sampleRate: 16_000,
            pcm: { pcm([0]) }) else { Issue.record("缺少后续事件"); return }
        #expect(!next.isFirst)
    }

    @Test("封存等待已进入采集边界的 PCM 拷贝完成")
    func sealDrainsEnteredCopy() throws {
        let store = VoiceCaptureBufferStore()
        let session = UUID(), engine = UUID()
        _ = try store.begin(sessionID: session, engineID: engine, sampleRate: 16_000,
                            replacing: nil, retainsCompleteRecording: true)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let data = pcm([0.1, 0.2])
        DispatchQueue.global().async {
            _ = store.append(engineID: engine, sampleRate: 16_000) {
                entered.signal()
                _ = release.wait(timeout: .now() + 5)
                return data
            }
            finished.signal()
        }
        #expect(entered.wait(timeout: .now() + 5) == .success)
        // 封存线程与拷贝线程并行；release 不依赖封存完成，避免测试自身形成互等。
        DispatchQueue.global().async { release.signal() }
        let result = try #require(store.seal(sessionID: session))
        #expect(finished.wait(timeout: .now() + 5) == .success)
        #expect(result.buffers == [data])
        checkLength(result)
    }

    @Test("增量会话封存只返回未消费的末段，不重复已识别音频")
    func incrementalSealReturnsOnlyUnconsumedTail() throws {
        let store = VoiceCaptureBufferStore()
        let session = UUID(), engine = UUID()
        _ = try store.begin(sessionID: session, engineID: engine, sampleRate: 48_000,
                            replacing: nil, retainsCompleteRecording: false)
        let chunk = Data(repeating: 0, count: 4 * 1024 * 1024)
        for _ in 0..<3 { _ = store.append(engineID: engine, sampleRate: 48_000) { chunk } }
        let segment = try #require(store.takeSegment(sessionID: session))
        _ = store.append(engineID: engine, sampleRate: 48_000) { chunk }
        let tail = try #require(store.seal(sessionID: session))
        #expect(segment.frameCount * 4 == 12 * 1024 * 1024)
        #expect(tail.frameCount * 4 == 4 * 1024 * 1024)
        #expect(tail.startFrame == segment.endFrame)
        checkLength(tail)
    }

    @Test("增量会话已取走全部音频时，封存返回空末段")
    func incrementalSealCanBeEmpty() throws {
        let store = VoiceCaptureBufferStore()
        let session = UUID(), engine = UUID()
        _ = try store.begin(sessionID: session, engineID: engine, sampleRate: 16_000,
                            replacing: nil, retainsCompleteRecording: false)
        _ = store.append(engineID: engine, sampleRate: 16_000) { pcm([0.1, 0.2]) }
        _ = store.takeSegment(sessionID: session)
        let tail = try #require(store.seal(sessionID: session))
        #expect(tail.frameCount == 0)
        #expect(tail.buffers.isEmpty)
    }

    @Test("完整录音超过 10MiB 仍保留最早的数据")
    func completeRecordingIsNotTrimmed() throws {
        let store = VoiceCaptureBufferStore()
        let session = UUID(), engine = UUID()
        _ = try store.begin(sessionID: session, engineID: engine, sampleRate: 48_000,
                            replacing: nil, retainsCompleteRecording: true)
        let chunk = Data(repeating: 0, count: 4 * 1024 * 1024)
        for _ in 0..<3 { _ = store.append(engineID: engine, sampleRate: 48_000) { chunk } }
        let snapshot = try #require(store.seal(sessionID: session))
        #expect(snapshot.startFrame == 0)
        #expect(snapshot.frameCount * 4 == 12 * 1024 * 1024)
        checkLength(snapshot)
    }

    @Test("交接使旧系统音频 token 立即失效，即使麦克风引擎不变")
    func systemAudioIsScopedToCaptureBoundary() throws {
        let store = VoiceCaptureBufferStore()
        let a = UUID(), b = UUID(), engine = UUID()
        let tokenA = UUID(), tokenB = UUID()
        _ = try store.begin(sessionID: a, engineID: engine, sampleRate: 48_000,
                            replacing: nil, retainsCompleteRecording: true, systemToken: tokenA)
        store.appendSystem(token: tokenA, sampleRate: 48_000) { pcm([1, 1]) }
        _ = try store.begin(sessionID: b, engineID: engine, sampleRate: 48_000,
                            replacing: a, retainsCompleteRecording: true, systemToken: tokenB)
        // 旧引擎/tap 在交接瞬间仍可能回调，但 token 已失效且缓冲已清空。
        store.appendSystem(token: tokenA, sampleRate: 48_000) {
            Issue.record("不应拷贝旧系统音频")
            return pcm([1, 1])
        }
        store.appendSystem(token: tokenB, sampleRate: 48_000) { pcm([3, 3]) }
        _ = store.append(engineID: engine, sampleRate: 48_000) { pcm([0, 0]) }
        #expect(store.seal(sessionID: b)?.buffers == [pcm([1.5, 1.5])])
    }
}
