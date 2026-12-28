import Foundation
import AVFoundation
import Combine
import CoreAudio
import OSLog

/// 每次按键才启动采集；同步交接可复用当前物理引擎，没有常驻麦克风或预录。
@MainActor
class VoiceInputService: ObservableObject, VoiceCaptureSource {
    static let shared = VoiceInputService()
    private nonisolated static let logger = Logger(subsystem: "im.qecho.capture", category: "VoiceInput")
    /// 首帧等待与协调器保持一致：慢设备（蓝牙唤醒、系统音频路由）宁可多等，也不整次无输出。
    private static let firstBufferTimeout: Duration = .seconds(10)

    @Published private(set) var isRecording = false
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var recordingDuration: TimeInterval = 0
    @Published private(set) var isSystemAudioAvailable = false
    @Published private(set) var systemAudioStatus = ""

    var onFirstAudioBuffer: ((UUID) -> Void)?
    var onSessionAudioData: ((UUID, Float, TimeInterval) -> Void)?
    var onCaptureFailure: ((UUID, VoiceCaptureError) -> Void)?

    // 兼容旧调用方；新的会话协调只使用上方带 sessionID 的回调。
    var onAudioData: ((Float) -> Void)?
    var onSegmentReady: ((Data, TimeInterval, TimeInterval) -> Void)?
    var onConvertedAudioData: ((Data) -> Void)?

    private nonisolated let buffers = VoiceCaptureBufferStore()
    private var microphone: EngineResources?
    private var systemAudio: EngineResources?
    private var sessionID: UUID?
    private var engineID: UUID?
    private var sampleRate: Double = 0
    private var segmentEndSeconds: TimeInterval = 0
    private var firstBufferWatch: Task<Void, Never>?
    private var systemStartup: Task<Void, Never>?

    private init() {}

    /// 资源只在控制边界停止；任何 PCM 队列/锁内都不能调用 stop/removeTap。
    nonisolated final class EngineResources: @unchecked Sendable {
        let engine: AVAudioEngine
        var tapInstalled = false
        private let removeTapAction: @Sendable (AVAudioEngine) -> Void

        init(
            engine: AVAudioEngine,
            removeTapAction: @escaping @Sendable (AVAudioEngine) -> Void = { $0.inputNode.removeTap(onBus: 0) }
        ) {
            self.engine = engine
            self.removeTapAction = removeTapAction
        }

        func stop() {
            engine.stop()
            if tapInstalled {
                removeTapAction(engine)
                tapInstalled = false
            }
        }
    }

