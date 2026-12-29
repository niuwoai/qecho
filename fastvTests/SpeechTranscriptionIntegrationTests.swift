//
//  SpeechTranscriptionIntegrationTests.swift
//  fastvTests
//
//  真机端到端识别验证：跑的是 App 自己的完整链路（kaldi-native-fbank → LFR → CMVN →
//  ONNX Runtime → CTC 解码），而不是任何离线复现。
//
//  换 int8 加速版模型时必须过这一关：离线用 Python 复现的特征证明不了 App 的 fbank
//  实现在量化模型上同样稳。
//
//  依赖两个外部条件，缺任一条自动跳过（CI 与普通开发机默认跳过）：
//  - 本机已安装语音模型（`~/Library/Application Support/<应用名>/Models/sensevoice-small/`）；
//  - 环境变量 `QECHO_ASR_FIXTURE_DIR` 指向一个目录，内含 16kHz 单声道 wav 与同名 .txt 参考文本。
//  - 可选同名 .expected.txt：仅忽略首尾空白，严格校验完整输出，用于金额等关键内容。
//
//  跑法（xcodebuild 不会把 shell 环境透传给测试进程，必须加 TEST_RUNNER_ 前缀）：
//    TEST_RUNNER_QECHO_ASR_FIXTURE_DIR=/path/to/fixtures bash scripts/run_unit_tests.sh
//

import Testing
import Foundation
@testable import musetype

@Suite("语音识别端到端", .serialized)
struct SpeechTranscriptionIntegrationTests {

    /// 参考文本与识别结果的字符错误率上限。
    /// TTS 合成的普通话在 SenseVoice 上本来就有几个百分点的错字（例如「调大」听成「掉大」），
    /// 这里卡的是「模型没坏」，不是「模型完美」。
    private static let maxCharacterErrorRate = 0.06

    private struct Fixture {
        let name: String
        let recording: VoiceRecording
        let reference: String
        let expected: String?
    }

    /// 读取 16kHz 单声道 Int16 wav，转成语音输入实际使用的 `VoiceRecording`。
    /// 按 RIFF 块遍历找 data 块，不假定固定的 44 字节头（afconvert 会写额外块）。
    static func loadRecording(from url: URL) throws -> VoiceRecording? {
        let data = try Data(contentsOf: url)
        guard data.count > 12,
              data[0..<4].elementsEqual(Array("RIFF".utf8)),
              data[8..<12].elementsEqual(Array("WAVE".utf8)) else {
            return nil
        }
        var offset = 12
        var sampleRate: Double = 16000
        var channels = 1
        while offset + 8 <= data.count {
            let chunkID = data[offset..<(offset + 4)]
            let chunkSize = Int(data[(offset + 4)..<(offset + 8)].withUnsafeBytes {
                $0.loadUnaligned(as: UInt32.self).littleEndian
            })
            let bodyStart = offset + 8
            guard bodyStart + chunkSize <= data.count else { break }
            if chunkID.elementsEqual(Array("fmt ".utf8)), chunkSize >= 16 {
                let body = data[bodyStart..<(bodyStart + chunkSize)]
                channels = Int(body[body.startIndex + 2..<body.startIndex + 4].withUnsafeBytes {
                    $0.loadUnaligned(as: UInt16.self).littleEndian
                })
                sampleRate = Double(body[body.startIndex + 4..<body.startIndex + 8].withUnsafeBytes {
                    $0.loadUnaligned(as: UInt32.self).littleEndian
                })
            } else if chunkID.elementsEqual(Array("data".utf8)) {
                let pcm = Data(data[bodyStart..<(bodyStart + chunkSize)])
                return VoiceRecording(pcmData: pcm, sampleRate: sampleRate, channelCount: channels)
            }
            offset = bodyStart + chunkSize + (chunkSize % 2)
        }
        return nil
    }

    /// 素材目录：没配就说明这台机器不跑这条集成测试。
    private static var fixtureDirectory: String? {
        let directory = ProcessInfo.processInfo.environment["QECHO_ASR_FIXTURE_DIR"]
        guard let directory, !directory.isEmpty else { return nil }
        return directory
    }

