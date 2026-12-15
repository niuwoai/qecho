//
//  AIVocabularyTests.swift
//  fastvTests
//
//  覆盖 AI 易错词词库：自动拼音生成、同音/模糊近音/近编辑距离匹配、批量导入、持久化及 prompt 拼装。
//

import Foundation
import Testing
@testable import musetype

@Suite("AI 易错词与近音匹配")
@MainActor
struct AIVocabularyTests {

    private func makeIsolatedManager() -> (manager: AIVocabularyManager, suiteName: String) {
        let suiteName = "com.17push.musetype.vocab.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (AIVocabularyManager(defaults: defaults), suiteName)
    }

    @Test("中文词自动生成拼音读音，支持同音与模糊近音命中")
    func autoPinyinAndNearSoundMatching() {
        #expect(PhoneticHelper.autoPhonetic(for: "轻语") == "qing yu")
        #expect(PhoneticHelper.autoPhonetic(for: "近音") == "jin yin")
        #expect(PhoneticHelper.autoPhonetic(for: "深圳") == "shen zhen")
        #expect(PhoneticHelper.autoPhonetic(for: "Magpie") == "magpie")

        let (manager, suite) = makeIsolatedManager()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        manager.add(word: "轻语")
        manager.add(word: "近音")
        manager.add(word: "深圳")
        manager.add(word: "Magpie", phonetic: "mai ge pai", similarSounds: ["麦格派"])
        manager.add(word: "牛窝")

        // 1. 精确同音命中：「清雨」->「轻语」
        let hit1 = manager.matchingWords(in: "测试清雨输入法")
        #expect(hit1.contains(where: { $0.word == "轻语" }))

        // 2. 多音节近编辑距离命中：「间音」(jian yin) ->「近音」(jin yin)
        let hit2 = manager.matchingWords(in: "易错词要求有间音支持")
        #expect(hit2.contains(where: { $0.word == "近音" }))

        // 3. 模糊前后鼻音/平翘舌命中：「深证」(shen zheng) ->「深圳」(shen zhen)
        let hit3 = manager.matchingWords(in: "我明天去深证出差")
        #expect(hit3.contains(where: { $0.word == "深圳" }))

        // 4. 模糊声母 n/l 命中：「刘窝」(liu wo) ->「牛窝」(niu wo)
        let hit4 = manager.matchingWords(in: "打开刘窝看看")
        #expect(hit4.contains(where: { $0.word == "牛窝" }))

        // 5. 英文专有名词按手工读音与近音别名命中：「麦格派」->「Magpie」
        let hit5 = manager.matchingWords(in: "本地网关用的是麦格派")
        #expect(hit5.first?.word == "Magpie")
    }

    @Test("批量导入支持三种格式并去重合并，支持持久化恢复")
    func batchImportAndPersistence() {
        let suiteName = "com.17push.musetype.vocab.persist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = AIVocabularyManager(defaults: defaults)
        let count = manager.importLines("""
        # 注释行应跳过
        轻语
        近音：间音、金音
        Magpie | mai ge pai | 麦格派, 卖格派 | 本地 AI 网关
        轻语：清语、轻雨
        """)
        #expect(count == 4)
        #expect(manager.words.count == 3)

        let qecho = manager.words.first(where: { $0.word == "轻语" })
        #expect(qecho?.effectivePhonetic == "qing yu")
        #expect(Set(qecho?.similarSounds ?? []) == Set(["清语", "轻雨"]))

        // 重建实例确认 UserDefaults 持久化完整
        let reloaded = AIVocabularyManager(defaults: defaults)
        #expect(reloaded.words.count == 3)
        let magpie = reloaded.words.first(where: { $0.word == "Magpie" })
        #expect(magpie?.effectivePhonetic == "mai ge pai")
        #expect(magpie?.note == "本地 AI 网关")
    }

    @Test("OllamaService.vocabularyHintSection 优先列出近音命中词并尊重总开关")
    func promptHintFormattingAndToggle() {
        let (manager, suite) = makeIsolatedManager()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        manager.add(word: "轻语", similarSounds: ["清语"], note: "语音输入法")
        manager.add(word: "Kubernetes", phonetic: "ku bo nei ti si", similarSounds: ["库伯内提斯"])

        let hint = OllamaService.vocabularyHintSection(
            text: "我想用清语输入一段话",
            manager: manager,
            enabled: true
        )
        #expect(hint.contains("优先关注（疑似同音/近音命中）"))
        #expect(hint.contains("轻语（读音：qing yu；近音/误听：清语） [语音输入法]"))
        #expect(hint.contains("其他常用词参考"))
        #expect(hint.contains("Kubernetes"))

        // 总开关关闭时返回空串，不消耗 token
        manager.isEnabled = false
        let disabledHint = OllamaService.vocabularyHintSection(
            text: "我想用清语输入一段话",
            manager: manager,
            enabled: true
        )
        #expect(disabledHint.isEmpty)
    }
}
