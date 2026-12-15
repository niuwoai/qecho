//
//  AIVocabularyManager.swift
//  fastv
//
//  AI 文本处理「易错词」词库管理器：负责持久化、CRUD、批量导入与 AI 纠错 prompt 近音召回。
//

import Combine
import Foundation

@MainActor
final class AIVocabularyManager: ObservableObject {
    static let shared = AIVocabularyManager()

    static let defaultMaxPromptWords = 50
    static let defaultMaxMatchedPriority = 20

    @Published private(set) var words: [AIVocabularyWord] = []
    @Published var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Keys.isEnabled) }
    }

    private let defaults: UserDefaults

    private enum Keys {
        static let words = "aiVocabularyWords_v1"
        static let isEnabled = "aiVocabularyEnabled_v1"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isEnabled = defaults.object(forKey: Keys.isEnabled) as? Bool ?? true
        load()
    }

    // MARK: - CRUD

    @discardableResult
    func add(
        word: String,
        phonetic: String? = nil,
        similarSounds: [String] = [],
        note: String = "",
        isEnabled: Bool = true
    ) -> AIVocabularyWord? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 同词（忽略大小写）存在时合并更新，避免重复条目
        if let idx = words.firstIndex(where: { $0.word.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            var existing = words[idx]
            existing.word = trimmed
            if let phonetic, !phonetic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                existing.phonetic = PhoneticHelper.normalizePhoneticString(phonetic)
            } else if existing.phonetic.isEmpty {
                existing.phonetic = PhoneticHelper.autoPhonetic(for: trimmed)
            }
            if !similarSounds.isEmpty {
                existing.similarSounds = AIVocabularyWord.normalizeSimilarSounds(
                    existing.similarSounds + similarSounds,
                    excluding: trimmed
                )
            }
            let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedNote.isEmpty {
                existing.note = trimmedNote
            }
            existing.isEnabled = isEnabled
            existing.updatedAt = Date()
            words[idx] = existing
            save()
            return existing
        }

        let created = AIVocabularyWord(
            word: trimmed,
            phonetic: phonetic,
            similarSounds: similarSounds,
            note: note,
            isEnabled: isEnabled
        )
        words.insert(created, at: 0)
        save()
        return created
    }

    func update(_ entry: AIVocabularyWord) {
        let trimmedWord = entry.word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWord.isEmpty,
              let idx = words.firstIndex(where: { $0.id == entry.id }) else {
            return
        }
        var updated = entry
        updated.word = trimmedWord
        let trimmedPhonetic = updated.phonetic.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.phonetic = trimmedPhonetic.isEmpty
            ? PhoneticHelper.autoPhonetic(for: trimmedWord)
            : PhoneticHelper.normalizePhoneticString(trimmedPhonetic)
        updated.similarSounds = AIVocabularyWord.normalizeSimilarSounds(updated.similarSounds, excluding: trimmedWord)
        updated.note = updated.note.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.updatedAt = Date()
        words[idx] = updated
        save()
    }

    func toggleEnabled(id: UUID) {
        guard let idx = words.firstIndex(where: { $0.id == id }) else { return }
        words[idx].isEnabled.toggle()
        words[idx].updatedAt = Date()
        save()
    }

    func remove(id: UUID) {
        words.removeAll { $0.id == id }
        save()
    }

    func removeAll() {
        words.removeAll()
        save()
    }

    /// 批量导入多行文本。每行支持以下格式：
    /// - `轻语`（自动生成拼音）
    /// - `轻语 | qing yu | 清语、轻雨`（竖线分隔：正确词 | 读音/拼音 | 近音词 | 可选备注）
    /// - `轻语: 清语、轻雨` 或 `轻语：清语、轻雨`（冒号分隔：正确词 + 近音词，自动生成拼音）
    @discardableResult
    func importLines(_ rawText: String) -> Int {
        var importedCount = 0
        for rawLine in rawText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            if line.contains("|") {
                let parts = line.split(separator: "|", omittingEmptySubsequences: false)
                    .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                guard let word = parts.first, !word.isEmpty else { continue }
                let phonetic = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
                let similar = parts.count > 2 ? AIVocabularyWord.parseSimilarSounds(parts[2], excluding: word) : []
                let note = parts.count > 3 ? parts[3] : ""
                if add(word: word, phonetic: phonetic, similarSounds: similar, note: note) != nil {
                    importedCount += 1
                }
            } else if let colonRange = line.range(of: ":") ?? line.range(of: "：") {
                let word = String(line[..<colonRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let rest = String(line[colonRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !word.isEmpty else { continue }
                let similar = AIVocabularyWord.parseSimilarSounds(rest, excluding: word)
                if add(word: word, phonetic: nil, similarSounds: similar) != nil {
                    importedCount += 1
                }
            } else {
                if add(word: line) != nil {
                    importedCount += 1
                }
            }
        }
        return importedCount
    }

    // MARK: - AI Prompt 近音召回与拼装

    /// 对指定转写文本进行同音/近音匹配，返回命中的词条（按匹配分值降序）
    func matchingWords(in transcript: String, limit: Int = AIVocabularyManager.defaultMaxMatchedPriority) -> [AIVocabularyWord] {
        guard isEnabled, limit > 0 else { return [] }
        let enabledWords = words.filter { $0.isEnabled && !$0.word.isEmpty }
        guard !enabledWords.isEmpty else { return [] }

        let transcriptLower = transcript.lowercased()
        let transcriptSyllables = PhoneticHelper.syllables(for: transcript)
        let transcriptFuzzy = transcriptSyllables.map(PhoneticHelper.fuzzyCanonicalSyllable)

        let scored = enabledWords.compactMap { entry -> (entry: AIVocabularyWord, score: Int)? in
            let score = PhoneticHelper.matchScore(
                entry: entry,
                in: transcript,
                transcriptLower: transcriptLower,
                transcriptSyllables: transcriptSyllables,
                transcriptFuzzySyllables: transcriptFuzzy
            )
            return score > 0 ? (entry, score) : nil
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.entry.word.count > rhs.entry.word.count
            }
            .prefix(limit)
            .map(\.entry)
    }

    /// 生成追加到 AI 系统提示词的「用户常用易错词表」段落。
    /// 优先列出本次转写按拼音/近音命中的高置信候选词，再附带其余启用的常用词（总上限默认 50 条）。
    func promptHintSection(
        for transcript: String,
        maxTotalWords: Int = AIVocabularyManager.defaultMaxPromptWords,
        maxMatchedPriority: Int = AIVocabularyManager.defaultMaxMatchedPriority
    ) -> String {
        guard isEnabled, maxTotalWords > 0 else { return "" }
        let enabledWords = words.filter { $0.isEnabled && !$0.word.isEmpty }
        guard !enabledWords.isEmpty else { return "" }

        let matched = matchingWords(in: transcript, limit: min(maxMatchedPriority, maxTotalWords))
        let matchedIDs = Set(matched.map(\.id))
        let remainingBudget = max(0, maxTotalWords - matched.count)
        let others = enabledWords
            .filter { !matchedIDs.contains($0.id) }
            .prefix(remainingBudget)

        var lines: [String] = []
        lines.append("【用户常用易错词表（仅当转写文本中出现同音/近音误听且符合语境时替换为下列正确词，不要强行插入原文未提及的词）】")

        if !matched.isEmpty {
            lines.append("优先关注（疑似同音/近音命中）：")
            for entry in matched {
                lines.append(formatPromptLine(entry))
            }
        }

        if !others.isEmpty {
            if !matched.isEmpty {
                lines.append("其他常用词参考：")
            }
            for entry in others {
                lines.append(formatPromptLine(entry))
            }
        }

        return "\n\n" + lines.joined(separator: "\n")
    }

    private func formatPromptLine(_ entry: AIVocabularyWord) -> String {
        var meta: [String] = []
        let phonetic = entry.effectivePhonetic
        if !phonetic.isEmpty {
            meta.append("读音：\(phonetic)")
        }
        if !entry.similarSounds.isEmpty {
            meta.append("近音/误听：\(entry.similarSounds.joined(separator: "、"))")
        }
        var line = "- \(entry.word)"
        if !meta.isEmpty {
            line += "（\(meta.joined(separator: "；"))）"
        }
        if !entry.note.isEmpty {
            line += " [\(entry.note)]"
        }
        return line
    }

    // MARK: - Persistence

    private func load() {
        guard let data = defaults.data(forKey: Keys.words),
              let decoded = try? JSONDecoder().decode([AIVocabularyWord].self, from: data) else {
            words = []
            return
        }
        words = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(words) {
            defaults.set(data, forKey: Keys.words)
        }
    }
}
