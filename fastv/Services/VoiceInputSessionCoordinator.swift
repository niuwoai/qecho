import Foundation

@MainActor
final class VoiceCaptureSession {
    enum Phase { case starting, recording, tail, processing, finished, cancelled, failed }
    let id: UUID
    let retainsCompleteRecording: Bool
    let timing: VoiceStageTiming?
    private(set) var phase: Phase = .starting
    private(set) var didReceiveAudio = false
    private(set) var snapshot: VoiceCaptureSnapshot?
    private(set) var failure: Error?
    fileprivate var readyTask: Task<Void, Never>?
    fileprivate var releaseTail = VoiceReleaseTail()
    fileprivate(set) var captureTask: Task<VoiceCaptureSnapshot?, Never>?

    init(id: UUID = UUID(), retainsCompleteRecording: Bool, timing: VoiceStageTiming? = nil) {
        self.timing = timing
        self.id = id
        self.retainsCompleteRecording = retainsCompleteRecording
    }

    fileprivate func markReady() {
        timing?.elapsed(.firstFrame, since: timing?.start ?? VoiceStageTiming.now)
        didReceiveAudio = true
        if phase == .starting { phase = .recording }
        readyTask?.cancel()
    }

    fileprivate func seal(_ value: VoiceCaptureSnapshot?) {
        timing?.sealed()
        if let value, value.sampleRate > 0 { timing?.add(.audio, seconds: Double(value.endFrame) / value.sampleRate) }
        snapshot = value
        phase = .processing
        readyTask?.cancel()
    }

    fileprivate func fail(_ error: Error) {
        failure = error
        phase = .failed
        readyTask?.cancel()
        captureTask?.cancel()
    }

    fileprivate func beginTail() { timing?.release(); phase = .tail; readyTask?.cancel() }
    fileprivate func complete() { if phase != .cancelled && phase != .failed { phase = .finished } }
    fileprivate func cancel() { phase = .cancelled; readyTask?.cancel(); captureTask?.cancel() }
}

/// 采集控制不等待转写；已结束的处理只能持有自己的不可变快照。
@MainActor
final class VoiceInputSessionCoordinator {
    private(set) var active: VoiceCaptureSession?
    private(set) var latestSessionID: UUID?
    var onReady: ((VoiceCaptureSession) -> Void)?
    var onLevel: ((VoiceCaptureSession, Float, TimeInterval) -> Void)?
    var onFailure: ((VoiceCaptureSession, Error) -> Void)?

    private let source: any VoiceCaptureSource
    private let firstFrameTimeout: TimeInterval
    private let clock: () -> Double
    private let waitForTail: (TimeInterval) async -> Void
    private let waitForFirstFrame: (TimeInterval) async -> Void

    /// 首帧等待放宽到 10 秒：蓝牙麦克风或系统音频路由慢时，宁可多等也不整次无输出。
    init(source: any VoiceCaptureSource, firstFrameTimeout: TimeInterval = 10,
         clock: @escaping () -> Double = { VoiceStageTiming.now },
         waitForTail: @escaping (TimeInterval) async -> Void = VoiceInputSessionCoordinator.sleep,
         waitForFirstFrame: @escaping (TimeInterval) async -> Void = VoiceInputSessionCoordinator.sleep) {
        self.source = source
        self.clock = clock
        self.firstFrameTimeout = firstFrameTimeout
        self.waitForTail = waitForTail
        self.waitForFirstFrame = waitForFirstFrame
        source.onFirstAudioBuffer = { [weak self] id in self?.receivedFirstBuffer(id) }
        source.onSessionAudioData = { [weak self] id, level, blockSeconds in
            guard let self, let session = self.active, session.id == id,
                  session.phase == .recording || session.phase == .tail else { return }
            self.onLevel?(session, level, blockSeconds)
            if session.releaseTail.observe(level: level, seconds: blockSeconds, at: self.clock()),
               session.phase == .tail {
                // Wake only the tail timer. Normal ownership, handoff and seal
                // checks below still apply and the current block is retained.
                session.captureTask?.cancel()
            }
        }
        source.onCaptureFailure = { [weak self] id, error in
            guard let self, let session = self.active, session.id == id else { return }
            self.fail(session, error: error)
        }
    }

