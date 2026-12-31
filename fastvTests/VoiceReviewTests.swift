import Foundation
import Testing
@testable import musetype

@MainActor
struct VoiceReviewTests {
    private func sample(_ sentence: String) -> ReviewCapture.Snapshot {
        let capture = ReviewCapture(language: "zh", generation: 1)
        let signal = (0..<80_000).map { Int16(2000 * sin(Double($0) * 0.1)) }
        capture.append(VoiceRecording(pcmData: signal.withUnsafeBytes { Data($0) }, sampleRate: 16000, channelCount: 1))
        let pieces = sentence.enumerated().map { DictationPiece(frame: 10 + $0.offset * 4, text: String($0.element)) }
        capture.record(pieces, baseSample: 16000, step: AudioFeatureExtractor.samplesPerStep)
        return capture.take()
    }

    @Test func consentPersistsAndInvalidatesInFlightAudio() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sharing = ReviewSharing(defaults: defaults)
        #expect(sharing.choice == nil)
        #expect(sharing.begin(language: "zh") == nil)
        sharing.set(true)
        #expect(sharing.begin(language: "ja") == nil)
        let capture = try #require(sharing.begin(language: "zh"))
        sharing.set(false)
        #expect(capture.take().invalid)
        #expect(ReviewSharing(defaults: defaults).choice == false)
    }

    @Test func timingUsesActualPeaksAndUnicodeScalars() throws {
        let text = "🙂我用维勒姆跑模型"
        let timeline = try #require(ReviewTimeline(sample(text), raw: text))
        let clip = try #require(timeline.clip(3..<6))
        #expect(clip.time == 600..<1140)
        #expect(clip.pcm.count == 1740 * 32)
        #expect(String(String.UnicodeScalarView(Array(clip.text.unicodeScalars)[clip.range])) == "维勒姆")
        #expect(ReviewTimeline(sample(text), raw: "已改写") == nil)
        #expect(timeline.clip(0..<40) == nil)
    }

    @Test func noWholeRecordingFallback() throws {
        let snapshot = ReviewCapture.Snapshot(pcm: Data(count: 32_000), peaks: [("凯", 300), ("斯", 500)])
        let timeline = try #require(ReviewTimeline(snapshot, raw: "凯斯"))
        #expect(timeline.clip(0..<2) == nil)
        #expect(ReviewSampler.sensitive("今天的验证码是九八七六"))
        #expect(ReviewSampler.sensitive("请联系 138 0000 0000"))
    }

    @Test func budgetSurvivesRestartAndDoesNotDependOnReceipts() throws {
        var budget = ReviewSharing.Budget()
        budget.reserve("VLLM", priority: 45)
        #expect(!budget.permits("vllm", priority: 80))
        #expect(!budget.permits("another", priority: 45))
        #expect(budget.permits("another", priority: 65))
        for index in 1...4 { budget.reserve("term\(index)", priority: 80) }
        let restored = try JSONDecoder().decode(ReviewSharing.Budget.self, from: JSONEncoder().encode(budget))
        #expect(!restored.permits("new", priority: 100))
    }

    @Test func scoringAndMasking() async throws {
        #expect(ReviewSampler.priority(1, varied: true, consistent: true) == nil)
        #expect(ReviewSampler.priority(2, varied: true, consistent: false) == 45)
        #expect(ReviewSampler.priority(3, varied: true, consistent: false) == 65)
        #expect(ReviewSampler.priority(2, varied: true, consistent: true) == 60)
        #expect(ReviewSampler.priority(200, varied: true, consistent: true) == 100)
        let sampler = ReviewSampler(resource: nil, dictionary: ["我用", "模型", "重启", "服务"])
        let text = "我用维勒姆跑模型"
        for _ in 0..<3 {
            let noRepeat = await sampler.propose(sample(text), raw: text, known: [], ai: nil, excluded: [])
            #expect(noRepeat == nil)
        }
        let next = "重启维勒姆服务"
        let masked = await sampler.propose(sample(next), raw: next, known: ["维勒姆"], ai: nil, excluded: [])
        #expect(masked == nil)
        let found = await sampler.propose(sample(next), raw: next, known: [], ai: nil, excluded: [])
        #expect(found?.word == "维勒姆")
        #expect(found?.priority == 45)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["QECHO_ASR_FIXTURE_DIR"] != nil))
    func actualChineseSpeechFindsModelPhrase() async throws {
        let directory = try #require(ProcessInfo.processInfo.environment["QECHO_ASR_FIXTURE_DIR"])
        let file = URL(fileURLWithPath: directory).appendingPathComponent("05_terms.wav")
        let loaded = try SpeechTranscriptionIntegrationTests.loadRecording(from: file)
        let audio = try #require(loaded)
        let capture = ReviewCapture(language: "zh", generation: 0)
        capture.append(audio)
        let raw = try await SpeechTranscriber.transcribe(recording: audio, language: .zh, review: capture)
        let match = try #require(raw.range(of: "模型推理"))
        let lower = raw.unicodeScalars.distance(from: raw.startIndex, to: match.lowerBound)
        let timeline = try #require(ReviewTimeline(capture.take(), raw: raw))
        let clip = try #require(timeline.clip(lower..<(lower + 4)))
        #expect(clip.pcm.count < audio.pcmData.count)
        let played = VoiceRecording(pcmData: clip.pcm, sampleRate: 16000, channelCount: 1)
        let result = try await SpeechTranscriber.transcribe(recording: played, language: .zh)
        #expect(result.contains("模型推理"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["QECHO_REVIEW_PORT"] != nil))
    func loopback() async throws {
        let port = try #require(UInt16(ProcessInfo.processInfo.environment["QECHO_REVIEW_PORT"] ?? ""))
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/api/v1/public/qecho"))
        let client = ReviewClient(base: url)
        let sampler = ReviewSampler(resource: InputMethodInstaller.shared.embeddedIMEURL?.appendingPathComponent("Contents/Resources/RimeData/pinyin_simp.dict.yaml"))
        var selected: ReviewProposal?
        for text in ["我用维勒姆跑模型", "今天把维勒姆部署好", "重启维勒姆服务"] {
            selected = await sampler.propose(sample(text), raw: text, known: [], ai: nil, excluded: [])
        }
        let proposal = try #require(selected)
        try #require(proposal.word == "维勒姆" && proposal.priority == 65)
        let reply = try await client.detect(proposal, language: "zh")
        let ticket = try #require(reply)
        let id = UUID().uuidString.lowercased()
        let deletion = (UUID().uuidString + UUID().uuidString).lowercased().replacingOccurrences(of: "-", with: "")
        try await client.upload(proposal.clip, ticket: ticket, id: id, language: "zh", model: "int8",
                                version: "2.11.0-rc1", deletion: deletion)
        try await client.withdraw(id: id, deletion: deletion)
    }
}