    /// 只有「配了素材目录」且「本机装了模型」时才启用，其余情况整条测试跳过而不是失败。
    static var isEnabled: Bool {
        fixtureDirectory != nil && SpeechModelLocator.hasAnyModel()
    }

    private static func loadFixtures() throws -> [Fixture] {
        guard let directory = fixtureDirectory else {
            return []
        }
        let directoryURL = URL(fileURLWithPath: directory)
        let entries = try FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)
        return try entries
            .filter { $0.pathExtension.lowercased() == "wav" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { audioURL in
                let referenceURL = audioURL.deletingPathExtension().appendingPathExtension("txt")
                guard let reference = try? String(contentsOf: referenceURL, encoding: .utf8),
                      let recording = try loadRecording(from: audioURL) else { return nil }
                let expectedURL = audioURL.deletingPathExtension().appendingPathExtension("expected.txt")
                let expected = FileManager.default.fileExists(atPath: expectedURL.path)
                    ? try String(contentsOf: expectedURL, encoding: .utf8) : nil
                return Fixture(
                    name: audioURL.lastPathComponent,
                    recording: recording,
                    reference: reference.trimmingCharacters(in: .whitespacesAndNewlines),
                    expected: expected
                )
            }
    }

    /// 去掉标点与空白，只比内容——标点由模型另行判定，不该算进错字率。
    static func normalized(_ text: String) -> String {
        let dropped = CharacterSet(charactersIn: " \t\n，。、？！：；,.?!:;\"'“”‘’()（）")
        return text.unicodeScalars.filter { !dropped.contains($0) }.map(String.init).joined().lowercased()
    }

    /// 关键内容的显式预期不能复用 CER 的去标点逻辑，避免 50.00 与 5000 被视为相同。
    static func matchesExpectedText(_ recognized: String, expected: String) -> Bool {
        recognized.trimmingCharacters(in: .whitespacesAndNewlines)
            == expected.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func editDistance(_ lhs: [Character], _ rhs: [Character]) -> Int {
        var previous = Array(0...rhs.count)
        for (i, left) in lhs.enumerated() {
            var current = [i + 1]
            for (j, right) in rhs.enumerated() {
                current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (left == right ? 0 : 1)))
            }
            previous = current
        }
        return previous[rhs.count]
    }

    /// 仅在手动验证发布时请求线上接口。只允许合成样例的固定文字离开测试进程。
    @MainActor @Test(
        "本地转写的合成短句可通过 some.im 校正且不触发回退",
        .enabled(if: ProcessInfo.processInfo.environment["QECHO_LIVE_CORRECTION"] == "1", "默认不访问在线校正")
    )
    func correctsSyntheticSpeechOnline() async throws {
        let directory = try #require(Self.fixtureDirectory)
        let url = URL(fileURLWithPath: directory).appendingPathComponent("02_repeated.wav")
        let sample = try Self.loadRecording(from: url)
        let recording = try #require(sample)
        let transcript = try await SpeechTranscriber.transcribe(recording: recording, language: .zh)
        let plain = Self.normalized(transcript)
        let isSynthetic = plain == "谢谢我再看看这个问题请你帮帮忙"
        try #require(isSynthetic, "识别结果不在合成测试白名单内，已停止发送")
        let reply = try await SomeIMCorrectionClient.live.correct(plain, structured: false)
        let result = OllamaService.evaluateOptimizationOutput(reply, originalText: plain)
        #expect(!result.didFallback)
        #expect(result.text != plain)
        #expect(result.text.contains("问题"))
        #expect(result.text.contains("帮"))
    }

    @Test(
        "已安装的模型能在 App 自己的管线上跑通，且错字率在阈值内",
        .enabled(if: SpeechTranscriptionIntegrationTests.isEnabled, "未配置素材目录或本机没装模型")
    )
    func transcribesFixturesWithInstalledModel() async throws {
        let fixtures = try Self.loadFixtures()
        try #require(!fixtures.isEmpty, "素材目录里没有成对的 wav + txt")

        let variant = SpeechModelLocator.resolvedVariant()
        print("🧪 [ASR 集成测试] 使用变体: \(variant?.rawValue ?? "无")，线程数: \(ONNXRuntimeWrapper.recommendedIntraOpThreadCount())，标准 CTC 解码")

        // 先把模型加载与预热做掉，让计时只反映「用户松键后真正要等的那段」
        _ = await SpeechTranscriptionModel.shared.preload()

        var totalErrors = 0
        var totalCharacters = 0
        var elapsedTimes: [Double] = []
        for fixture in fixtures {
            // 走 transcribe(recording:)，也就是语音输入真正用的内存录音路径；
            // transcribe(audioURL:) 会多一次 AVAsset 转码，不代表用户的等待。
            let start = CFAbsoluteTimeGetCurrent()
            let transcript = try await SpeechTranscriber.transcribe(
                recording: fixture.recording,
                language: .zh
            )
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            elapsedTimes.append(elapsed)

            let hypothesis = Array(Self.normalized(transcript))
            let reference = Array(Self.normalized(fixture.reference))
            let errors = Self.editDistance(hypothesis, reference)
            totalErrors += errors
            totalCharacters += reference.count

            let audioSeconds = fixture.recording.durationSeconds
            print(String(
                format: "🧪 [ASR 集成测试] %@  语音 %.1fs  识别 %.3fs  实时率 %.2f  错字 %d/%d  → %@",
                fixture.name, audioSeconds, elapsed, elapsed / max(audioSeconds, 0.001),
                errors, reference.count, transcript
            ))
            #expect(!transcript.isEmpty, "\(fixture.name) 识别结果为空")
            if let expected = fixture.expected {
                #expect(Self.matchesExpectedText(transcript, expected: expected),
                        "\(fixture.name) 关键内容不符合预期")
            }
        }

        let sorted = elapsedTimes.sorted()
        print(String(format: "🧪 [ASR 集成测试] 识别耗时中位数 %.3fs，最慢 %.3fs",
                     sorted[sorted.count / 2], sorted.last ?? 0))

        let characterErrorRate = Double(totalErrors) / Double(max(1, totalCharacters))
        print(String(format: "🧪 [ASR 集成测试] 总字错率 %.2f%%（阈值 %.2f%%）",
                     characterErrorRate * 100, Self.maxCharacterErrorRate * 100))
        #expect(characterErrorRate <= Self.maxCharacterErrorRate)
    }
}