    private static func sleep(_ seconds: TimeInterval) async {
        guard seconds > 0 else { return }
        // 取消用于唤醒已经交接的尾缓冲；停止硬件前还必须校验会话归属。
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func start(_ session: VoiceCaptureSession) throws {
        let previous = active
        guard previous == nil || previous?.phase == .tail else { throw VoiceCaptureError.alreadyRecording }
        let previousLatest = latestSessionID
        active = session
        latestSessionID = session.id
        do {
            let oldSnapshot = try source.beginCapture(sessionID: session.id, replacing: previous?.id,
                retainsCompleteRecording: session.retainsCompleteRecording)
            if let previous {
                guard let oldSnapshot, oldSnapshot.sessionID == previous.id else {
                    throw VoiceCaptureError.ownershipMismatch
                }
                previous.seal(oldSnapshot)
                previous.captureTask?.cancel()
            }
            if !session.didReceiveAudio {
                session.readyTask = Task { @MainActor [weak self, weak session] in
                    guard let self, let session else { return }
                    await self.waitForFirstFrame(self.firstFrameTimeout)
                    guard !Task.isCancelled, self.active === session,
                          session.phase == .starting, !session.didReceiveAudio else { return }
                    self.fail(session, error: VoiceCaptureError.firstBufferTimedOut)
                }
            }
        } catch {
            source.cancelCapture(sessionID: session.id)
            session.fail(error)
            active = previous
            latestSessionID = previousLatest
            throw error
        }
    }

    /// 必须在物理释放回调内同步调用，不能先创建 Task 再读取 active。
    func releaseActive(tailBuffer: TimeInterval, silenceThreshold: Float = 0) -> VoiceCaptureSession? {
        guard let session = active,
              session.phase == .starting || session.phase == .recording else { return nil }
        session.beginTail()
        session.releaseTail.begin(wait: tailBuffer, threshold: silenceThreshold, at: clock())
        session.captureTask = Task { @MainActor [weak self, session] in
            guard let self else { return nil }
            await self.waitForTail(tailBuffer)
            guard session.phase != .cancelled && session.phase != .failed else { return nil }
            if let snapshot = session.snapshot { return snapshot }
            guard self.active === session, session.phase == .tail else { return nil }
            let snapshot = self.source.sealCapture(sessionID: session.id)
            session.seal(snapshot)
            self.active = nil
            return snapshot
        }
        return session
    }

    func takeSegment(for session: VoiceCaptureSession) -> VoiceCaptureSnapshot? {
        guard active === session, session.phase == .recording else { return nil }
        return source.takeSegment(sessionID: session.id)
    }

    func ownsPresentation(_ session: VoiceCaptureSession) -> Bool { latestSessionID == session.id }
    func ownsCapture(_ session: VoiceCaptureSession) -> Bool { active === session && session.phase == .recording }
    func complete(_ session: VoiceCaptureSession) { session.complete() }

    func cancel(_ session: VoiceCaptureSession) {
        session.cancel()
        source.cancelCapture(sessionID: session.id)
        if active === session { active = nil }
    }

    private func receivedFirstBuffer(_ id: UUID) {
        guard let session = active, session.id == id,
              session.phase == .starting || session.phase == .tail else { return }
        let shouldPresent = session.phase == .starting
        session.markReady()
        if shouldPresent { onReady?(session) }
    }

    private func fail(_ session: VoiceCaptureSession, error: Error) {
        session.fail(error)
        source.cancelCapture(sessionID: session.id)
        if active === session { active = nil }
        onFailure?(session, error)
    }
}
