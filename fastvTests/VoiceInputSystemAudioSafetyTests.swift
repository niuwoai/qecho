import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import musetype

@Suite("VoiceInputSystemAudioSafety")
nonisolated struct VoiceInputSystemAudioSafetyTests {
    private final class FlagBox: @unchecked Sendable {
        var makeEngineCount = 0
        var setInputDeviceCount = 0
        var installTapCount = 0
        var removeTapCount = 0
        var installedFormat: AVAudioFormat?
    }

    private func makeFormat(sampleRate: Double, channels: AVAudioChannelCount) throws -> AVAudioFormat {
        try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels))
    }

    @Test("FastVAudioTapBridge 可正常挂载并在重复挂载触发 NSException 时转为可捕获 NSError")
    func safeAudioTapBridgeConvertsObjCExceptionToError() throws {
        let engine = AVAudioEngine()
        let mixer = engine.mainMixerNode
        let format = try makeFormat(sampleRate: 48_000, channels: 2)

        try FastVAudioTapBridge.installTap(on: mixer, bus: 0, bufferSize: 1024, format: format) { _, _ in }
        defer { mixer.removeTap(onBus: 0) }

        do {
            try FastVAudioTapBridge.installTap(on: mixer, bus: 0, bufferSize: 1024, format: format) { _, _ in }
            Issue.record("重复对同一 bus 挂载 tap 应当抛出可捕获错误而不是成功")
        } catch let error as NSError {
            #expect(error.domain == FastVAudioTapErrorDomain)
            #expect(!error.localizedDescription.isEmpty)
        }
    }

    @Test("采样率不匹配时 resolveSystemAudioTapFormat 拒绝旧 outputFormat（复现 48kHz BlackHole vs 44.1kHz 麦克风）")
    func resolveFormatRejectsMismatchedDeviceAndHardwareSampleRate() throws {
        let blackHoleHardware = try makeFormat(sampleRate: 48_000, channels: 2)
        let staleMicOutput = try makeFormat(sampleRate: 44_100, channels: 1)

        // CoreAudio 标称采样率与麦克风不一致，直接拒绝
        let rejectedByDeviceRate = VoiceInputService.resolveSystemAudioTapFormat(
            deviceSampleRate: 48_000,
            hardwareFormat: blackHoleHardware,
            outputFormat: staleMicOutput,
            expectedSampleRate: 44_100
        )
        #expect(rejectedByDeviceRate == nil)

        // 即使标称采样率竞态返回 44.1kHz，只要硬件格式仍为 48kHz 也绝不信任滞后的 outputFormat
        let rejectedByHardwareRate = VoiceInputService.resolveSystemAudioTapFormat(
            deviceSampleRate: 44_100,
            hardwareFormat: blackHoleHardware,
            outputFormat: staleMicOutput,
            expectedSampleRate: 44_100
        )
        #expect(rejectedByHardwareRate == nil)
    }

    @Test("采样率一致但 outputFormat 声道滞后时采用真实硬件声道格式")
    func resolveFormatUsesHardwareChannelsWhenOutputFormatIsStale() throws {
        let blackHoleHardware = try makeFormat(sampleRate: 48_000, channels: 2)
        let staleMicOutput = try makeFormat(sampleRate: 48_000, channels: 1)

        let resolved = VoiceInputService.resolveSystemAudioTapFormat(
            deviceSampleRate: 48_000,
            hardwareFormat: blackHoleHardware,
            outputFormat: staleMicOutput,
            expectedSampleRate: 48_000
        )
        let format = try #require(resolved)
        #expect(format.sampleRate == 48_000)
        #expect(format.channelCount == 2)
    }

    @Test("无效或非有限采样率被安全拒绝")
    func incompatibleSampleRatesAreRejected() {
        #expect(!VoiceInputService.isCompatibleSampleRate(nil, expected: 48_000))
        #expect(!VoiceInputService.isCompatibleSampleRate(0, expected: 48_000))
        #expect(!VoiceInputService.isCompatibleSampleRate(.nan, expected: 48_000))
        #expect(!VoiceInputService.isCompatibleSampleRate(.infinity, expected: 48_000))
        #expect(!VoiceInputService.isCompatibleSampleRate(48_000, expected: 0))
        #expect(VoiceInputService.isCompatibleSampleRate(48_000, expected: 48_000))
    }

    @Test("未安装 BlackHole 时 makeSystemAudio 直接返回不可用且不创建引擎")
    func makeSystemAudioSkipsEngineWhenBlackHoleMissing() {
        let flags = FlagBox()
        let deps = VoiceInputService.SystemAudioDependencies(
            findBlackHoleDevice: { nil },
            nominalSampleRate: { _ in 48_000 },
            makeEngine: {
                flags.makeEngineCount += 1
                return AVAudioEngine()
            },
            setInputDevice: { _, _ in flags.setInputDeviceCount += 1 },
            readFormats: { _ in fatalError("should not read formats") },
            installTap: { _, _, _, _ in flags.installTapCount += 1 },
            removeTap: { _ in flags.removeTapCount += 1 }
        )

        let setup = VoiceInputService.makeSystemAudio(
            store: VoiceCaptureBufferStore(),
            systemToken: UUID(),
            sampleRate: 44_100,
            dependencies: deps
        )

        #expect(!setup.deviceAvailable)
        #expect(setup.resources == nil)
        #expect(flags.makeEngineCount == 0)
        #expect(flags.setInputDeviceCount == 0)
        #expect(flags.installTapCount == 0)
    }

    @Test("BlackHole 标称采样率与麦克风不一致时前置跳过，不创建引擎也不挂载 tap")
    func makeSystemAudioPreFlightRejectsSampleRateMismatch() {
        let flags = FlagBox()
        let deps = VoiceInputService.SystemAudioDependencies(
            findBlackHoleDevice: { AudioDeviceID(53) },
            nominalSampleRate: { _ in 48_000 },
            makeEngine: {
                flags.makeEngineCount += 1
                return AVAudioEngine()
            },
            setInputDevice: { _, _ in flags.setInputDeviceCount += 1 },
            readFormats: { _ in fatalError("should not read formats") },
            installTap: { _, _, _, _ in flags.installTapCount += 1 },
            removeTap: { _ in flags.removeTapCount += 1 }
        )

        let setup = VoiceInputService.makeSystemAudio(
            store: VoiceCaptureBufferStore(),
            systemToken: UUID(),
            sampleRate: 44_100,
            dependencies: deps
        )

        #expect(setup.deviceAvailable)
        #expect(setup.resources == nil)
        #expect(flags.makeEngineCount == 0)
        #expect(flags.setInputDeviceCount == 0)
        #expect(flags.installTapCount == 0)
    }

    @Test("切设备后硬件格式与滞后 outputFormat 冲突时拒绝挂载 tap")
    func makeSystemAudioRejectsStaleOutputFormatAfterDeviceSwitch() throws {
        let flags = FlagBox()
        let hardware = try makeFormat(sampleRate: 48_000, channels: 2)
        let staleOutput = try makeFormat(sampleRate: 44_100, channels: 1)
        let deps = VoiceInputService.SystemAudioDependencies(
            findBlackHoleDevice: { AudioDeviceID(53) },
            nominalSampleRate: { _ in 44_100 },
            makeEngine: {
                flags.makeEngineCount += 1
                return AVAudioEngine()
            },
            setInputDevice: { _, _ in flags.setInputDeviceCount += 1 },
            readFormats: { _ in (hardware: hardware, output: staleOutput) },
            installTap: { _, _, _, _ in flags.installTapCount += 1 },
            removeTap: { _ in flags.removeTapCount += 1 }
        )

        let setup = VoiceInputService.makeSystemAudio(
            store: VoiceCaptureBufferStore(),
            systemToken: UUID(),
            sampleRate: 44_100,
            dependencies: deps
        )

        #expect(setup.deviceAvailable)
        #expect(setup.resources == nil)
        #expect(flags.makeEngineCount == 1)
        #expect(flags.setInputDeviceCount == 1)
        #expect(flags.installTapCount == 0)
    }

    @Test("采样率匹配但 outputFormat 声道滞后时使用真实硬件格式完成挂载并可正常清理")
    func makeSystemAudioInstallsTapWithHardwareFormatAndCleansUp() throws {
        let flags = FlagBox()
        let hardware = try makeFormat(sampleRate: 48_000, channels: 2)
        let staleOutput = try makeFormat(sampleRate: 48_000, channels: 1)
        let deps = VoiceInputService.SystemAudioDependencies(
            findBlackHoleDevice: { AudioDeviceID(53) },
            nominalSampleRate: { _ in 48_000 },
            makeEngine: {
                flags.makeEngineCount += 1
                return AVAudioEngine()
            },
            setInputDevice: { _, _ in flags.setInputDeviceCount += 1 },
            readFormats: { _ in (hardware: hardware, output: staleOutput) },
            installTap: { _, _, format, _ in
                flags.installTapCount += 1
                flags.installedFormat = format
            },
            removeTap: { _ in flags.removeTapCount += 1 }
        )

        let setup = VoiceInputService.makeSystemAudio(
            store: VoiceCaptureBufferStore(),
            systemToken: UUID(),
            sampleRate: 48_000,
            dependencies: deps
        )

        #expect(setup.deviceAvailable)
        let resource = try #require(setup.resources)
        #expect(flags.installTapCount == 1)
        #expect(flags.installedFormat?.sampleRate == 48_000)
        #expect(flags.installedFormat?.channelCount == 2)

        resource.stop()
        #expect(flags.removeTapCount == 1)
    }

    @Test("installTap 触发真实 ObjC NSException 时 makeSystemAudio 优雅降级不崩溃")
    func makeSystemAudioDegradesGracefullyWhenInstallTapThrowsObjCException() throws {
        let engine = AVAudioEngine()
        let hardware = try makeFormat(sampleRate: 48_000, channels: 2)
        try FastVAudioTapBridge.installTap(on: engine.mainMixerNode, bus: 0, bufferSize: 1024, format: hardware) { _, _ in }
        defer { engine.mainMixerNode.removeTap(onBus: 0) }

        let deps = VoiceInputService.SystemAudioDependencies(
            findBlackHoleDevice: { AudioDeviceID(53) },
            nominalSampleRate: { _ in 48_000 },
            makeEngine: { engine },
            setInputDevice: { _, _ in },
            readFormats: { _ in (hardware: hardware, output: hardware) },
            installTap: { eng, bufferSize, format, block in
                try FastVAudioTapBridge.installTap(
                    on: eng.mainMixerNode,
                    bus: 0,
                    bufferSize: bufferSize,
                    format: format,
                    block: block
                )
            },
            removeTap: { _ in }
        )

        let setup = VoiceInputService.makeSystemAudio(
            store: VoiceCaptureBufferStore(),
            systemToken: UUID(),
            sampleRate: 48_000,
            dependencies: deps
        )

        #expect(setup.deviceAvailable)
        #expect(setup.resources == nil)
    }
}