extension SpeechTranscriptionIntegrationTests {
    /// 用 macOS Kyoko 合成 sample0.wav … sample11.wav，16 kHz 单声道。仅本机验证。
    @Test("日语短句和长句对照", .enabled(if: ProcessInfo.processInfo.environment["QECHO_JA_FIXTURES"] != nil))
    func japaneseDictation() async throws {
        let directory = try #require(ProcessInfo.processInfo.environment["QECHO_JA_FIXTURES"])
        let references = [
            "おはようございます。",
            "ありがとうございます。",
            "よろしくお願いします。",
            "お疲れ様でした。",
            "明日の会議は午前十時からです。",
            "来週の月曜日に東京駅で会いましょう。",
            "資料を確認してからメールで送ってください。",
            "今日はとてもいい天気ですね。",
            "新しいパソコンで日本語の音声入力を試しています。",
            "このアプリはインターネットに接続しなくても使えます。",
            "すみません、もう一度ゆっくり説明していただけますか。",
            "今日は朝から雨が降っていたので、いつもより少し早く家を出ました。駅に着いたときにはもう雨がやんでいました。",
        ]
        _ = await SpeechTranscriptionModel.shared.preload()
        for language in [TranscriptLanguage.auto, .ja] {
            var total = 0
            var errors = 0
            for (index, reference) in references.enumerated() {
                let path = URL(fileURLWithPath: directory).appendingPathComponent("sample\(index).wav")
                let recording = try Self.loadRecording(from: path)
                let input = try #require(recording)
                let text = try await SpeechTranscriber.transcribe(recording: input, language: language)
                let expected = Array(Self.normalized(reference))
                let distance = Self.editDistance(expected, Array(Self.normalized(text)))
                total += expected.count
                errors += distance
                print("JA-ASR \(language.rawValue) \(index) \(distance)/\(expected.count) \(text)")
                if language == .ja {
                    #expect(!text.isEmpty)
                    #expect(!text.contains(" "))
                    if index == 0 || index == 1 { #expect(text == reference) }
                }
            }
            print("JA-CER \(language.rawValue) \(errors)/\(total)")
        }
    }
}
