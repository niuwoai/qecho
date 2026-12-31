import Foundation
import os
import Testing
@testable import musetype

@MainActor
struct DictationStreamTests {
    private func capture(_ milliseconds: Int) -> VoiceCaptureSnapshot {
        let frames = milliseconds * 16
        let pcm = [Float](repeating: 0.1, count: frames)
        return VoiceCaptureSnapshot(sessionID: UUID(), engineID: UUID(), buffers: [pcm.withUnsafeBytes { Data($0) }],
                                    sampleRate: 16000, startFrame: 0, endFrame: Int64(frames), wasHandedOff: false)
    }

    private func pieces(_ text: String, start: Int) -> [DictationPiece] {
        text.enumerated().map { DictationPiece(frame: start + $0.offset * 3, text: String($0.element)) }
    }

    @Test func pauseTakesPriorityAndContinuousAudioIsBounded() {
        var trigger = DictationWindowTrigger()
        #expect(trigger.observe(seconds: 1, quiet: true, pause: true) == .pause)
        #expect(trigger.observe(seconds: 7, quiet: true, pause: false) == nil)
        #expect(trigger.observe(seconds: 1, quiet: true, pause: false) == .continuous)
        #expect(trigger.observe(seconds: 8, quiet: false, pause: false) == nil)
        #expect(trigger.observe(seconds: 1, quiet: false, pause: false) == .continuous)
    }

    @Test func ctcKeepsFramePositionsAcrossBlanks() {
        let peaks = ONNXRuntimeWrapper.ctcPeaks(from: [0, 9, 9, 0, 9, 2, 0])
        #expect(peaks == [CTCPeak(id: 9, frame: 1), CTCPeak(id: 9, frame: 4), CTCPeak(id: 2, frame: 5)])
    }

    @Test func overlapUsesTimeAndPreservesRealRepeats() {
        var state = DictationOverlap()
        let data = Data(count: 200)
        let head = state.accept(pieces("好", start: 20) + pieces("谢谢看看100", start: 71),
                                input: data, stepBytes: 2, continuous: true)
        let end = state.accept(pieces("谢谢看看100", start: 12) + pieces("谢谢", start: 48),
                               input: data, stepBytes: 2, continuous: false)
        #expect(DictationPiece.render(head) == "好")
        #expect(DictationPiece.render(end) == "谢谢看看100谢谢")
        #expect(state.unanchored == 0)
        #expect(state.pcm.isEmpty)
    }

    @Test func noCommonWordUsesSharedGapWithoutDeletingSimilarWords() {
        var state = DictationOverlap()
        let audio = Data(count: 200)
        _ = state.accept(pieces("回头", start: 62), input: audio, stepBytes: 2, continuous: true)
        let final = state.accept(pieces("回头", start: 34), input: audio, stepBytes: 2, continuous: false)
        #expect(DictationPiece.render(final) == "回头回头")
        #expect(state.unanchored == 1)
    }

    @Test func emptyFollowingHypothesisKeepsDeferredSpeech() {
        var state = DictationOverlap()
        let audio = Data(count: 200)
        _ = state.accept(pieces("尾音", start: 89), input: audio, stepBytes: 2, continuous: true)
        let result = state.accept([], input: audio, stepBytes: 2, continuous: false)
        #expect(DictationPiece.render(result) == "尾音")
    }

    @Test func shortTailAndDuplicateRelease() async {
        var count = 0
        let stream = DictationStream(language: .zh) { _ in
            count += 1
            return self.pieces(count == 1 ? "开始" : "好", start: 1)
        }
        stream.enqueue(capture(1500), reason: .pause)
        let text = await stream.finish(capture(250))
        #expect(text == "开始好")
        let duplicate = await stream.finish(capture(250))
        #expect(duplicate == nil)
        #expect(count == 2)
    }

