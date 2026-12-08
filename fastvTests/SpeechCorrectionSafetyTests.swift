import Foundation
import Testing
@testable import musetype

@Suite("解码与纠错安全")
@MainActor
final class SpeechCorrectionSafetyTests {
    private let suiteName: String
    private let defaults: UserDefaults

    init() {
        let name = "SpeechCorrectionSafetyTests-" + UUID().uuidString
        suiteName = name
        defaults = UserDefaults(suiteName: name)!
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

    private func manager() -> CommonMistakeManager {
        defaults.set(true, forKey: "commonMistakeEnableAutoCorrection")
        return CommonMistakeManager(defaults: defaults)
    }

    @Test("本地纠错保留语义、叠词和数字", arguments: [
        "这次可能不会失败，你应该保留这个选项，大概明天到。",
        "请好好检查，慢慢输入，天天使用，一一对应。",
        "谢谢，我再看看这个问题，请你帮帮忙。",
        "这个这个不能删，那个那个也不能删。",
        "一一列出，二二分组，千千万万，年年月月。",
        "预算5000元，编号100，版本1.1.0，十进制3.14。"
    ])
    func preservesMeaning(_ text: String) {
        let store = manager()
        let service = TextCorrectionService(mistakeManager: store)
        #expect(service.correctText(text) == text)
    }

    @Test("旧版规则迁移幂等并保留用户记录", arguments: [1, 2, 3])
    func migratesLegacyRules(version: Int) throws {
        let date = Date(timeIntervalSince1970: 100)
        let safe = CommonMistake(wrong: "open ai", correct: "OpenAI", frequency: 12,
            confidence: 0.7, createdAt: date, lastUpdated: date, isBuiltIn: true,
            isEnabled: false, category: .terminology)
        let dangerous = CommonMistake(wrong: "可能", correct: "", isBuiltIn: true, category: .filler)
        let repetition = CommonMistake(wrong: "好好", correct: "好", isBuiltIn: true, category: .repetition)
        let custom = CommonMistake(wrong: "可能", correct: "", frequency: 9,
            confidence: 0.8, createdAt: date, lastUpdated: date, category: .filler)
        let customized = CommonMistake(wrong: "好好", correct: "自定义", category: .other)
        let customTerm = CommonMistake(wrong: "git hub", correct: "GitHub", isEnabled: false, category: .other)
        let unknown = CommonMistake(wrong: "旧版专用词", correct: "专用词", isBuiltIn: true, category: .other)
        let original = [safe, dangerous, repetition, custom, customized, customTerm, unknown]
        defaults.set(try JSONEncoder().encode(original), forKey: "commonMistakes")
        defaults.set(true, forKey: "hasInitializedBuiltInRules_v\(version)")
        defaults.set(false, forKey: "commonMistakeEnableAutoCorrection")

        let first = CommonMistakeManager(defaults: defaults)
        #expect(!first.enableAutoCorrection)
        #expect(!first.mistakes.contains { $0.id == dangerous.id || $0.id == repetition.id })
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for preserved in [safe, custom, customized, customTerm, unknown] {
            let actual = try #require(first.mistakes.first { $0.id == preserved.id })
            #expect(try encoder.encode(actual) == encoder.encode(preserved))
        }
        #expect(first.mistakes.filter { $0.wrong == "git hub" && $0.correct == "GitHub" }.count == 1)
        let firstIDs = first.mistakes.map(\.id)
        let second = CommonMistakeManager(defaults: defaults)
        #expect(second.mistakes.map(\.id) == firstIDs)
        #expect(second.matchingCorrections(in: "open ai git hub", limit: 20).isEmpty)
        var enabledCustom = try #require(second.mistakes.first { $0.id == customTerm.id })
        enabledCustom.isEnabled = true
        second.update(enabledCustom)
        #expect(second.matchingCorrections(in: "git hub", limit: 20).count == 1)
        #expect(second.matchingCorrections(in: "GIT HUB", limit: 20).isEmpty)
    }

    @Test("损坏和未知版本词库不被迁移覆盖", arguments: [false, true])
    func preservesUnreadableStorage(unknownCategory: Bool) throws {
        let record = CommonMistake(wrong: "测试词", correct: "目标词")
        let encoded = try JSONEncoder().encode([record])
        let data: Data
        if unknownCategory {
            let json = try #require(String(data: encoded, encoding: .utf8))
            data = Data(json.replacingOccurrences(of: "其他", with: "未来类别").utf8)
        } else {
            data = Data("not-json".utf8)
        }
        defaults.set(data, forKey: "commonMistakes")
        let first = CommonMistakeManager(defaults: defaults)
        first.addOrUpdate(wrong: "合成输入", correct: "合成输出")
        _ = CommonMistakeManager(defaults: defaults)
        #expect(defaults.data(forKey: "commonMistakes") == data)
        #expect(!defaults.bool(forKey: "hasInitializedBuiltInRules_v4"))
    }

    @Test("关键内容检查保留小数点、负号和百分号")
    func expectedTextPreservesNumericMeaning() {
        #expect(!SpeechTranscriptionIntegrationTests.matchesExpectedText("转账5000元", expected: "转账50.00元"))
        #expect(!SpeechTranscriptionIntegrationTests.matchesExpectedText("转账50.00元", expected: "转账-50.00元"))
        #expect(!SpeechTranscriptionIntegrationTests.matchesExpectedText("折扣50", expected: "折扣50%"))
        #expect(SpeechTranscriptionIntegrationTests.matchesExpectedText(" 转账50.00元。\n", expected: "转账50.00元。"))
    }

    @Test("历史词库类型异常时不当作首次运行覆盖")
    func preservesUnexpectedStorageType() {
        defaults.set("invalid-storage-type", forKey: "commonMistakes")
        let store = CommonMistakeManager(defaults: defaults)
        store.addOrUpdate(wrong: "合成输入", correct: "合成输出")
        #expect(defaults.string(forKey: "commonMistakes") == "invalid-storage-type")
        #expect(!defaults.bool(forKey: "hasInitializedBuiltInRules_v4"))
    }

    @Test("术语替换不被后续普通规则覆盖，且不进行连锁改写")
    func protectsTerminologyAndOriginalRanges() {
        let store = manager()
        store.addOrUpdate(wrong: "hello", correct: "hello-term", confidence: 0.1, category: .terminology)
        store.addOrUpdate(wrong: "hello", correct: "ordinary", confidence: 0.99)
        #expect(store.applyCorrections(to: "🙂hello world") == "🙂hello-term world")
        let hints = store.matchingCorrections(in: "hello world", limit: 20)
        #expect(hints.count == 1)
        #expect(hints.first?.correct == "hello-term")
        store.addOrUpdate(wrong: "foo", correct: "bar")
        store.addOrUpdate(wrong: "bar", correct: "baz")
        #expect(store.applyCorrections(to: "foo bar") == "bar baz")
        store.addOrUpdate(wrong: "cash", correct: "$1\\value", category: .terminology)
        #expect(store.applyCorrections(to: "cash") == "$1\\value")
    }

    @Test("AI 先筛选启用且命中的规则，再按术语优先截取")
    func filtersHintsBeforeLimit() throws {
        let store = manager()
        for index in 0..<25 {
            store.addOrUpdate(wrong: "unrelated\(index)", correct: "other\(index)")
        }
        store.addOrUpdate(wrong: "my sdk", correct: "MySDK", confidence: 0.1, category: .terminology)
        store.addOrUpdate(wrong: "foo", correct: "bar", confidence: 0.99)
        let selected = store.matchingCorrections(in: "MY SDK foo", limit: 1)
        #expect(selected.first?.correct == "MySDK")
        #expect(store.matchingCorrections(in: "xmy sdkx FOO foobar", limit: 20).isEmpty)
        #expect(store.matchingCorrections(in: "", limit: 20).isEmpty)
        #expect(store.matchingCorrections(in: "my sdk", limit: 0).isEmpty)
        store.addOrUpdate(wrong: "", correct: "不要注入")
        #expect(store.matchingCorrections(in: "normal text", limit: 20).isEmpty)

        var disabled = try #require(store.mistakes.first { $0.wrong == "my sdk" })
        disabled.isEnabled = false
        store.update(disabled)
        #expect(store.matchingCorrections(in: "MY SDK", limit: 20).isEmpty)
        let reloaded = CommonMistakeManager(defaults: defaults)
        #expect(reloaded.matchingCorrections(in: "MY SDK", limit: 20).isEmpty)
        #expect(OllamaService.correctionHintSection(text: "MY SDK", manager: reloaded, enabled: true).isEmpty)
        #expect(OllamaService.correctionHintSection(text: "foo", manager: store, enabled: false).isEmpty)
        store.enableAutoCorrection = false
        #expect(OllamaService.correctionHintSection(text: "foo", manager: store, enabled: true).contains("foo -> bar"))
    }
}
