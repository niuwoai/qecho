import Foundation

/// One owner per shortcut. Only enqueue newly captured frames. The overlap is private
/// to ASR and must never reach the history WAV or the audio-duration counter.
@MainActor
final class DictationStream {
    typealias Reason = DictationWindowTrigger.Reason
    typealias Decode = (VoiceRecording) async throws -> [DictationPiece]
    private let timing: VoiceStageTiming?
    private let decode: Decode
    private let language: TranscriptLanguage
    private var pendingJapaneseSpace = false
    private var task: Task<Void, Never>?
    private var closed = false
    private var cancelled = false
    private var pending = Data()
    private var conversionRetry: VoiceCaptureSnapshot?
    private(set) var overlap = DictationOverlap()
    private(set) var rawText = ""
    private(set) var audioSeconds: TimeInterval = 0
    private(set) var transcriptionSeconds: TimeInterval = 0
    private(set) var failure = false
    var onAudio: ((VoiceRecording) -> Void)?
    var review: ReviewCapture?
    private var receivedSamples = 0
    var onStableText: ((String) -> Void)?

    init(language: TranscriptLanguage, timing: VoiceStageTiming? = nil, decode: Decode? = nil) {
        self.timing = timing
        self.language = language
        self.decode = decode ?? { recording in
            try await SpeechTranscriber.transcribeWindow(recording, language: language, timing: timing)
        }
    }

    func enqueue(_ snapshot: VoiceCaptureSnapshot, reason: Reason) {
        guard !closed, reason != .release else { return }
        let previous = task
        task = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !cancelled else { return }
            await process(snapshot, reason: reason)
        }
    }

    func cancel() {
        cancelled = true
        closed = true
        task?.cancel()
        onStableText = nil
        onAudio = nil
    }

    /// The caller's one-shot rules/AI pipeline can only receive a completed transcript.
    func finish(_ snapshot: VoiceCaptureSnapshot) async -> String? {
        guard !closed else { return nil }
        closed = true
        await task?.value
        task = nil
        guard !cancelled else { return nil }
        await process(snapshot, reason: .release)
        guard !cancelled, !failure else { return nil }
        return rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func process(_ snapshot: VoiceCaptureSnapshot, reason: Reason) async {
        guard !failure else { return }
        do {
            if let retry = conversionRetry {
                try await append(retry)
                conversionRetry = nil
            }
            try await append(snapshot)
        } catch {
            guard conversionRetry == nil else { fail(); return }
            conversionRetry = snapshot
            guard reason == .release else { return }
            do {
                try await append(snapshot)
                conversionRetry = nil
            }
            catch { fail(); return }
        }
        guard !cancelled else { return }
        if pending.isEmpty || pending.allSatisfy({ $0 == 0 }) {
            let deferredBase = receivedSamples - (overlap.pcm.count + pending.count) / 2
            pending.removeAll()
            if reason == .release {
                review?.record(overlap.deferred, baseSample: deferredBase,
                               step: AudioFeatureExtractor.samplesPerStep)
                commit(overlap.deferred, final: true)
            }
            return
        }
        do {
            try await recognize(reason)
        } catch {
            guard !cancelled else { return }
            // Keep the original, uncommitted samples on a transient failure. Bound the
            // retry window even if the local model is unavailable for several minutes.
            if reason != .release && pending.count < Self.retryLimit { return }
            do { try await recognize(reason) }
            catch { fail() }
        }
    }

    private static let retryLimit = 24 * Int(VoiceCapturePCM.outputSampleRate) * MemoryLayout<Int16>.stride

    private func append(_ snapshot: VoiceCaptureSnapshot) async throws {
        guard !snapshot.isEmpty, let recording = try await VoiceInputService.recording(from: snapshot, timing: timing),
              !cancelled else { return }
        audioSeconds += recording.durationSeconds
        receivedSamples += recording.pcmData.count / 2
        review?.append(recording)
        onAudio?(recording)
        pending.append(recording.pcmData)
    }

    private func recognize(_ reason: Reason) async throws {
        let input = VoiceRecording(pcmData: overlap.pcm + pending, sampleRate: VoiceCapturePCM.outputSampleRate,
                                   channelCount: 1)
        guard reason == .release || input.durationSeconds >= 0.75 else { return }
        let start = VoiceStageTiming.now
        defer { transcriptionSeconds += VoiceStageTiming.now - start }
        let pieces = try await decode(input)
        guard !cancelled else { return }
        let stable = overlap.accept(pieces, input: input.pcmData,
                                    stepBytes: AudioFeatureExtractor.samplesPerStep * MemoryLayout<Int16>.stride,
                                    continuous: reason == .continuous)
        if overlap.unanchored > 0 { review?.discard() }
        review?.record(stable, baseSample: receivedSamples - input.pcmData.count / 2,
                       step: AudioFeatureExtractor.samplesPerStep)
        pending.removeAll()
        commit(stable, final: reason == .release)
    }

    private func commit(_ pieces: [DictationPiece], final: Bool) {
        var delta = DictationPiece.render(pieces, trim: false)
        if language == .ja {
            // 下一段的首字决定是否保留上一段末尾的英语分词空格。
            let prefix = String(rawText.suffix(1))
            delta = String(DictationPiece.japaneseText(prefix + (pendingJapaneseSpace ? " " : "") + delta)
                .dropFirst(prefix.count))
            pendingJapaneseSpace = !final && delta.last == " "
            if pendingJapaneseSpace { delta.removeLast() }
        }
        if (rawText.isEmpty || rawText.last == " ") && delta.first == " " { delta.removeFirst() }
        if final && delta.last == " " { delta.removeLast() }
        guard !delta.isEmpty else { return }
        rawText += delta
        onStableText?(delta)
    }

    private func fail() {
        failure = true
        print("[VoiceCapture] event=segmented_recognition_failed")
    }
}
