import Foundation
import Testing
@testable import musetype

@Suite("首句预热与松键保护")
struct VoiceReleaseTailTests {
    private func expectWaiting(_ complete: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!complete, sourceLocation: sourceLocation)
    }

    @Test("只有常驻加速模型在长空闲后重热")
    func resume() {
        let now = Date(timeIntervalSinceReferenceDate: 600)
        let idle = now.addingTimeInterval(-300)
        #expect(SpeechTranscriptionModel.shouldRefresh(variant: .int8, lastUse: idle, now: now))
        #expect(!SpeechTranscriptionModel.shouldRefresh(variant: .float32, lastUse: idle, now: now))
        #expect(!SpeechTranscriptionModel.shouldRefresh(variant: .int8, lastUse: nil, now: now))
        #expect(!SpeechTranscriptionModel.shouldRefresh(variant: .int8, lastUse: idle.addingTimeInterval(1), now: now))
        #expect(!SpeechTranscriptionModel.shouldRefresh(variant: .int8, lastUse: now.addingTimeInterval(1), now: now))
    }

    private func started(level: Float = 0.1, wait: Double = 0.3, threshold: Float = 0.01) -> VoiceReleaseTail {
        var gate = VoiceReleaseTail()
        _ = gate.observe(level: level, seconds: 0.1, at: 0.95)
        gate.begin(wait: wait, threshold: threshold, at: 1)
        return gate
    }

    @Test("松键后有尾音、无效电平或相对降音时保留原等待",
          arguments: [Float(0.01), 0.02, 0.1, -1, Float.nan, Float.infinity])
    func lateSound(level: Float) {
        var gate = started()
        expectWaiting(gate.observe(level: level, seconds: 0.1, at: 1.05))
        expectWaiting(gate.observe(level: 0, seconds: 0.1, at: 1.15))
        expectWaiting(gate.observe(level: 0, seconds: 0.1, at: 1.25))
    }

    @Test("不根据延迟回调、手动加长的等待或异常阈值提前结束")
    func uncertain() {
        for initial in [started(wait: 0.5), started(threshold: .nan),
                        started(threshold: 0), started(wait: 0), started(wait: 0.1)] {
            var gate = initial
            for i in 0...2 {
                expectWaiting(gate.observe(level: 0, seconds: 0.1, at: 1.05 + Double(i) * 0.1))
            }
        }
        var gate = started()
        expectWaiting(gate.observe(level: 0, seconds: 0.1, at: 1.14))
        expectWaiting(gate.observe(level: 0, seconds: 0.1, at: 1.24))
        var burst = started()
        expectWaiting(burst.observe(level: 0, seconds: 0.1, at: 1.001))
        expectWaiting(burst.observe(level: 0, seconds: 0.1, at: 1.002))
    }

    @Test("连续低电平也保留三块 100 毫秒音频，最后一块可能有尾字")
    func keepAllBlocks() {
        var quiet = started()
        expectWaiting(quiet.observe(level: 0, seconds: 0.1, at: 1.05))
        expectWaiting(quiet.observe(level: 0, seconds: 0.1, at: 1.15))
        var late = quiet
        expectWaiting(late.observe(level: 0.06, seconds: 0.1, at: 1.25))
        let done = quiet.observe(level: 0.005, seconds: 0.1, at: 1.25)
        #expect(done)
    }

    @Test("不同块长和松键位置都不省掉常规时钟下会到达的整块")
    func phaseSweep() {
        for ms in [10, 16, 22, 40, 85, 100] {
            for phase in 0..<ms {
                let block = Double(ms) / 1000
                var gate = VoiceReleaseTail()
                _ = gate.observe(level: 0.1, seconds: block, at: 0)
                gate.begin(wait: 0.3, threshold: 0.01, at: Double(phase) / 1000)
                let expected = (300 + phase) / ms
                for index in 1...expected {
                    if gate.observe(level: 0.001, seconds: block, at: Double(index) * block) {
                        #expect(index == expected)
                        break
                    }
                }
            }
        }
    }

    @Test("临界时间、乱序、设备换块长时保留定时器")
    func timingUncertain() {
        var gate = started()
        expectWaiting(gate.observe(level: 0, seconds: 0.1, at: 1.036))
        expectWaiting(gate.observe(level: 0, seconds: 0.1, at: 1.122))
        expectWaiting(gate.observe(level: 0, seconds: 0.1, at: 1.208))
        for value in [Double.nan, 0, 0.02, 0.14] {
            var changed = started()
            expectWaiting(changed.observe(level: 0, seconds: value, at: 1.05))
            expectWaiting(changed.observe(level: 0, seconds: 0.1, at: 1.15))
            expectWaiting(changed.observe(level: 0, seconds: 0.1, at: 1.25))
        }
    }
}
