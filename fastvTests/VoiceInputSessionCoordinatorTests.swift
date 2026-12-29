import Foundation
import Testing
@testable import musetype

@MainActor
private final class FakeCaptureSource: VoiceCaptureSource {
    var onFirstAudioBuffer: ((UUID) -> Void)?
    var onSessionAudioData: ((UUID, Float, TimeInterval) -> Void)?
    var onCaptureFailure: ((UUID, VoiceCaptureError) -> Void)?

    var activeID: UUID?
    var beginCalls: [(UUID, UUID?)] = []
    var cancelCalls: [UUID] = []
    var sealedCount = 0

    func beginCapture(sessionID: UUID, replacing previous: UUID?, retainsCompleteRecording: Bool) throws -> VoiceCaptureSnapshot? {
        beginCalls.append((sessionID, previous))
        if let previous, previous != activeID { throw VoiceCaptureError.ownershipMismatch }
        if previous == nil, activeID != nil { throw VoiceCaptureError.alreadyRecording }
        let old = activeID
        activeID = sessionID
        guard let old, old != sessionID else { return nil }
        sealedCount += 1
        return VoiceCaptureSnapshot(sessionID: old, engineID: UUID(), buffers: [Data([1, 2])],
                                    sampleRate: 16000, startFrame: 0, endFrame: 1600, wasHandedOff: true)
    }

    func sealCapture(sessionID: UUID) -> VoiceCaptureSnapshot? {
        guard sessionID == activeID else { return nil }
        activeID = nil
        return VoiceCaptureSnapshot(sessionID: sessionID, engineID: UUID(), buffers: [Data([1, 2])],
                                    sampleRate: 16000, startFrame: 0, endFrame: 1600, wasHandedOff: false)
    }

    func takeSegment(sessionID: UUID) -> VoiceCaptureSnapshot? { nil }

    func cancelCapture(sessionID: UUID) {
        cancelCalls.append(sessionID)
        if activeID == sessionID { activeID = nil }
    }
}

@MainActor
private final class ManualGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func openGate() {
        opened = true
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }
}

@Suite("录音会话交接")
@MainActor
struct VoiceInputSessionCoordinatorTests {

    @Test("收到最后一块后唤醒等待，仍由原会话封存一次")
    func earlyWakeSealsCurrentCapture() async throws {
        let source = FakeCaptureSource()
        var now = 0.95
        let coordinator = VoiceInputSessionCoordinator(source: source, clock: { now })
        let session = VoiceCaptureSession(retainsCompleteRecording: true)
        try coordinator.start(session)
        source.onFirstAudioBuffer?(session.id)
        source.onSessionAudioData?(session.id, 0.12, 0.1)
        now = 1
        _ = coordinator.releaseActive(tailBuffer: 0.3, silenceThreshold: 0.01)
        let timer = try #require(session.captureTask)
        for time in [1.05, 1.15] {
            now = time
            source.onSessionAudioData?(session.id, 0.002, 0.1)
            #expect(!timer.isCancelled)
        }
        now = 1.25
        source.onSessionAudioData?(UUID(), 0.002, 0.1)
        #expect(!timer.isCancelled)
        source.onSessionAudioData?(session.id, 0.002, 0.1)
        #expect(timer.isCancelled)
        let result = await timer.value
        #expect(result?.sessionID == session.id)
        #expect(coordinator.active == nil)
        #expect(session.phase == .processing)
    }

    private func makeCoordinator(_ source: FakeCaptureSource, timeout: TimeInterval = 2) -> VoiceInputSessionCoordinator {
        VoiceInputSessionCoordinator(source: source, firstFrameTimeout: timeout,
                                     waitForTail: { _ in }, waitForFirstFrame: { _ in })
    }

    @Test("上一轮尾缓冲期间开始下一轮：旧会话被封存，新会话立即取得采集")
    func handoffKeepsOldSnapshotAndStartsNewCapture() async throws {
        let source = FakeCaptureSource()
        let coordinator = makeCoordinator(source)
        let a = VoiceCaptureSession(retainsCompleteRecording: true)
        try coordinator.start(a)
        source.onFirstAudioBuffer?(a.id)
        #expect(coordinator.ownsCapture(a))

        let released = coordinator.releaseActive(tailBuffer: 10)
        #expect(released === a)
        #expect(a.phase == .tail)

        let b = VoiceCaptureSession(retainsCompleteRecording: true)
        try coordinator.start(b)
        #expect(coordinator.active === b)
        #expect(a.phase == .processing)
        #expect(a.snapshot?.wasHandedOff == true)
        #expect(source.activeID == b.id)
        #expect(source.cancelCalls.isEmpty)
        #expect(!coordinator.ownsPresentation(a))
        #expect(coordinator.ownsPresentation(b))
    }

    @Test("旧会话的尾缓冲被交接后，旧停止不会作用于新会话")
    func staleSessionCannotStopLatest() async throws {
        let source = FakeCaptureSource()
        let gate = ManualGate()
        let coordinator = VoiceInputSessionCoordinator(source: source, firstFrameTimeout: 2,
                                                       waitForTail: { _ in await gate.wait() },
                                                       waitForFirstFrame: { _ in })
        let a = VoiceCaptureSession(retainsCompleteRecording: true)
        try coordinator.start(a)
        source.onFirstAudioBuffer?(a.id)
        _ = coordinator.releaseActive(tailBuffer: 10)
        let b = VoiceCaptureSession(retainsCompleteRecording: true)
        try coordinator.start(b)
        source.onFirstAudioBuffer?(b.id)
        #expect(source.activeID == b.id)

        await gate.openGate()
        await a.captureTask?.value
        #expect(source.activeID == b.id)
        #expect(coordinator.active === b)
        #expect(b.phase != .cancelled)
    }

    @Test("短首帧等待期间会话保持 starting，不被误判失败")
    func firstFrameTimeoutIsGenerous() async throws {
        let source = FakeCaptureSource()
        var failures: [Error] = []
        let coordinator = VoiceInputSessionCoordinator(source: source, firstFrameTimeout: 5,
                                                       waitForTail: { _ in },
                                                       waitForFirstFrame: { _ in try? await Task.sleep(nanoseconds: 3_000_000_000) })
        coordinator.onFailure = { _, error in failures.append(error) }
        let session = VoiceCaptureSession(retainsCompleteRecording: true)
        try coordinator.start(session)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(session.phase == .starting)
        #expect(failures.isEmpty)
        source.onFirstAudioBuffer?(session.id)
        #expect(session.phase == .recording)
    }

    @Test("首帧到达后进入录音态并只回调一次")
    func firstBufferMarksReadyOnce() throws {
        let source = FakeCaptureSource()
        let coordinator = makeCoordinator(source)
        var readyCount = 0
        coordinator.onReady = { _ in readyCount += 1 }
        let a = VoiceCaptureSession(retainsCompleteRecording: true)
        try coordinator.start(a)
        source.onFirstAudioBuffer?(a.id)
        source.onFirstAudioBuffer?(a.id)
        #expect(a.phase == .recording)
        #expect(readyCount == 1)
    }
}
