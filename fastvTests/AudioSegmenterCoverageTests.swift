import Testing
import Foundation
@testable import musetype

/// 长录音分段必须先保证“不丢样本”，再谈识别质量。
@Suite("音频分段覆盖")
struct AudioSegmenterCoverageTests {

    private func syntheticSamples(seconds: Double, sampleRate: Double = 16000) -> [Float] {
        let total = Int(seconds * sampleRate)
        var samples = [Float](repeating: 0, count: total)
        // 每 7 秒安排 0.8 秒静音，其余为低幅语音样，确保静音检测能切分。
        let speech: Float = 0.2
        for index in 0..<total {
            let time = Double(index) / sampleRate
            let phase = time.truncatingRemainder(dividingBy: 7.8)
            samples[index] = phase > 7.0 ? 0 : speech
        }
        return samples
    }

    @Test("90 秒音频分段后样本区间连续且覆盖全量")
    func segmentsCoverEntireAudio() {
        let samples = syntheticSamples(seconds: 90)
        let segments = AudioSegmenter.segmentAudio(samples: samples, sampleRate: 16000, config: .realtime)
        #expect(!segments.isEmpty)
        #expect(segments.first?.startSample == 0)
        #expect(segments.last?.endSample == samples.count)
        for (previous, next) in zip(segments, segments.dropFirst()) {
            #expect(next.startSample <= previous.endSample, "分段之间出现空洞")
        }
        let covered = segments.reduce(0) { $0 + $1.samples.count }
        #expect(covered >= samples.count, "分段样本总量少于原始音频")
    }

    @Test("无静音的连续长音频仍按最大时长覆盖全量")
    func continuousAudioStaysCovered() {
        let samples = [Float](repeating: 0.2, count: 16_000 * 150)
        let segments = AudioSegmenter.segmentAudio(samples: samples, sampleRate: 16000, config: .realtime)
        #expect(segments.first?.startSample == 0)
        #expect(segments.last?.endSample == samples.count)
        for (previous, next) in zip(segments, segments.dropFirst()) {
            #expect(next.startSample <= previous.endSample)
        }
        let covered = segments.reduce(0) { $0 + $1.samples.count }
        #expect(covered >= samples.count)
    }
}
