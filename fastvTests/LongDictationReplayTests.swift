import AppKit
import Testing
@testable import musetype

/// Requires an explicit path to the opt-in local evaluation archive. Never call a service,
/// insert into another app, update the archive, or include speech or identifiers in reports.
@MainActor
struct LongDictationReplayTests {
    private static let rate = 16_000
    private let env = ProcessInfo.processInfo.environment
    @MainActor private struct Clip {
        let url: URL
        let record: VoiceEvaluationRecord
        func samples() throws -> [Float] {
            guard let audio = try? SpeechTranscriptionIntegrationTests.loadRecording(from: url),
                  audio.sampleRate == 16000, audio.channelCount == 1 else { throw ReplayError.invalidAudio }
            return audio.normalizedSamples()
        }
    }
    private enum ReplayError: Error { case invalidAudio, incomplete }
    private func clips(minimum: Double = 10, requireTranscript: Bool = true) throws -> [Clip] {
        let root = try #require(env["QECHO_REPLAY_ARCHIVE"])
        let cutoff = Double(env["QECHO_REPLAY_BEFORE"] ?? "") ?? Date().timeIntervalSince1970
        let urls = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: root),
                                                               includingPropertiesForKeys: nil)
        return urls.compactMap { url -> Clip? in
            guard let data = try? Data(contentsOf: url.appendingPathComponent("record.json")),
                  let item = try? JSONDecoder().decode(VoiceEvaluationRecord.self, from: data),
                  item.date.timeIntervalSince1970 < cutoff, item.language == "zh",
                  (!requireTranscript || !item.rawText.isEmpty), item.duration >= minimum else { return nil }
            return Clip(url: url.appendingPathComponent("audio.wav"), record: item)
        }.sorted { $0.record.duration > $1.record.duration }
    }

    @Test("同一短句实等两轮空闲，分别测旧按键路径和恢复预热", .enabled(
        if: ProcessInfo.processInfo.environment["QECHO_REPLAY_MODE"] == "idle"))
    func idleReplay() async throws {
        let recent = try clips(minimum: 1.5).filter { $0.record.duration <= 2 }
        let clip = try #require(recent.max { $0.record.date < $1.record.date })
        let loaded = await SpeechTranscriptionModel.shared.preload()
        try #require(loaded)
        await SpeechTranscriber.preloadTokens()
        var results = [[String: Int]]()
        var previous: String?
        let input = try #require(try SpeechTranscriptionIntegrationTests.loadRecording(from: clip.url))
        for refresh in [false, true] {
            let idleStart = VoiceStageTiming.now
            try await Task.sleep(for: .seconds(VoiceStageTiming.resumeInterval + 1))
            let press = VoiceStageTiming.now
            let timing = VoiceStageTiming(previousEnd: idleStart, generation: 0, test: true)
            let preheat = Task.detached(priority: .userInitiated) {
                _ = await SpeechTranscriptionModel.shared.preload(forVoiceInput: refresh, timing: timing)
                return Int(((VoiceStageTiming.now - press) * 1000).rounded())
            }
            try await Task.sleep(for: .seconds(clip.record.duration))
            timing.release()
            let pieces = try await SpeechTranscriber.transcribeWindow(input, language: .zh, timing: timing)
            let output = DictationPiece.render(pieces)
            var row = try #require(timing.finish()?.ms)
            row["press_work"] = await preheat.value
            row["audio"] = Int(clip.record.duration * 1000)
            row["identical"] = output == previous ? 1 : 0
            previous = output
            results.append(row)
            try save(results)
        }
    }

    @Test("使用归档的真实尾段比较松键等待和末四字", .enabled(
        if: ["tail", "coverage", "latency", "reference"].contains(ProcessInfo.processInfo.environment["QECHO_REPLAY_MODE"])))
    func tailReplay() async throws {
        let ready = await SpeechTranscriptionModel.shared.preload()
        try #require(ready)
        await SpeechTranscriber.preloadTokens()
        var rows = [[String: Int]]()
        let mode = env["QECHO_REPLAY_MODE"]
        if mode == "reference" {
            let root = try #require(env["QECHO_ASR_FIXTURE_DIR"])
            let urls = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: root),
                                                                   includingPropertiesForKeys: nil)
            for url in urls.filter({ $0.pathExtension == "wav" }).sorted(by: { $0.path < $1.path }) {
                let sample = try #require(try SpeechTranscriptionIntegrationTests.loadRecording(from: url))
                let base = url.deletingPathExtension()
                let expected = base.appendingPathExtension("expected.txt")
                let source = FileManager.default.fileExists(atPath: expected.path) ? expected : base.appendingPathExtension("txt")
                let answer = try String(contentsOf: source, encoding: .utf8)
                rows.append(try await pair(sample.normalizedSamples(), reference: answer, paced: false, flip: rows.count % 2 == 1))
            }
        } else {
            var list = try clips(minimum: 0.4, requireTranscript: false).sorted { $0.record.date > $1.record.date }
            if mode == "latency" {
                list = Array(list.filter { $0.record.duration <= 6 }.prefix(20))
            } else if mode == "tail", let count = Int(env["QECHO_REPLAY_COUNT"] ?? ""), count > 0 {
                list = Array(list.prefix(count))
            }
            for clip in list {
                let audio = try clip.samples()
                let row = try await pair(audio, reference: clip.record.referenceText, paced: mode == "latency",
                                         flip: rows.count % 2 == 1)
                rows.append(row)
                if rows.count % 10 == 0 { try save(rows) }
            }
        }
        try #require(!rows.isEmpty)
        try save(rows)
    }

    private func pair(_ audio: [Float], reference: String, paced: Bool, flip: Bool) async throws -> [String: Int] {
        var row = ["duration": audio.count / 16]
        var old = "", new = ""
        var priorInput: [Data]?
        let checkInputs = env["QECHO_REPLAY_MODE"] == "coverage"
        for early in [flip, !flip] {
            let timing = VoiceStageTiming(previousEnd: nil, generation: 0, test: true)
            var input: [Data] = []
            let player = Playback(legacy: false, timing: timing, check: checkInputs ? { input.append($0) } : nil)
            let output = try await player.released(audio, early: early, paced: paced, timing: timing)
            if checkInputs {
                if let priorInput { row["input_diff"] = input == priorInput ? 0 : 1 }
                priorInput = input
            }
            if early { new = output } else { old = output }
            let prefix = early ? "new_" : "old_"
            for key in ["limit", "kept", "segments", "inference", "asr", "after_release", "tail"] {
                row[prefix + key] = player.metrics[key]
            }
        }
        let normalized = SpeechTranscriptionIntegrationTests.normalized
        let before = normalized(old)
        let after = normalized(new)
        let differences = Differences(new, against: old, at: [before.count], usingReferenceCuts: true)
        row.merge(differences.counts) { _, value in value }
        row["tail_diff"] = before.suffix(4) == after.suffix(4) ? 0 : 1
        row["raw_diff"] = old == new ? 0 : 1
        row["chars"] = before.count
        if checkInputs {
            #expect(row["input_diff"] == 0)
            #expect(row["new_kept"] == row["old_kept"])
        }
        if let kept = row["new_kept"], let original = row["old_kept"], kept < original {
            let rms = audio[kept..<original].withUnsafeBytes { VoiceCapturePCM.rms(Data($0)) }
            row["skipped_rms"] = Int((rms * 100_000).rounded())
        }
        if !normalized(reference).isEmpty {
            row["reference"] = normalized(reference).count
            row["old_errors"] = Differences(old, against: reference, at: []).errors
            row["new_errors"] = Differences(new, against: reference, at: []).errors
        }
        return row
    }

    private func sample(_ seconds: Int, from clips: [Clip]) throws -> (audio: [Float], count: Int) {
        let target = seconds * Self.rate
        var audio = [Float]()
        var count = 0
        let source = seconds == 180 ? clips.dropFirst() : clips[...]
        for clip in source {
            audio += try clip.samples().prefix(target - audio.count)
            count += 1
            if audio.count == target { return (audio, count) }
        }
        throw ReplayError.incomplete
    }

    /// Only use distinct, unedited clips. Probe an extra 500 ms of silence after
    /// intermediate clips so a quiet ending cannot make every subsequent join fail.
    /// This lookahead is never included in the actual audio sent to the recognizer.
    private func continuous(from clips: [Clip]) throws -> (audio: [Float], count: Int) {
        let target = 180 * Self.rate
        var audio = [Float]()
        var count = 0
        let lookahead = [Float](repeating: 0, count: Self.rate / 2)
        for clip in clips {
            let candidate = audio + (try clip.samples().prefix(target - audio.count))
            if Playback.containsPause(candidate.count < target ? candidate + lookahead : candidate) { continue }
            count += 1
            audio = candidate
            if audio.count == target { return (audio, count) }
        }
        throw ReplayError.incomplete
    }

    @Test("三分钟无长停顿压力组", .enabled(
        if: ProcessInfo.processInfo.environment["QECHO_REPLAY_MODE"] == "continuous"))
    func continuousReplay() async throws {
        let ready = await SpeechTranscriptionModel.shared.preload()
        try #require(ready)
        await SpeechTranscriber.preloadTokens()
        let input = try continuous(from: clips())
        let legacy = Playback(legacy: true)
        let current = Playback(legacy: false)
        // No pre-release recognition on this rc5 control. Collect the same input buffers
        // up front and time the entire release path including the actual tail sleep.
        let baseline = try await legacy.run(input.audio, paced: false, waitForTail: true)
        try #require(legacy.cuts.isEmpty)
        var first = legacy.metrics
        first["clips"] = input.count
        try save([first])
        let candidate = try await current.run(input.audio, paced: true)
        let diff = Differences(candidate, against: baseline, at: current.positions)
        try save([first, current.metrics, diff.counts])
    }

    private func save<T: Encodable>(_ data: T) throws {
        let output = try #require(env["QECHO_REPLAY_REPORT"])
        try JSONEncoder().encode(data).write(to: URL(fileURLWithPath: output), options: .atomic)
    }

    @Test("仅显式指定素材时在本机按实际时长回放", .enabled(
        if: ["legacy", "candidate"].contains(ProcessInfo.processInfo.environment["QECHO_REPLAY_MODE"])))
    func paced() async throws {
        let clips = try clips()
        let ready = await SpeechTranscriptionModel.shared.preload()
        try #require(ready)
        await SpeechTranscriber.preloadTokens()
        var results = [[String: Int]]()
        for seconds in [10, 60, 180] {
            let input = try sample(seconds, from: clips)
            let playback = Playback(legacy: env["QECHO_REPLAY_MODE"] == "legacy")
            let text = try await playback.run(input.audio, paced: true)
            try #require(!text.isEmpty)
            results.append(playback.metrics.merging(["seconds": seconds, "clips": input.count]) { _, b in b })
            try save(results)
        }
    }

    /// Compare at the actual splice, not at the end of the overlapping audio buffer.
    /// Only edit counts leave this process. The rc5 transcript is not a ground truth.
    private struct Differences {
        var deleted = 0, inserted = 0, replaced = 0
        var seamDeleted = 0, seamInserted = 0, seamReplaced = 0
        var changedSeams = Set<Int>()
        var repeats = 0, seamRepeats = 0, trailing = 0, runLength = 0, maxInsertion = 0
        var seamRuns = 0
        var phraseRepeats = 0
        var referenceCuts = [Int]()
        struct Dispute {
            let index: Int
            let insert: Bool
            let repeated: Bool
            let candidate: String
            let legacy: String
        }
        var disputed = [Dispute]()
        var errors: Int { deleted + inserted + replaced }

        init(_ text: String, against original: String, at cuts: [Int], usingReferenceCuts: Bool = false) {
            let a = Array(SpeechTranscriptionIntegrationTests.normalized(text))
            let b = Array(SpeechTranscriptionIntegrationTests.normalized(original))
            let columns = b.count + 1
            var distance = [Int](repeating: 0, count: (a.count + 1) * columns)
            for i in 0...a.count { distance[i * columns] = i }
            for j in 0...b.count { distance[j] = j }
            for i in a.indices {
                for j in b.indices {
                    let k = i * columns + j
                    distance[k + columns + 1] = min(distance[k] + (a[i] == b[j] ? 0 : 1),
                                                      distance[k + columns] + 1, distance[k + 1] + 1)
                }
            }
            var i = a.count, j = b.count
            var projection = [Int](repeating: 0, count: a.count + 1)
            while i > 0 || j > 0 {
                projection[i] = j
                let lastRun = runLength
                runLength = 0
                let k = i * columns + j
                if i > 0, j > 0, a[i - 1] == b[j - 1] { i -= 1; j -= 1; continue }
                let position = usingReferenceCuts ? j : i
                let nearby = cuts.filter { abs($0 - position) <= 4 }
                changedSeams.formUnion(nearby)
                let atSeam = nearby.isEmpty ? 0 : 1
                let substitution = i > 0 && j > 0 && distance[k] == distance[k - columns - 1] + 1
                let deletion = j > 0 && distance[k] == distance[k - 1] + 1
                if !usingReferenceCuts, !substitution, let cut = nearby.first, let index = cuts.firstIndex(of: cut) {
                    let repeated = !deletion && ((i > 1 && a[i - 1] == a[i - 2]) || (i < a.count && a[i - 1] == a[i]))
                    let candidate = String(a[max(0, i - (deletion ? 3 : 4))..<min(a.count, i + 3)])
                    let legacy = String(b[max(0, j - (deletion ? 4 : 3))..<min(b.count, j + 3)])
                    disputed.append(Dispute(index: index, insert: !deletion, repeated: repeated,
                                             candidate: candidate, legacy: legacy))
                }
                if substitution {
                    replaced += 1
                    seamReplaced += atSeam
                    i -= 1
                    j -= 1
                } else if deletion {
                    deleted += 1
                    seamDeleted += atSeam
                    j -= 1
                } else {
                    inserted += 1
                    runLength = lastRun + 1
                    maxInsertion = max(maxInsertion, runLength)
                    if i > 1 && a[i - 1] == a[i - 2] || i < a.count && a[i - 1] == a[i] {
                        repeats += 1
                        seamRepeats += atSeam
                    }
                    if !nearby.isEmpty {
                        seamRuns = max(seamRuns, runLength)
                        let start = i - 1, end = start + runLength
                        if runLength >= 2 {
                            let phrase = a[start..<end]
                            let previous = start >= runLength && phrase.elementsEqual(a[(start - runLength)..<start])
                            let following = end + runLength <= a.count && phrase.elementsEqual(a[end..<(end + runLength)])
                            if previous || following { phraseRepeats += 1 }
                        }
                    }
                    if j == b.count { trailing += 1 }
                    seamInserted += atSeam
                    i -= 1
                }
            }
            referenceCuts = cuts.map { projection[min($0, a.count)] }
        }

        var counts: [String: Int] {
            ["errors": errors, "del": deleted, "ins": inserted, "sub": replaced, "seam_del": seamDeleted,
             "seam_ins": seamInserted, "seam_sub": seamReplaced, "changed_seams": changedSeams.count,
             "repeat": repeats, "seam_repeat": seamRepeats, "end_ins": trailing, "max_ins": maxInsertion,
             "seam_run": seamRuns, "seam_phrase_repeat": phraseRepeats]
        }
    }

    /// Run the installed full-precision model on a single window around each
    /// disputed seam, without changing the user's active model or using a server.
    @Test("用本机 FP32 复核接缝增删", .enabled(
        if: ProcessInfo.processInfo.environment["QECHO_REPLAY_MODE"] == "crosscheck"))
    func crosscheck() async throws {
        try #require(SpeechModelLocator.isInstalled(.float32))
        try #require(SpeechModelLocator.resolvedVariant() == .int8)
        let verifier = try SeamVerifier()
        let clips = try clips()
        var results = [[String: Int]]()
        for index in 0..<3 {
            let audio = try index == 2 ? continuous(from: clips).audio : sample(index == 0 ? 60 : 180, from: clips).audio
            let baseline = Playback(legacy: true)
            let candidate = Playback(legacy: false)
            let old = try await baseline.run(audio, paced: false)
            let new = try await candidate.run(audio, paced: false)
            let differences = Differences(new, against: old, at: candidate.positions)
            try #require(candidate.positions.count == candidate.cuts.count)
            for change in differences.disputed {
                let center = candidate.cuts[change.index]
                var metrics = ["group": index, "insert": change.insert ? 1 : 0, "repeat": change.repeated ? 1 : 0]
                for radius in [6, 10] {
                    let start = max(0, center - Self.rate * radius)
                    let end = min(audio.count, center + Self.rate * radius)
                    let local = try await verifier.transcribe(audio[start..<end])
                    let left = local.contains(change.legacy)
                    let right = local.contains(change.candidate)
                    metrics["window_\(radius * 2)"] = left == right ? 0 : (right ? 6 : 5)
                }
                results.append(metrics)
            }
            try save(results)
        }
    }

    @MainActor
    private final class SeamVerifier {
        private let model = ONNXRuntimeWrapper()
        private let tokens: [String]
        private let normalization: URL

        init() throws {
            func file(_ name: String, _ ext: String) throws -> URL {
                let bundle = Bundle.main
                let url = bundle.url(forResource: name, withExtension: ext, subdirectory: "Models/sensevoice-small")
                    ?? bundle.url(forResource: name, withExtension: ext)
                guard let url else { throw ReplayError.incomplete }
                return url
            }
            normalization = try file("am", "mvn")
            tokens = try JSONDecoder().decode([String].self, from: Data(contentsOf: file("tokens", "json")))
            try model.loadModel(from: SpeechModelLocator.fileURL(for: .float32).path)
        }

        func transcribe(_ audio: ArraySlice<Float>) async throws -> String {
            let frames = VoiceCaptureSnapshot(sessionID: UUID(), engineID: UUID(),
                buffers: [audio.withUnsafeBytes { Data($0) }], sampleRate: 16000,
                startFrame: 0, endFrame: Int64(audio.count), wasHandedOff: false)
            guard let input = try await VoiceInputService.recording(from: frames) else { throw ReplayError.invalidAudio }
            let features = try await AudioFeatureExtractor.extractMelFeatures(from: input, cmvnURL: normalization)
            let peaks = try model.runInference(input: [features], language: .zh)
            let pieces = peaks.compactMap { peak -> DictationPiece? in
                guard peak.id > 2, tokens.indices.contains(peak.id), !tokens[peak.id].hasPrefix("<|") else { return nil }
                return DictationPiece(frame: peak.frame, text: tokens[peak.id])
            }
            return SpeechTranscriptionIntegrationTests.normalized(DictationPiece.render(pieces))
        }
    }

    @Test("本地接缝审核，合成稿和历史原始转写分开计数", .enabled(
        if: ProcessInfo.processInfo.environment["QECHO_REPLAY_MODE"] == "audit"))
    func audit() async throws {
        let ready = await SpeechTranscriptionModel.shared.preload()
        try #require(ready)
        var rows = [[String: Int]]()
        let fixtureRoot = try #require(env["QECHO_ASR_FIXTURE_DIR"])
        let urls = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: fixtureRoot),
                                                               includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        try #require(!urls.isEmpty)
        var reference = ""
        var formatted = ""
        var samples = [Float]()
        for order in [urls, Array(urls.reversed()), Array(urls.dropFirst()) + [urls[0]], urls] {
            for url in order {
                let recording = try SpeechTranscriptionIntegrationTests.loadRecording(from: url)
                let audio = try #require(recording)
                reference += try String(contentsOf: url.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)
                let expected = url.deletingPathExtension().appendingPathExtension("expected.txt")
                formatted += try String(contentsOf: FileManager.default.fileExists(atPath: expected.path)
                    ? expected : url.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)
                samples += audio.normalizedSamples()
            }
        }
        rows.append(try await compare(samples, reference: reference, kind: 1, formatted: formatted))
        try save(rows)
        if let longFixture = env["QECHO_LONG_FIXTURE"] {
            let url = URL(fileURLWithPath: longFixture)
            let audio = try SpeechTranscriptionIntegrationTests.loadRecording(from: url)
            let recording = try #require(audio)
            let expected = try String(contentsOf: url.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)
            rows.append(try await compare(recording.normalizedSamples(), reference: expected, kind: 5))
            try save(rows)
        }
        let clips = try clips()
        for seconds in [10, 60, 180] {
            let sample = try sample(seconds, from: clips)
            rows.append(try await compare(sample.audio, reference: nil, kind: 2))
            try save(rows)
        }
        for clip in clips.prefix(12) {
            let hasReference = !clip.record.referenceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let expected = hasReference ? clip.record.referenceText : clip.record.rawText
            rows.append(try await compare(clip.samples(), reference: expected, kind: hasReference ? 4 : 3))
            try save(rows)
        }
    }

    private func compare(_ audio: [Float], reference: String?, kind: Int, formatted: String? = nil) async throws -> [String: Int] {
        let baseline = Playback(legacy: true)
        let candidate = Playback(legacy: false)
        let old = try await baseline.run(audio, paced: false)
        let new = try await candidate.run(audio, paced: false)
        let expected = reference ?? old
        let differences = Differences(new, against: expected, at: candidate.positions)
        let before = Differences(old, against: expected, at: differences.referenceCuts, usingReferenceCuts: true)
        var row = differences.counts
        for (key, count) in before.counts { row["before_" + key] = count }
        if let formatted {
            let check = Differences(new, against: formatted, at: candidate.positions)
            let oldCheck = Differences(old, against: formatted, at: check.referenceCuts, usingReferenceCuts: true)
            row["formatted_reference"] = SpeechTranscriptionIntegrationTests.normalized(formatted).count
            row["formatted_before"] = oldCheck.errors
            row["formatted_errors"] = check.errors
            row["formatted_seam_del"] = check.seamDeleted
            row["formatted_seam_ins"] = check.seamInserted
            row["formatted_seam_sub"] = check.seamReplaced
        }
        row["kind"] = kind
        row["audio_ms"] = Int(Double(audio.count) / 16)
        row["reference"] = SpeechTranscriptionIntegrationTests.normalized(expected).count
        row["seams"] = candidate.positions.count
        row["overlaps"] = candidate.stream.overlap.joins
        row["unanchored"] = candidate.stream.overlap.unanchored
        row["segments"] = candidate.cuts.count
        row["tail_ms"] = candidate.metrics["last_audio_ms"]
        row["legacy_segments"] = baseline.cuts.count
        row["new_chars"] = candidate.committed
        if kind == 3 {
            let compared = Differences(new, against: old, at: candidate.positions)
            for (key, count) in compared.counts { row["vs_legacy_" + key] = count }
        }
        return row
    }

    @MainActor
    private final class Playback {
        let store = VoiceCaptureBufferStore()
        let session = UUID()
        let engine = UUID()
        var time = Date(timeIntervalSince1970: 0)
        lazy var detector = SilenceDetector(now: { [weak self] in self?.time ?? .distantPast })
        var job: Task<Void, Error>?
        var metrics = [String: Int]()
        var result = ""
        var pending = Data()
        var trigger = DictationWindowTrigger()
        let stream: DictationStream
        let legacy: Bool
        var positions = [Int]()
        var committed = 0
        init(legacy: Bool, timing: VoiceStageTiming? = nil, check: ((Data) -> Void)? = nil) {
            if let check {
                stream = DictationStream(language: .zh, timing: timing, decode: { check($0.pcmData); return [] })
            } else {
                stream = DictationStream(language: .zh, timing: timing)
            }
            self.legacy = legacy
            stream.onStableText = { [weak self] delta in
                guard let self else { return }
                if self.committed > 0 {
                    let prefix = self.stream.overlap.lastJoinPrefix ?? ""
                    self.positions.append(self.committed + SpeechTranscriptionIntegrationTests.normalized(prefix).count)
                }
                self.committed += SpeechTranscriptionIntegrationTests.normalized(delta).count
            }
        }
        var natural = false
        var cuts = [Int]()
        private let block = 352 // 22 ms @ 16 kHz
        private let rate = LongDictationReplayTests.rate

        /// Reconstruct release 50 ms after the preceding tap. Real archive PCM
        /// supplies all three remaining blocks. No synthetic post-release silence.
        func released(_ samples: [Float], early: Bool, paced: Bool,
                      timing: VoiceStageTiming) async throws -> String {
            let frames = rate / 10
            let release = samples.count - frames * 3
            guard release > 0 else { throw ReplayError.invalidAudio }
            _ = try store.begin(sessionID: session, engineID: engine, sampleRate: Double(rate),
                                replacing: nil, retainsCompleteRecording: false)
            detector.minimumSilenceDuration = 0.8
            detector.relativeThreshold = 0.25
            detector.maximumAudioGap = 0.3
            detector.onSilenceDetected = { [weak self] _ in self?.natural = true }
            let start = VoiceStageTiming.now
            var gate = VoiceReleaseTail()
            let pressed = Double(release) / Double(rate) + 0.05
            for offset in stride(from: 0, to: release, by: frames) {
                let end = min(offset + frames, release)
                let elapsed = Double(end) / Double(rate)
                if paced { try await wait(until: start + elapsed) }
                time = Date(timeIntervalSince1970: elapsed)
                let level = try feed(samples[offset..<end])
                _ = gate.observe(level: level, seconds: Double(end - offset) / Double(rate), at: elapsed)
            }
            if paced { try await wait(until: start + pressed) }
            time = Date(timeIntervalSince1970: pressed)
            detector.onSilenceDetected = nil
            let waitLimit = detector.remainingReleaseBuffer(0.3)
            let keyUp = VoiceStageTiming.now
            timing.release(at: keyUp)
            if early { gate.begin(wait: waitLimit, threshold: detector.silenceThreshold, at: pressed) }
            var tail = waitLimit
            var accepted = release
            for index in 0..<3 {
                let elapsed = 0.05 + Double(index) * 0.1
                guard elapsed <= waitLimit else { break }
                if paced { try await wait(until: keyUp + elapsed) }
                let slice = samples[accepted..<(accepted + frames)]
                let event = store.append(engineID: engine, sampleRate: Double(rate)) { slice.withUnsafeBytes { Data($0) } }
                guard case let .audio(level) = event else { throw ReplayError.invalidAudio }
                accepted += frames
                if gate.observe(level: level.rms, seconds: level.blockSeconds, at: pressed + elapsed) {
                    tail = elapsed
                    break
                }
            }
            if paced { try await wait(until: keyUp + tail) }
            let final = try #require(store.seal(sessionID: session))
            timing.sealed()
            guard let text = await stream.finish(final) else { throw ReplayError.incomplete }
            metrics = try #require(timing.finish()?.ms)
            metrics["limit"] = Int((tail * 1000).rounded())
            metrics["kept"] = accepted
            metrics["segments"] = cuts.count
            return text
        }

        private func wait(until deadline: Double) async throws {
            let delay = deadline - VoiceStageTiming.now
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        }

        static func containsPause(_ audio: [Float]) -> Bool {
            let check = Playback(legacy: true)
            check.detector.minimumSilenceDuration = 0.8
            check.detector.relativeThreshold = 0.25
            check.detector.onSilenceDetected = { [weak check] _ in check?.natural = true }
            for start in stride(from: 0, to: audio.count, by: check.block) {
                let end = min(audio.count, start + check.block)
                check.time = Date(timeIntervalSince1970: Double(end) / Double(check.rate))
                let rms = audio[start..<end].withUnsafeBytes { VoiceCapturePCM.rms(Data($0)) }
                check.detector.processAudioLevel(rms)
                if check.natural { return true }
            }
            return false
        }

        func run(_ samples: [Float], paced: Bool, waitForTail: Bool = false) async throws -> String {
            _ = try store.begin(sessionID: session, engineID: engine, sampleRate: Double(rate),
                                replacing: nil, retainsCompleteRecording: false)
            detector.minimumSilenceDuration = 0.8
            detector.relativeThreshold = 0.25
            detector.onSilenceDetected = { [weak self] _ in self?.natural = true }
            let start = VoiceStageTiming.now
            for offset in stride(from: 0, to: samples.count, by: block) {
                let end = min(offset + block, samples.count)
                let elapsed = Double(end) / Double(rate)
                if paced {
                    let wait = start + elapsed - VoiceStageTiming.now
                    if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
                }
                time = Date(timeIntervalSince1970: elapsed)
                try feed(samples[offset..<end])
            }
            let release = VoiceStageTiming.now
            let tail = detector.remainingReleaseBuffer(0.3)
            if paced || waitForTail { try await Task.sleep(for: .seconds(tail)) }
            let silence = Data(count: Int((tail * Double(rate)).rounded()) * MemoryLayout<Float>.size)
            _ = store.append(engineID: engine, sampleRate: Double(rate)) { silence }
            let final = try #require(store.seal(sessionID: session))
            if legacy {
                try await job?.value
                try await consume(final, final: true)
            } else {
                guard let text = await stream.finish(final) else { throw ReplayError.incomplete }
                result = text
                metrics["total_work_ms"] = Int((stream.transcriptionSeconds * 1000).rounded())
                metrics["overlaps"] = stream.overlap.joins
                metrics["unanchored"] = stream.overlap.unanchored
                metrics["audio_ms"] = Int((stream.audioSeconds * 1000).rounded())
            }
            let end = VoiceStageTiming.now
            metrics["tail_ms"] = Int((tail * 1000).rounded())
            metrics["after_release_ms"] = Int(((end - release) * 1000).rounded())
            metrics["last_audio_ms"] = Int(final.durationSeconds * 1000)
            metrics["segments_before_release"] = cuts.count
            metrics["chars"] = SpeechTranscriptionIntegrationTests.normalized(result).count
            return result
        }

        @discardableResult
        private func feed(_ samples: ArraySlice<Float>) throws -> Float {
            let event = store.append(engineID: engine, sampleRate: Double(rate)) { samples.withUnsafeBytes { Data($0) } }
            guard case let .audio(level) = event else { throw ReplayError.invalidAudio }
            detector.processAudioLevel(level.rms)
            if !legacy {
                let reason = trigger.observe(seconds: level.blockSeconds, quiet: level.rms < detector.silenceThreshold,
                                             pause: natural)
                natural = false
                if let reason, let snapshot = store.takeSegment(sessionID: session) {
                    cuts.append(Int(snapshot.endFrame))
                    stream.enqueue(snapshot, reason: reason)
                }
                return level.rms
            }
            guard natural, let snapshot = store.takeSegment(sessionID: session) else { return level.rms }
            natural = false
            let previous = job
            job = Task { @MainActor in
                try await previous?.value
                try await self.consume(snapshot, final: false)
                self.cuts.append(SpeechTranscriptionIntegrationTests.normalized(self.result).count)
            }
            return level.rms
        }

        private func consume(_ snapshot: VoiceCaptureSnapshot, final: Bool) async throws {
            let start = VoiceStageTiming.now
            if let audio = try await VoiceInputService.recording(from: snapshot) {
                pending.append(audio.pcmData)
            }
            let input = VoiceRecording(pcmData: pending, sampleRate: Double(rate), channelCount: 1)
            guard input.durationSeconds >= (final && !result.isEmpty ? 0.8 : 0.75) else { return }
            result += try await SpeechTranscriber.transcribe(recording: input, language: .zh)
            pending.removeAll()
            metrics["total_work_ms", default: 0] += Int(((VoiceStageTiming.now - start) * 1000).rounded())
        }
    }
}
