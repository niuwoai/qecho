//
//  AIVocabularyWord.swift
//  fastv
//
//  AI 文本处理「易错词」数据模型与拼音/近音匹配引擎。
//  用户维护常用专有名词/易误听词，中文自动生成拼音读音，并支持手工编辑读音与补充近音/谐音误听词；
//  AI 校正时按精确别名、拼音同音、模糊近音（平翘舌/前后鼻音/n-l/近编辑距离）优先召回注入 prompt。
//

import Foundation

/// 单条 AI 易错词（常用词 + 读音/拼音 + 近音词列表）
nonisolated struct AIVocabularyWord: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    /// 正确写法（例如「轻语」「Magpie」「近音」）
    var word: String
    /// 读音 / 拼音（中文默认自动生成无声调拼音如 "qing yu"，也可手工编辑英文或方言读音如 "mai ge pai"）
    var phonetic: String
    /// 常见近音 / 误听词（可选，例如 ["清语", "轻雨", "青语"]）
    var similarSounds: [String]
    /// 可选语境备注（例如 "输入法产品名"）
    var note: String
    var isEnabled: Bool
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        word: String,
        phonetic: String? = nil,
        similarSounds: [String] = [],
        note: String = "",
        isEnabled: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        let trimmedWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPhonetic = phonetic?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.id = id
        self.word = trimmedWord
        self.phonetic = trimmedPhonetic.isEmpty
            ? PhoneticHelper.autoPhonetic(for: trimmedWord)
            : PhoneticHelper.normalizePhoneticString(trimmedPhonetic)
        self.similarSounds = Self.normalizeSimilarSounds(similarSounds, excluding: trimmedWord)
        self.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isEnabled = isEnabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, word, phonetic, similarSounds, note, isEnabled, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        word = (try c.decodeIfPresent(String.self, forKey: .word) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPhonetic = (try c.decodeIfPresent(String.self, forKey: .phonetic) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        phonetic = rawPhonetic.isEmpty ? PhoneticHelper.autoPhonetic(for: word) : PhoneticHelper.normalizePhoneticString(rawPhonetic)
        similarSounds = Self.normalizeSimilarSounds(try c.decodeIfPresent([String].self, forKey: .similarSounds) ?? [], excluding: word)
        note = (try c.decodeIfPresent(String.self, forKey: .note) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    /// 供匹配使用的有效读音（若未填则自动推导）
    var effectivePhonetic: String {
        let trimmed = phonetic.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? PhoneticHelper.autoPhonetic(for: word) : trimmed
    }

    /// 解析用户输入的近音词字符串（支持中英文逗号、顿号、分号分隔）
    static func parseSimilarSounds(_ raw: String, excluding word: String = "") -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;；\n")
        let parts = raw.components(separatedBy: separators)
        return normalizeSimilarSounds(parts, excluding: word)
    }

    static func normalizeSimilarSounds(_ list: [String], excluding word: String = "") -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        let excludedLower = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for item in list {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if !excludedLower.isEmpty && key == excludedLower { continue }
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

/// 拼音生成与近音匹配纯函数引擎（无状态、可单测）
nonisolated enum PhoneticHelper {

    /// 自动为文本生成标准化无声调拼音/读音（例："轻语" -> "qing yu"，"语音输入" -> "yu yin shu ru"）。
    /// 对纯英文/数字保持小写词形（例："Magpie" -> "magpie"）。
    static func autoPhonetic(for text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // 先将连续汉字拆成单字便于 CFStringTransform 产出独立音节，同时保留英文词完整边界
        let spaced = insertHanBoundaries(trimmed)
        let latin = spaced.applyingTransform(.toLatin, reverse: false) ?? spaced
        let stripped = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        return normalizePhoneticString(stripped)
    }

    /// 规范化读音字符串：转小写、标点转空格、合并多余空白
    static func normalizePhoneticString(_ text: String) -> String {
        syllables(fromNormalized: text).joined(separator: " ")
    }

    /// 拆分为音节/词数组（纯 ASCII 小写字母数字）
    static func syllables(for text: String) -> [String] {
        syllables(fromNormalized: autoPhonetic(for: text))
    }

    static func syllables(fromNormalized text: String) -> [String] {
        let lower = text.lowercased()
        var tokens: [String] = []
        var current = ""
        for scalar in lower.unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    /// 将单个中文拼音音节归一到常见模糊近音规范形式：
    /// - 平翘舌归一：zh -> z, ch -> c, sh -> s
    /// - 前后鼻音归一：ang -> an, eng -> en, ing -> in
    /// - 声母 n / l 归一：开头 n -> l
    static func fuzzyCanonicalSyllable(_ syllable: String) -> String {
        var s = syllable.lowercased()
        if s.hasPrefix("zh") {
            s = "z" + s.dropFirst(2)
        } else if s.hasPrefix("ch") {
            s = "c" + s.dropFirst(2)
        } else if s.hasPrefix("sh") {
            s = "s" + s.dropFirst(2)
        } else if s.hasPrefix("n") && s.count > 1 {
            s = "l" + s.dropFirst(1)
        }

        if s.hasSuffix("ang") {
            s = String(s.dropLast(1))
        } else if s.hasSuffix("eng") {
            s = String(s.dropLast(1))
        } else if s.hasSuffix("ing") {
            s = String(s.dropLast(1))
        }
        return s
    }

    /// 计算词条对某段语音转写文本的近音/同音匹配分值（0 表示未命中，分值越高越优先注入 AI prompt）
    static func matchScore(
        entry: AIVocabularyWord,
        in transcript: String,
        transcriptLower: String,
        transcriptSyllables: [String],
        transcriptFuzzySyllables: [String]
    ) -> Int {
        guard entry.isEnabled, !entry.word.isEmpty else { return 0 }

        // 1. 直接命中用户维护的近音/误听词别名
        for alias in entry.similarSounds where !alias.isEmpty {
            if transcriptLower.contains(alias.lowercased()) {
                return 100
            }
        }

        // 2. 转写文本已包含该词（忽略大小写，可用于统一大小写/专有名词拼写）
        if transcriptLower.contains(entry.word.lowercased()) {
            return 80
        }

        // 3. 收集词条本身的读音音节与各近音别名的读音音节
        var candidateSyllableLists: [[String]] = []
        let primarySyllables = syllables(fromNormalized: entry.effectivePhonetic)
        if !primarySyllables.isEmpty {
            candidateSyllableLists.append(primarySyllables)
        }
        for alias in entry.similarSounds {
            let aliasSyl = syllables(for: alias)
            if !aliasSyl.isEmpty && !candidateSyllableLists.contains(aliasSyl) {
                candidateSyllableLists.append(aliasSyl)
            }
        }

        var bestScore = 0
        for target in candidateSyllableLists {
            guard !target.isEmpty, transcriptSyllables.count >= target.count else { continue }

            // 3a. 精确同音连续音节命中（如「清语」qing yu ->「轻语」qing yu）
            if containsContiguous(transcriptSyllables, subArray: target) {
                bestScore = max(bestScore, 70)
                continue
            }

            // 3b. 模糊近音连续音节命中（平翘舌/前后鼻音/n-l，如「深证」shen zheng ->「深圳」shen zhen）
            let targetFuzzy = target.map(fuzzyCanonicalSyllable)
            if containsContiguous(transcriptFuzzySyllables, subArray: targetFuzzy) {
                bestScore = max(bestScore, 55)
                continue
            }

            // 3c. 多音节词近编辑距离滑窗命中（如「间音」jian yin ->「近音」jin yin，总编辑距离 <= 1）
            if target.count >= 2 && hasNearSoundWindow(
                transcriptFuzzy: transcriptFuzzySyllables,
                targetFuzzy: targetFuzzy
            ) {
                bestScore = max(bestScore, 40)
            }
        }

        return bestScore
    }

    private static func insertHanBoundaries(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count * 2)
        var previousWasHan = false
        for scalar in text.unicodeScalars {
            let isHan = isCJKUnifiedIdeograph(scalar)
            if isHan {
                if !result.isEmpty && !result.hasSuffix(" ") {
                    result.append(" ")
                }
                result.unicodeScalars.append(scalar)
                previousWasHan = true
            } else {
                if previousWasHan && scalar != " " {
                    result.append(" ")
                }
                result.unicodeScalars.append(scalar)
                previousWasHan = false
            }
        }
        return result
    }

    private static func isCJKUnifiedIdeograph(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0xF900...0xFAFF).contains(v)
    }

    private static func containsContiguous(_ haystack: [String], subArray needle: [String]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        let limit = haystack.count - needle.count
        for start in 0...limit {
            var matched = true
            for offset in 0..<needle.count {
                if haystack[start + offset] != needle[offset] {
                    matched = false
                    break
                }
            }
            if matched { return true }
        }
        return false
    }

    /// 在多音节滑窗中检查是否存在近音窗口：
    /// 至少一半音节完全一致，其余音节编辑距离 <= 1，且整体总编辑距离 <= 1（或 >=3 音节时 <= 2）。
    private static func hasNearSoundWindow(transcriptFuzzy: [String], targetFuzzy: [String]) -> Bool {
        let n = targetFuzzy.count
        guard n >= 2, transcriptFuzzy.count >= n else { return false }
        let maxTotalDistance = n >= 3 ? 2 : 1
        let limit = transcriptFuzzy.count - n

        for start in 0...limit {
            var totalDist = 0
            var exactCount = 0
            var possible = true

            for offset in 0..<n {
                let a = transcriptFuzzy[start + offset]
                let b = targetFuzzy[offset]
                if a == b {
                    exactCount += 1
                } else {
                    let dist = editDistance(a, b)
                    if dist > 1 || min(a.count, b.count) < 2 {
                        possible = false
                        break
                    }
                    totalDist += dist
                    if totalDist > maxTotalDistance {
                        possible = false
                        break
                    }
                }
            }

            if possible && totalDist <= maxTotalDistance && exactCount >= (n + 1) / 2 {
                return true
            }
        }
        return false
    }

    static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var curr = [i + 1] + Array(repeating: 0, count: b.count)
            for (j, cb) in b.enumerated() {
                curr[j + 1] = min(
                    curr[j] + 1,
                    prev[j + 1] + 1,
                    prev[j] + (ca == cb ? 0 : 1)
                )
            }
            prev = curr
        }
        return prev[b.count]
    }
}
