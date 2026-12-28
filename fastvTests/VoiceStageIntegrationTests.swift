import AppKit
import os
import Testing
@testable import musetype

/// Only the explicit release check contacts some.im. Never use the user's
/// recordings, regular installation ID, pasteboard, or sharing preferences.
@MainActor
struct VoiceStageIntegrationTests {
    private struct Reading: Codable {
        let phase: String
        let model: String
        let ms: [String: Int]
        let accepted: Int
    }

    @Test("合成短句分阶段实测及线上回执", .enabled(
        if: ProcessInfo.processInfo.environment["QECHO_LIVE_STAGES"] == "1", "默认不访问线上服务"
    ))
    func traceSyntheticPhrase() async throws {
        let env = ProcessInfo.processInfo.environment
        let folder = try #require(env["QECHO_ASR_FIXTURE_DIR"])
        let path = try #require(env["QECHO_STAGE_REPORT"])
        let source = URL(fileURLWithPath: folder).appendingPathComponent("03_short.wav")
        let sample = try SpeechTranscriptionIntegrationTests.loadRecording(from: source)
        let recording = try #require(sample)
        let frames = (env["QECHO_MIC_MS"] ?? "").split(separator: ",").compactMap { Double($0) }
        let testID = UUID()
        var records = [Reading]()
        var lastEnd: Double?
        for index in 0..<6 {
            if index <= 2 {
                await SpeechTranscriptionModel.shared.unloadModel()
                SpeechTranscriber.clearTokenCache()
                lastEnd = nil
            }
            if index == 2 {
                async let tokens: Void = SpeechTranscriber.preloadTokens()
                let loaded = await SpeechTranscriptionModel.shared.preload()
                await tokens
                try #require(loaded)
            }
            if index == 1 {
                Task.detached(priority: .userInitiated) {
                    async let tokens: Void = SpeechTranscriber.preloadTokens()
                    _ = await SpeechTranscriptionModel.shared.preload()
                    await tokens
                }
                for _ in 0..<200 {
                    if VoiceModelState.current.withLock({ $0.phase == .warming }) { break }
                    try await Task.sleep(for: .milliseconds(2))
                }
            }
            let timing = VoiceStageTiming(previousEnd: lastEnd, generation: 0, test: true)
            // Microphone was independently probed and discarded at its first callback.
            if index < frames.count { timing.add(.firstFrame, seconds: frames[index] / 1000) }
            try await measure(recording, timing: timing, correct: index >= 2 && index <= 4)
            lastEnd = VoiceStageTiming.now
            let result = try #require(timing.finish())
            let batch = VoiceStageBatch(result: result, installID: testID)
            try await PerformanceReportClient.live.uploadStages(batch)
            records.append(Reading(phase: result.phase, model: result.model.rawValue,
                                   ms: result.ms, accepted: batch.events.count))
            try JSONEncoder().encode(records).write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    private func measure(_ sample: VoiceRecording, timing: VoiceStageTiming, correct: Bool) async throws {
        let samples = sample.normalizedSamples()
        let snapshot = VoiceCaptureSnapshot(sessionID: UUID(), engineID: UUID(),
            buffers: [samples.withUnsafeBytes { Data($0) }], sampleRate: sample.sampleRate,
            startFrame: 0, endFrame: Int64(samples.count), wasHandedOff: false)
        timing.add(.audio, seconds: sample.durationSeconds)
        try await Task.sleep(for: .seconds(sample.durationSeconds))
        timing.release()
        // Controlled upper-bound tail. Real silence detection can shorten it.
        try await Task.sleep(for: .milliseconds(300))
        timing.sealed()
        let converted = try await VoiceInputService.recording(from: snapshot, timing: timing)
        let input = try #require(converted)
        let raw = try await SpeechTranscriber.transcribe(recording: input, language: .zh, timing: timing)
        let matches = SpeechTranscriptionIntegrationTests.normalized(raw) == "打开设置"
        try #require(matches, "与合成短句不匹配，已停止联网校正")
        var text = raw
        if correct {
            let start = VoiceStageTiming.now
            text = try await SomeIMCorrectionClient.live.correct("打开设置", structured: false)
            timing.elapsed(.ai, since: start)
            try #require(!text.isEmpty)
        }
        let target = NSTextStorage()
        let start = VoiceStageTiming.now
        target.replaceCharacters(in: NSRange(location: 0, length: 0), with: text)
        timing.inserted(since: start)
        #expect(target.length > 0)
    }
}
