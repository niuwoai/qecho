import Foundation
import os

/// Sharing owns a bounded, in-memory copy. Never read the evaluation archive or the input field.
nonisolated final class ReviewCapture: Sendable {
    static let sampleRate = 16_000
    static let samplesPerMS = sampleRate / 1000
    static let maximumBytes = 180 * sampleRate * 2
    // SenseVoice prepends language, emotion, event and ITN tokens to the acoustic sequence.
    static let controlFrames = 4
    let language: String
    let generation: Int
    private let state = OSAllocatedUnfairLock(initialState: Snapshot())

    struct Snapshot: Sendable {
        var pcm = Data()
        var peaks: [(text: String, ms: Int)] = []
        var invalid = false
    }

    init(language: String, generation: Int) {
        self.language = language
        self.generation = generation
    }

    func append(_ audio: VoiceRecording) {
        state.withLock { snapshot in
            guard !snapshot.invalid else { return }
            guard audio.channelCount == 1, audio.sampleRate == Double(Self.sampleRate),
                  audio.pcmData.count.isMultiple(of: 2),
                  audio.pcmData.count <= Self.maximumBytes - snapshot.pcm.count else {
                snapshot = Snapshot(invalid: true)
                return
            }
            snapshot.pcm.append(audio.pcmData)
        }
    }

    func record(_ pieces: [DictationPiece], baseSample: Int, step: Int) {
        state.withLock { snapshot in
            guard !snapshot.invalid else { return }
            for piece in pieces {
                let sample = baseSample + (piece.frame - Self.controlFrames) * step
                let ms = max(0, sample / Self.samplesPerMS)
                guard sample >= -step, sample < snapshot.pcm.count / 2, ms >= (snapshot.peaks.last?.ms ?? 0) else {
                    snapshot = Snapshot(invalid: true)
                    return
                }
                snapshot.peaks.append((piece.text, ms))
            }
        }
    }

    func discard() { state.withLock { $0 = Snapshot(invalid: true) } }

    func take() -> Snapshot {
        state.withLock { current in
            defer { current = Snapshot(invalid: true) }
            return current
        }
    }
}

nonisolated struct ReviewClip: Sendable {
    let pcm: Data
    let text: String
    let range: Range<Int>
    let time: Range<Int>
}

nonisolated struct ReviewTimeline {
    let scalars: [Unicode.Scalar]
    let times: [Int]
    let pcm: Data

    init?(_ snapshot: ReviewCapture.Snapshot, raw: String) {
        guard !snapshot.invalid, !snapshot.pcm.isEmpty, !snapshot.peaks.isEmpty else { return nil }
        let symbols = snapshot.peaks.flatMap { peak in
            peak.text.replacingOccurrences(of: "▁", with: " ").unicodeScalars
                .filter { !$0.properties.isWhitespace }.map { ($0, peak.ms) }
        }
        scalars = Array(raw.unicodeScalars)
        var index = 0
        var positions = [Int]()
        for scalar in scalars {
            if scalar.properties.isWhitespace {
                positions.append(positions.last ?? 0)
                continue
            }
            guard index < symbols.count, symbols[index].0 == scalar else { return nil }
            positions.append(symbols[index].1)
            index += 1
        }
        guard index == symbols.count, !positions.isEmpty else { return nil }
        times = positions
        pcm = snapshot.pcm
    }

    func text(_ range: Range<Int>) -> String {
        String(String.UnicodeScalarView(scalars[range]))
    }

    func clip(_ target: Range<Int>) -> ReviewClip? {
        let padding = 600
        let frameMS = 60
        let bytesPerMS = ReviewCapture.samplesPerMS * 2
        let total = pcm.count / bytesPerMS
        guard !target.isEmpty, target.lowerBound >= 0, target.upperBound <= times.count else { return nil }
        let first = times[target.lowerBound]
        let last = min(total, times[target.upperBound - 1] + frameMS)
        let begin = max(0, first - padding)
        let end = min(total, last + padding)
        guard last > first, begin > 0 || end < total, end - begin <= 6000,
              let left = times.firstIndex(where: { $0 >= begin }),
              let right = times.lastIndex(where: { $0 < end }),
              left <= target.lowerBound, right >= target.upperBound - 1, right - left < 120 else { return nil }
        let local = (target.lowerBound - left)..<(target.upperBound - left)
        return ReviewClip(pcm: pcm.subdata(in: (begin * bytesPerMS)..<(end * bytesPerMS)),
                          text: text(left..<(right + 1)), range: local, time: (first - begin)..<(last - begin))
    }
}
