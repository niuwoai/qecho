//
//  TerminologyCorrectionTests.swift
//  fastvTests
//
//  覆盖术语包（CorrectionCategory.terminology）在 CommonMistakeManager
//  替换管线中的优先级与大小写感知行为。
//

import Testing
import Foundation
@testable import musetype

@Suite("TerminologyCorrection")
@MainActor
final class TerminologyCorrectionTests {
    private let suiteName: String
    private let manager: CommonMistakeManager

    init() {
        let suiteName = "TerminologyCorrectionTests-" + UUID().uuidString
        self.suiteName = suiteName
        manager = CommonMistakeManager(defaults: UserDefaults(suiteName: suiteName)!)
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    // 只清理当前测试独立数据域中的规则，不访问真实用户词库。
    private func resetManager(_ m: CommonMistakeManager) {
        let custom = m.mistakes.filter { !$0.isBuiltIn }
        m.remove(custom)
        m.enableAutoCorrection = true
    }

    @Test("术语写入与重新加载只使用注入的独立偏好域")
    func isolatedRulesPersistInInjectedDefaults() {
        let m = manager
        resetManager(m)
        m.addOrUpdate(wrong: "qecho_test_term", correct: "QECHO_TEST_TERM", category: .terminology)
        let reloaded = CommonMistakeManager(defaults: UserDefaults(suiteName: suiteName)!)
        #expect(reloaded.enableAutoCorrection)
        #expect(reloaded.mistakes.contains { $0.wrong == "qecho_test_term" && $0.correct == "QECHO_TEST_TERM" })
    }

    @Test("术语条目大小写不敏感命中：'open ai' → 'OpenAI'")
    func terminologyCaseInsensitiveMatch() {
        let m = manager
        resetManager(m)
        m.addOrUpdate(wrong: "open ai", correct: "OpenAI", category: .terminology)

        let out = m.applyCorrections(to: "I love open ai products.")
        #expect(out == "I love OpenAI products.")
    }

    @Test("术语条目同样命中大写变体：'OPEN AI' → 'OpenAI'")
    func terminologyMatchesUppercase() {
        let m = manager
        resetManager(m)
        m.addOrUpdate(wrong: "open ai", correct: "OpenAI", category: .terminology)

        let out = m.applyCorrections(to: "OPEN AI rocks")
        #expect(out == "OpenAI rocks")
    }

    @Test("非术语条目仍走大小写敏感（保留历史行为）")
    func nonTerminologyKeepsCaseSensitive() {
        let m = manager
        resetManager(m)
        m.addOrUpdate(wrong: "foo", correct: "bar", category: .other)

        // 大小写不一致不应该命中
        let out = m.applyCorrections(to: "FOO baz Foo")
        #expect(out == "FOO baz Foo")
        // 完整匹配才命中
        let out2 = m.applyCorrections(to: "say foo here")
        #expect(out2 == "say bar here")
    }

    @Test("术语优先于普通错字：同 wrong 时术语先替换，普通规则被旁路")
    func terminologyTakesPrecedence() {
        let m = manager
        resetManager(m)
        // 两条规则同 wrong 不同 correct + 不同 category：
        // - 普通错字 confidence 高
        // - 术语 confidence 低
        // 但术语应当优先生效（拍前），且替换后的字符串不再匹配普通规则
        m.addOrUpdate(wrong: "hello", correct: "HELLO_OTHER", confidence: 0.99, category: .other)
        m.addOrUpdate(wrong: "hello", correct: "HELLO_TERM", confidence: 0.10, category: .terminology)

        // 期望：术语先把 hello → HELLO_TERM；普通规则的 \bhello\b 在 HELLO_TERM 里
        // 因 _ 是单词字符不构成边界，所以再也不匹配，结果稳定为 HELLO_TERM。
        let out = m.applyCorrections(to: "hello world")
        #expect(out == "HELLO_TERM world")
    }

    @Test("术语包：addOrUpdate 同 wrong/correct 时 category 升级为 terminology")
    func addOrUpdateUpgradesToTerminology() {
        let m = manager
        resetManager(m)
        m.addOrUpdate(wrong: "k8s", correct: "Kubernetes", category: .other)
        m.addOrUpdate(wrong: "k8s", correct: "Kubernetes", category: .terminology)
        let entry = m.mistakes.first { $0.wrong == "k8s" && $0.correct == "Kubernetes" }
        #expect(entry?.category == .terminology)
    }

    @Test("内置中英混合术语：'麦克 app' → 'Mac app'")
    func builtInMixedLanguageMacAppCorrection() {
        let m = manager
        resetManager(m)

        let out = m.applyCorrections(to: "我想做一个麦克 app，然后发布到麦克系统。")
        #expect(out == "我想做一个Mac app，然后发布到macOS。")
    }

    @Test("内置流行技术词：OpenAI / GitHub / TypeScript")
    func builtInPopularTechTermCorrections() {
        let m = manager
        resetManager(m)

        let out = m.applyCorrections(to: "open ai 的 sdk 放在 git hub，用 type script 写。")
        #expect(out == "OpenAI 的 sdk 放在 GitHub，用 TypeScript 写。")
    }

    @Test("从混合语音语料提炼的技术术语别名")
    func builtInPersonalTechnicalTermCorrections() {
        let m = manager
        resetManager(m)

        let out = m.applyCorrections(to: "air providerder 通过 getthub 的 SW奔奇 和 m克down，检查 orent、APIK、ihone 和 MCP。")
        #expect(out == "AI Provider 通过 GitHub 的 SWE-bench 和 Markdown，检查 Origin、API Key、iPhone 和 MCP。")
    }

    @Test("英文缩写逐字母口述会合并成术语")
    func builtInSpelledOutAcronymCorrections() {
        let m = manager
        resetManager(m)

        let out = m.applyCorrections(to: "用 a p i 调 MCP，通过 h t t p s 访问，输出 j s o n 和 y m l。")
        #expect(out == "用 API 调 MCP，通过 HTTPS 访问，输出 JSON 和 YAML。")
    }

    @Test("从 AI 校正历史提炼新的技术术语候选")
    func terminologyCandidatesFromAIHistory() {
        let records = [
            AIProcessingHistoryRecord(
                originalText: "通过 getthub 检查 SW奔奇",
                processedText: "通过 GitHub 检查 SWE-bench",
                status: .succeeded
            ),
            AIProcessingHistoryRecord(
                originalText: "通过 getthub 检查 SW奔奇",
                processedText: "通过 GitHub 检查 SWE-bench",
                status: .succeeded
            ),
            AIProcessingHistoryRecord(
                originalText: "没有变化",
                processedText: "没有变化",
                status: .succeeded
            ),
            AIProcessingHistoryRecord(
                originalText: "getthub",
                processedText: "GitHub",
                status: .fallback
            )
        ]

        let candidates = TerminologyCandidateAnalyzer.analyze(records: records)
        #expect(candidates.count == 2)
        #expect(candidates.first?.frequency == 2)
        #expect(candidates.contains { $0.wrong == "getthub" && $0.correct == "GitHub" })
        #expect(candidates.contains { $0.wrong == "SW 奔奇" && $0.correct == "SWE-bench" })
    }

    @Test("提炼时跳过已经存在的术语规则")
    func terminologyCandidatesSkipExistingRules() {
        let records = [
            AIProcessingHistoryRecord(
                originalText: "getthub",
                processedText: "GitHub",
                status: .succeeded
            )
        ]
        let existing = CommonMistake(wrong: "getthub", correct: "GitHub", category: .terminology)

        let candidates = TerminologyCandidateAnalyzer.analyze(records: records, existingRules: [existing])
        #expect(candidates.isEmpty)
    }

    @Test("外部来源技术词提取过滤普通停用词并保留版本号")
    func extractsTechnicalTokensFromExternalText() {
        let tokens = ExternalTerminologyScanner.extractTechnicalTokens(
            from: "请检查 the OpenAI SDK、SwiftUI 和 qwen2.5 的配置。"
        )

        #expect(tokens.contains("OpenAI"))
        #expect(tokens.contains("SwiftUI"))
        #expect(tokens.contains("qwen2.5"))
        #expect(!tokens.contains("the"))
    }

    @Test("发布版初始化词库包含外部高频技术术语")
    func publishedTerminologyIsSeeded() {
        #expect(manager.mistakes.contains {
            $0.isBuiltIn && $0.category == .terminology && $0.wrong == "sourcekit" && $0.correct == "SourceKit"
        })
        #expect(manager.mistakes.contains {
            $0.isBuiltIn && $0.category == .terminology && $0.wrong == "claude code" && $0.correct == "Claude Code"
        })
    }
}