    func beginCapture(
        sessionID newID: UUID, replacing previousID: UUID?,
        retainsCompleteRecording: Bool
    ) throws -> VoiceCaptureSnapshot? {
        if let current = sessionID {
            guard previousID != nil else { throw VoiceCaptureError.alreadyRecording }
            guard current == previousID, newID != current,
                  let generation = engineID, microphone != nil else {
                throw VoiceCaptureError.ownershipMismatch
            }
            // 封存 A 与重置 B 是一个串行操作；麦克风物理引擎与 tap 都不动。
            // 系统音频 token 在同一边界失效，旧来源迟到的块不能混入 B。
            let nextSystemToken = UUID()
            let previous = try buffers.begin(sessionID: newID, engineID: generation,
                sampleRate: sampleRate, replacing: previousID,
                retainsCompleteRecording: retainsCompleteRecording,
                systemToken: nextSystemToken)
            // 系统音频是可选旁路，换会话时重建。
            systemStartup?.cancel()
            systemStartup = nil
            systemAudio?.stop()
            systemAudio = nil
            sessionID = newID
            resetSessionPresentation()
            watchFirstBuffer(sessionID: newID, engineID: generation)
            deferSystemAudio(sessionID: newID, engineID: generation, systemToken: nextSystemToken)
            return previous
        }
        guard previousID == nil else { throw VoiceCaptureError.ownershipMismatch }
        try requireMicrophonePermission()
        configureAudioSessionForBluetooth()

        let generation = UUID()
        let systemToken = UUID()
        let resource = EngineResources(engine: AVAudioEngine())
        let input = resource.engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
            resource.stop()
            deactivateAudioSession()
            throw VoiceCaptureError.invalidAudioFormat
        }
        do {
            _ = try buffers.begin(sessionID: newID, engineID: generation,
                sampleRate: format.sampleRate, replacing: nil,
                retainsCompleteRecording: retainsCompleteRecording,
                systemToken: systemToken)
            sessionID = newID
            engineID = generation
            sampleRate = format.sampleRate
            microphone = resource
            resetSessionPresentation()
            let store = buffers
            try FastVAudioTapBridge.installTap(
                on: input,
                bus: 0,
                bufferSize: Self.inputBufferSize(for: format, isBluetooth: Self.isBluetoothDevice()),
                format: format
            ) { [weak self] buffer, _ in
                // 在 tap 返回前进入同一边界并完成拷贝，绝不把 AVAudioPCMBuffer 送到异步任务。
                let event = store.append(engineID: generation, sampleRate: buffer.format.sampleRate) {
                    try VoiceCapturePCM.copyMono(buffer)
                }
                guard let event else { return }
                Task { @MainActor [weak self] in
                    self?.receive(event, engineID: generation)
                }
            }
            resource.tapInstalled = true
            try resource.engine.start()
            isRecording = true
            watchFirstBuffer(sessionID: newID, engineID: generation)
            // 麦克风已启动后才枚举/初始化 BlackHole，不占用首帧启动路径。
            deferSystemAudio(sessionID: newID, engineID: generation, systemToken: systemToken)
            return nil
        } catch {
            // 本方法没有 await，清理的始终是这次冷启动创建的资源。
            resource.stop()
            if sessionID == newID, engineID == generation {
                buffers.cancel(sessionID: newID)
                microphone = nil
                sessionID = nil
                engineID = nil
                isRecording = false
                deactivateAudioSession()
            }
            throw error
        }
    }

    func sealCapture(sessionID requestedID: UUID) -> VoiceCaptureSnapshot? {
        guard sessionID == requestedID else { return nil }
        // 先让已进入 tap 的回调完成，再在缓冲串行边界封存。
        // stop/removeTap 不持有缓冲队列；否则会与同步 tap 形成互等。
        stopPhysicalCapture()
        let snapshot = buffers.seal(sessionID: requestedID)
        finishSession()
        return snapshot
    }

    func takeSegment(sessionID requestedID: UUID) -> VoiceCaptureSnapshot? {
        guard sessionID == requestedID else { return nil }
        let snapshot = buffers.takeSegment(sessionID: requestedID)
        if let snapshot {
            segmentEndSeconds = Double(snapshot.endFrame) / snapshot.sampleRate
        }
        return snapshot
    }

    func cancelCapture(sessionID requestedID: UUID) {
        guard sessionID == requestedID else { return }
        stopPhysicalCapture()
        buffers.cancel(sessionID: requestedID)
        finishSession()
    }

    /// 转码只消费不可变快照，A 转码过程中启动 B 不会改变 A 的格式或回调。
    nonisolated static func recording(from snapshot: VoiceCaptureSnapshot, timing: VoiceStageTiming? = nil) async throws -> VoiceRecording? {
        let started = VoiceStageTiming.now
        defer { timing?.elapsed(.prepare, since: started) }
        let data = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try VoiceCapturePCM.convert(snapshot)
        }.value
        guard let data else { return nil }
        return await MainActor.run {
            VoiceRecording(pcmData: data, sampleRate: VoiceCapturePCM.outputSampleRate, channelCount: 1)
        }
    }

    private func receive(_ event: VoiceCaptureBufferStore.Event, engineID generation: UUID) {
        guard engineID == generation, isRecording else { return }
        switch event {
        case .audio(let audio):
            guard sessionID == audio.sessionID else { return }
            recordingDuration = audio.durationSeconds
            if audio.rms > 0.0001 {
                audioLevel = min(max((log10(max(audio.rms, 0.001)) + 3) / 2.7, 0.05), 1)
            } else {
                audioLevel = 0.05
            }
            if audio.isFirst {
                firstBufferWatch?.cancel()
                firstBufferWatch = nil
                let interval = audio.captureStart.duration(to: .now).components
                let elapsed = interval.seconds * 1000 + interval.attoseconds / 1_000_000_000_000
                print("[VoiceCapture] event=first_frame session_id=\(audio.sessionID) sample_rate=\(self.sampleRate) frames=\(Int(audio.blockSeconds * self.sampleRate)) latency_ms=\(Int(elapsed))")
                onFirstAudioBuffer?(audio.sessionID)
            }
            // 上方回调可同步触发交接，后续旧事件必须再次验证归属。
            guard sessionID == audio.sessionID, engineID == generation else { return }
            onSessionAudioData?(audio.sessionID, audio.rms, audio.blockSeconds)
            guard sessionID == audio.sessionID, engineID == generation else { return }
            onAudioData?(audio.rms)
        case .failure(let failedID, let error):
            guard sessionID == failedID else { return }
            firstBufferWatch?.cancel()
            firstBufferWatch = nil
            onCaptureFailure?(failedID, error)
        }
    }

    private func watchFirstBuffer(sessionID capturedID: UUID, engineID generation: UUID) {
        firstBufferWatch?.cancel()
        firstBufferWatch = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.firstBufferTimeout)
            } catch { return } // 交接/停止主动取消，不产生失败事件。
            guard let self, self.sessionID == capturedID, self.engineID == generation,
                  !self.buffers.hasAudio(sessionID: capturedID, engineID: generation) else { return }
            self.cancelCapture(sessionID: capturedID)
            self.onCaptureFailure?(capturedID, .firstBufferTimedOut)
        }
    }

    private func resetSessionPresentation() {
        recordingDuration = 0
        audioLevel = 0
        segmentEndSeconds = 0
    }

    private func stopPhysicalCapture() {
        firstBufferWatch?.cancel()
        firstBufferWatch = nil
        systemStartup?.cancel()
        systemStartup = nil
        // 与 buffers 的串行队列完全分离。
        microphone?.stop()
        systemAudio?.stop()
        microphone = nil
        systemAudio = nil
        deactivateAudioSession()
    }

    private func finishSession() {
        sessionID = nil
        engineID = nil
        sampleRate = 0
        isRecording = false
        audioLevel = 0
    }

    private func requireMicrophonePermission() throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return
        case .notDetermined:
            // 权限获准只更新系统授权状态，必须由下一次用户按键再次启动。
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            throw VoiceCaptureError.permissionPending
        case .denied, .restricted: throw VoiceInputError.microphonePermissionDenied
        @unknown default: throw VoiceInputError.microphonePermissionDenied
        }
    }

    // MARK: - Legacy API

    func startRecording() throws {
        guard sessionID == nil else { return }
        _ = try beginCapture(sessionID: UUID(), replacing: nil, retainsCompleteRecording: true)
    }

    func stopRecording() async throws -> VoiceRecording? {
        guard let capturedID = sessionID else { return nil }
        let convertedCallback = onConvertedAudioData
        guard let snapshot = sealCapture(sessionID: capturedID) else { return nil }
        onAudioData = nil
        onSegmentReady = nil
        onConvertedAudioData = nil
        let result = try await Self.recording(from: snapshot)
        // 仅调用进入 await 前捕获的旧回调，不读取 B 的回调。
        if let result { convertedCallback?(result.pcmData) }
        return result
    }

    func stopRecordingDiscardingAudio() async {
        guard let capturedID = sessionID else { return }
        cancelCapture(sessionID: capturedID)
        clearLegacyCallbacks()
    }

    func cancelRecording() {
        guard let capturedID = sessionID else { return }
        // 同步完成，避免一个旧 Task 延后执行时停止新会话。
        cancelCapture(sessionID: capturedID)
        clearLegacyCallbacks()
    }

    func forceReleaseMicrophone() {
        if let capturedID = sessionID { cancelCapture(sessionID: capturedID) }
        clearLegacyCallbacks()
    }

    func forceCleanup() {
        forceReleaseMicrophone()
        resetSessionPresentation()
    }

    private func clearLegacyCallbacks() {
        onAudioData = nil
        onSegmentReady = nil
        onConvertedAudioData = nil
    }

    struct SegmentResult {
        let recording: VoiceRecording
        let startTime: TimeInterval
        let endTime: TimeInterval
        var duration: TimeInterval { endTime - startTime }
    }

    func extractCurrentSegment() async throws -> VoiceRecording? {
        try await extractCurrentSegmentWithTiming()?.recording
    }

    func extractCurrentSegmentWithTiming() async throws -> SegmentResult? {
        guard let capturedID = sessionID, let snapshot = takeSegment(sessionID: capturedID) else { return nil }
        guard let result = try await Self.recording(from: snapshot) else { return nil }
        return SegmentResult(recording: result,
                             startTime: Double(snapshot.startFrame) / snapshot.sampleRate,
                             endTime: Double(snapshot.endFrame) / snapshot.sampleRate)
    }

    func getCurrentDuration() -> TimeInterval { recordingDuration }
    func getLastSegmentTime() -> TimeInterval { segmentEndSeconds }

    // MARK: - Optional system audio

    func checkSystemAudioAvailability() async {
        let available = await Task.detached { Self.getBlackHoleDeviceID() != nil }.value
        updateSystemAudioAvailability(available)
    }

    private func updateSystemAudioAvailability(_ available: Bool) {
        isSystemAudioAvailable = available
        systemAudioStatus = available
            ? NSLocalizedString("voice.capture.systemAvailable", value: "系统音频录制已启用", comment: "")
            : NSLocalizedString("voice.capture.microphoneOnly", value: "仅录制麦克风（安装 BlackHole 可录制系统音频）", comment: "")
    }

    nonisolated struct SystemAudioSetup {
        let deviceAvailable: Bool
        let resources: EngineResources?
    }

    nonisolated struct SystemAudioDependencies: Sendable {
        var findBlackHoleDevice: @Sendable () -> AudioDeviceID?
        var nominalSampleRate: @Sendable (AudioDeviceID) -> Double?
        var makeEngine: @Sendable () -> AVAudioEngine
        var setInputDevice: @Sendable (AudioDeviceID, AVAudioEngine) throws -> Void
        var readFormats: @Sendable (AVAudioEngine) -> (hardware: AVAudioFormat, output: AVAudioFormat)
        var installTap: @Sendable (AVAudioEngine, AVAudioFrameCount, AVAudioFormat, @escaping AVAudioNodeTapBlock) throws -> Void
        var removeTap: @Sendable (AVAudioEngine) -> Void

        static let live = SystemAudioDependencies(
            findBlackHoleDevice: { VoiceInputService.getBlackHoleDeviceID() },
            nominalSampleRate: { VoiceInputService.getDeviceNominalSampleRate($0) },
            makeEngine: { AVAudioEngine() },
            setInputDevice: { try VoiceInputService.setAudioInputDevice($0, for: $1) },
            readFormats: { engine in
                let input = engine.inputNode
                return (hardware: input.inputFormat(forBus: 0), output: input.outputFormat(forBus: 0))
            },
            installTap: { engine, bufferSize, format, block in
                try FastVAudioTapBridge.installTap(
                    on: engine.inputNode,
                    bus: 0,
                    bufferSize: bufferSize,
                    format: format,
                    block: block
                )
            },
            removeTap: { $0.inputNode.removeTap(onBus: 0) }
        )
    }

    private func deferSystemAudio(sessionID capturedID: UUID, engineID generation: UUID, systemToken: UUID) {
        systemStartup?.cancel()
        guard systemAudio == nil else { return }
        let store = buffers
        let microphoneRate = sampleRate
        systemStartup = Task { @MainActor [weak self] in
            let detached = Task.detached(priority: .utility) {
                guard !Task.isCancelled else {
                    return SystemAudioSetup(deviceAvailable: false, resources: nil)
                }
                return Self.makeSystemAudio(store: store, systemToken: systemToken, sampleRate: microphoneRate)
            }
            let setup = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }
            guard let self, !Task.isCancelled, self.sessionID == capturedID,
                  self.engineID == generation, self.isRecording, self.systemAudio == nil else {
                setup.resources?.stop()
                return
            }
            self.updateSystemAudioAvailability(setup.deviceAvailable)
            guard let resource = setup.resources else { return }
            do {
                try resource.engine.start()
                self.systemAudio = resource
            } catch {
                resource.stop()
                Self.logger.error("Optional system audio startup failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    nonisolated static func isCompatibleSampleRate(_ actual: Double?, expected: Double) -> Bool {
        guard let actual, actual.isFinite, actual > 0, expected.isFinite, expected > 0 else {
            return false
        }
        return actual == expected
    }

    nonisolated static func resolveSystemAudioTapFormat(
        deviceSampleRate: Double?,
        hardwareFormat: AVAudioFormat,
        outputFormat: AVAudioFormat,
        expectedSampleRate: Double
    ) -> AVAudioFormat? {
        guard isCompatibleSampleRate(deviceSampleRate, expected: expectedSampleRate) else {
            return nil
        }
        // 切换 AUHAL 输入设备后，outputFormat(forBus: 0) 可能滞后仍为旧默认设备格式；
        // 必须校验真实硬件格式 inputFormat(forBus: 0)，避免 InstallTapOnNode 触发 Format mismatch 异常。
        guard isCompatibleSampleRate(hardwareFormat.sampleRate, expected: expectedSampleRate),
              hardwareFormat.channelCount > 0 else {
            return nil
        }
        if outputFormat.sampleRate == hardwareFormat.sampleRate,
           outputFormat.channelCount == hardwareFormat.channelCount {
            return outputFormat
        }
        return AVAudioFormat(
            standardFormatWithSampleRate: hardwareFormat.sampleRate,
            channels: hardwareFormat.channelCount
        )
    }

    nonisolated static func makeSystemAudio(
        store: VoiceCaptureBufferStore,
        systemToken: UUID,
        sampleRate: Double,
        dependencies: SystemAudioDependencies = .live
    ) -> SystemAudioSetup {
        guard !Task.isCancelled else {
            return SystemAudioSetup(deviceAvailable: false, resources: nil)
        }
        guard let device = dependencies.findBlackHoleDevice() else {
            return SystemAudioSetup(deviceAvailable: false, resources: nil)
        }
        // 无跨设备时钟同步时，先通过 CoreAudio 校验目标设备真实采样率，
        // 不一致时直接跳过，避免创建引擎并在 AUHAL 切换竞态窗口中触发 tap 格式异常。
        let deviceSampleRate = dependencies.nominalSampleRate(device)
        guard isCompatibleSampleRate(deviceSampleRate, expected: sampleRate) else {
            return SystemAudioSetup(deviceAvailable: true, resources: nil)
        }
        guard !Task.isCancelled else {
            return SystemAudioSetup(deviceAvailable: true, resources: nil)
        }
        let resource = EngineResources(engine: dependencies.makeEngine(), removeTapAction: dependencies.removeTap)
        do {
            try dependencies.setInputDevice(device, resource.engine)
            let formats = dependencies.readFormats(resource.engine)
            guard let tapFormat = resolveSystemAudioTapFormat(
                deviceSampleRate: deviceSampleRate,
                hardwareFormat: formats.hardware,
                outputFormat: formats.output,
                expectedSampleRate: sampleRate
            ) else {
                resource.stop()
                return SystemAudioSetup(deviceAvailable: true, resources: nil)
            }
            try dependencies.installTap(
                resource.engine,
                inputBufferSize(for: tapFormat, isBluetooth: false),
                tapFormat
            ) { buffer, _ in
                store.appendSystem(token: systemToken, sampleRate: buffer.format.sampleRate) {
                    try VoiceCapturePCM.copyMono(buffer)
                }
            }
            resource.tapInstalled = true
            return SystemAudioSetup(deviceAvailable: true, resources: resource)
        } catch {
            resource.stop()
            logger.error("Optional system audio setup failed: \(error.localizedDescription, privacy: .public)")
            return SystemAudioSetup(deviceAvailable: true, resources: nil)
        }
    }

    private nonisolated static func getDeviceNominalSampleRate(_ device: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
        guard status == noErr, rate.isFinite, rate > 0 else {
            return nil
        }
        return rate
    }

    private nonisolated static func getBlackHoleDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
            return nil
        }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else {
            return nil
        }
        for device in devices {
            var nameAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceNameCFString,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var name: CFString = "" as CFString
            var nameSize = UInt32(MemoryLayout<CFString>.size)
            let nameStatus = withUnsafeMutablePointer(to: &name) {
                AudioObjectGetPropertyData(device, &nameAddress, 0, nil, &nameSize, $0)
            }
            if nameStatus == noErr, (name as String).lowercased().contains("blackhole") {
                return device
            }
        }
        return nil
    }

    private nonisolated static func setAudioInputDevice(_ device: AudioDeviceID, for engine: AVAudioEngine) throws {
        guard let unit = engine.inputNode.audioUnit else { throw VoiceCaptureError.invalidAudioFormat }
        var mutableDevice = device
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global, 0, &mutableDevice, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else {
            throw VoiceInputError.failedToStartRecording("AudioUnitSetProperty: \(status)")
        }
    }

    private nonisolated static func inputBufferSize(for format: AVAudioFormat, isBluetooth: Bool) -> AVAudioFrameCount {
        let targetSeconds: TimeInterval = isBluetooth ? 0.085 : 0.022
        return AVAudioFrameCount(max(256, Int(format.sampleRate * targetSeconds)))
    }

    private nonisolated static func isBluetoothDevice() -> Bool {
        #if os(macOS)
        var device = AudioDeviceID()
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else {
            return false
        }
        address.mSelector = kAudioDevicePropertyTransportType
        var transport: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        #else
        return false
        #endif
    }

    private func configureAudioSessionForBluetooth() {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat,
                options: [.allowBluetooth, .allowBluetoothA2DP, .mixWithOthers])
            try session.setPreferredSampleRate(16_000)
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
        } catch {
            Self.logger.error("Bluetooth audio session setup failed: \(error.localizedDescription, privacy: .public)")
        }
        #endif
    }

    private func deactivateAudioSession() {
        #if os(iOS)
        do { try AVAudioSession.sharedInstance().setActive(false) }
        catch { Self.logger.error("Audio session deactivation failed: \(error.localizedDescription, privacy: .public)") }
        #endif
    }
}

nonisolated enum VoiceInputError: LocalizedError {
    case microphonePermissionDenied
    case failedToStartRecording(String)
    case microphoneInUse

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return NSLocalizedString("voice.capture.permissionDenied", value: "麦克风权限被拒绝，请在系统设置中允许访问麦克风", comment: "")
        case .failedToStartRecording(let message):
            let format = NSLocalizedString("voice.capture.startFailed", value: "无法开始录音: %@", comment: "")
            return String(format: format, message)
        case .microphoneInUse:
            return NSLocalizedString("voice.capture.microphoneInUse", value: "麦克风正被其他应用使用，请先关闭其他语音输入应用", comment: "")
        }
    }
}