    @Test func overlapIsNotArchivedTwiceAndFinalizationRunsOnce() async {
        var inputs = [Double]()
        var archived = Data()
        var live = ""
        var corrected = [String]()
        let stream = DictationStream(language: .zh) { audio in
            inputs.append(audio.durationSeconds)
            if inputs.count == 1 { return self.pieces("答", start: 5) + self.pieces("谢谢", start: 73) }
            return self.pieces("谢谢", start: 13) + self.pieces("你", start: 44)
        }
        let review = ReviewCapture(language: "zh", generation: 1)
        stream.review = review
        stream.onAudio = { archived.append($0.pcmData) }
        stream.onStableText = { live += $0 }
        stream.enqueue(capture(6000), reason: .continuous)
        await Task.yield()
        #expect(corrected.isEmpty)
        for _ in 0..<2 {
            if let complete = await stream.finish(capture(300)) { corrected.append(complete) }
        }
        #expect(corrected == ["答谢谢你"])
        #expect(live == "答谢谢你")
        #expect(inputs == [6, 2.7])
        #expect(archived.count == 6300 * 32)
        let snapshot = review.take()
        #expect(snapshot.pcm == archived)
        #expect(snapshot.peaks.map(\.ms) == [60, 4140, 4320, 6000])
        #expect(abs(stream.audioSeconds - 6.3) < 0.001)
    }

    @Test func japaneseStreamKeepsEnglishWordBreaksAndJoinsKana() async {
        var words = ["今日 は ", "いい 天気。 Mac ", "Book を 使い ます。"]
        let stream = DictationStream(language: .ja) { _ in self.pieces(words.removeFirst(), start: 2) }
        var live = ""
        stream.onStableText = { live += $0 }
        stream.enqueue(capture(1000), reason: .pause)
        stream.enqueue(capture(1000), reason: .pause)
        let final = await stream.finish(capture(500))
        #expect(final == "今日はいい天気。 Mac Book を使います。")
        #expect(live == final)
    }

    @Test func immediateReleaseFlushesDeferredText() async {
        let stream = DictationStream(language: .zh) { _ in self.pieces("结尾", start: 85) }
        stream.enqueue(capture(6000), reason: .continuous)
        let final = await stream.finish(capture(0))
        #expect(final == "结尾")
    }

    @Test func retriesUncommittedSamplesWithoutDuplicatingHistory() async {
        var attempts = 0
        let stream = DictationStream(language: .zh) { recording in
            attempts += 1
            if attempts == 1 { throw VoiceCaptureError.invalidAudioFormat }
            #expect(recording.pcmData.count == 1300 * 32)
            return self.pieces("完整", start: 4)
        }
        stream.enqueue(capture(1000), reason: .pause)
        let final = await stream.finish(capture(300))
        #expect(final == "完整")
        #expect(abs(stream.audioSeconds - 1.3) < 0.001)
    }

    @Test func onlyCompletedDictationMakesOneCorrectionRequest() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DictationRequestMock.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = SomeIMCorrectionClient(session: session)
        DictationRequestMock.posts.withLock { $0 = 0 }
        var words = ["明天", "开会", "谢谢"]
        let stream = DictationStream(language: .zh) { _ in
            #expect(DictationRequestMock.posts.withLock { $0 } == 0)
            return self.pieces(words.removeFirst(), start: 2)
        }
        stream.enqueue(capture(1500), reason: .pause)
        stream.enqueue(capture(1500), reason: .pause)
        for _ in 0..<2 {
            if let text = await stream.finish(capture(500)) {
                #expect(text == "明天开会谢谢")
                let reply = try await client.correct(text, structured: false)
                #expect(reply == "明天开会，谢谢。")
            }
        }
        #expect(DictationRequestMock.posts.withLock { $0 } == 1)
    }

    @Test func cancellationInvalidatesQueuedWindows() async {
        var emitted = 0
        let stream = DictationStream(language: .zh) { _ in self.pieces("撤销", start: 2) }
        stream.onStableText = { _ in emitted += 1 }
        stream.enqueue(capture(6000), reason: .continuous)
        stream.enqueue(capture(6000), reason: .continuous)
        stream.cancel()
        let final = await stream.finish(capture(300))
        #expect(final == nil)
        #expect(emitted == 0)
    }
}

private final class DictationRequestMock: URLProtocol, @unchecked Sendable {
    static let posts = OSAllocatedUnfairLock(initialState: 0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if request.httpMethod == "POST" { Self.posts.withLock { $0 += 1 } }
        let response = HTTPURLResponse(url: SomeIMCorrectionClient.endpoint, statusCode: 200,
                                       httpVersion: nil, headerFields: ["Content-Type": "text/plain"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("明天开会，谢谢。".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
