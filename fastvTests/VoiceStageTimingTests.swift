import Foundation
import Testing
@testable import musetype

struct VoiceStageTimingTests {
    @Test func refreshReportsCurrentWarmupWithoutOldLoad() throws {
        let model = VoiceModelState(phase: .ready, variant: .int8, load: 2, warmup: 0.15, readyAt: 5)
        let timing = VoiceStageTiming(at: 405, previousEnd: nil, generation: 0, model: model)
        timing.recordRefresh(VoiceModelState(phase: .ready, variant: .int8, warmup: 0.073, readyAt: 405.073))
        timing.release(at: 407)
        let result = try #require(timing.finish(at: 407.3))
        #expect(result.ms["load"] == nil)
        #expect(result.ms["preload_age"] == 400000)
        #expect(result.ms["warmup"] == 73)
        #expect(result.ms["after_release"] == 300)
    }

    @Test func stopsAtDeliveryAndKeepsOverlappingWorkSeparate() throws {
        let model = VoiceModelState(phase: .ready, variant: .int8, load: 1.3, warmup: 0.08, readyAt: 4)
        let timing = VoiceStageTiming(at: 7, previousEnd: nil, generation: 0, model: model)
        #expect(timing.finish(at: 8) == nil)
        timing.release(at: 10)
        timing.sealed(at: 10.1)
        timing.add(.asr, seconds: 0.2)
        timing.add(.asr, seconds: 0.06)
        timing.add(.ai, seconds: .nan)
        timing.add(.ai, seconds: -1)
        timing.inserted(since: 10.36, at: 10.365)
        let result = try #require(timing.finish(at: 12))
        #expect(result.phase == "first.ready")
        #expect(result.succeeded)
        #expect(result.ms == ["after_release": 365, "tail": 100, "insert": 5, "asr": 260,
                              "preload_age": 3000, "load": 1300, "warmup": 80])
    }

    @Test func identifiesResumeAndDoesNotRepeatBackgroundLoad() throws {
        let model = VoiceModelState(phase: .ready, variant: .int8, load: 1, readyAt: 3)
        for (gap, phase) in [(299.9, "repeat"), (300.0, "resumed")] {
            let timing = VoiceStageTiming(at: gap + 5, previousEnd: 5, generation: 1, model: model, test: true)
            timing.release(at: 400)
            timing.add(.asr, seconds: 100000)
            let result = try #require(timing.finish(at: 401))
            #expect(!result.succeeded)
            #expect(result.phase == "test." + phase + ".ready")
            #expect(result.ms["load"] == nil)
            #expect(result.ms["asr"] == 86400000)
            #expect(result.ms["after_release"] == 1000)
        }
    }

    @Test func instanceLockRejectsOverlapAndAllowsRelaunch() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let first = try #require(try QEchoInstance(at: url))
            try withExtendedLifetime(first) {
                let second = try QEchoInstance(at: url)
                #expect(second == nil)
            }
        }
        let next = try QEchoInstance(at: url)
        #expect(next != nil)
    }
}
