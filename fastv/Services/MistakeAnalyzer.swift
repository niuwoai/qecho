//
//  MistakeAnalyzer.swift
//  fastv
//
//  Created by rocky on 2025/11/19.
//

import Foundation
import SQLite3

/// 常错词分析服务
@MainActor
class MistakeAnalyzer {
    static let shared = MistakeAnalyzer()
    
    private init() {}
    
    /// 分析校正记录，提炼常错词
    /// - Parameters:
    ///   - records: 校正记录列表
    ///   - endpoint: AI API 端点
    ///   - model: AI 模型名称
    ///   - apiToken: API Token（可选）
    ///   - timeout: 超时时间
    /// - Returns: 常错词列表
    func analyzeCorrections(
        records: [TextCorrectionRecord],
        endpoint: String,
        model: String,
        apiToken: String?,
        timeout: TimeInterval = 30.0
    ) async throws -> [CommonMistake] {
        print("🔍 [MistakeAnalyzer] 开始分析校正记录，数量: \(records.count)")
        
        guard !records.isEmpty else {
            print("⚠️ [MistakeAnalyzer] 校正记录为空")
            return []
        }
        
        // 先进行本地统计分析
        let localMistakes = performLocalAnalysis(records: records)
        print("📊 [MistakeAnalyzer] 本地分析完成，找到 \(localMistakes.count) 个常错词")
        
        // 如果记录数量较少，直接返回本地分析结果
        if records.count < 10 {
            return localMistakes
        }
        
        // 使用AI分析
        do {
            let aiMistakes = try await performAIAnalysis(
                records: records,
                endpoint: endpoint,
                model: model,
                apiToken: apiToken,
                timeout: timeout
            )
            print("🤖 [MistakeAnalyzer] AI分析完成，找到 \(aiMistakes.count) 个常错词")
            
            // 合并AI分析和本地统计结果
            return mergeMistakes(local: localMistakes, ai: aiMistakes)
        } catch {
            print("⚠️ [MistakeAnalyzer] AI分析失败，使用本地分析结果: \(error.localizedDescription)")
            return localMistakes
        }
    }
    
    /// 本地统计分析
    private func performLocalAnalysis(records: [TextCorrectionRecord]) -> [CommonMistake] {
        var mistakeMap: [String: [Int]] = [:] // 错误词 -> [出现次数]
        var correctMap: [String: String] = [:] // 错误词 -> 正确词
        
        for record in records {
            // 使用简单的字符串差异算法找出修改的词
            let differences = findWordDifferences(original: record.originalText, corrected: record.correctedText)
            
            for (wrong, correct) in differences {
                let key = "\(wrong)|\(correct)"
                if mistakeMap[key] == nil {
                    mistakeMap[key] = []
                    correctMap[key] = correct
                }
                mistakeMap[key]?.append(1)
            }
        }
        
        // 转换为 CommonMistake 列表
        var mistakes: [CommonMistake] = []
        for (key, frequencies) in mistakeMap {
            let parts = key.split(separator: "|")
            guard parts.count == 2,
                  let correct = correctMap[key] else { continue }
            
            let wrong = String(parts[0])
            let frequency = frequencies.count
            let confidence = min(1.0, Double(frequency) / 10.0) // 置信度基于出现次数
            
            mistakes.append(CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: frequency,
                confidence: confidence
            ))
        }
        
        // 按频率排序
        return mistakes.sorted { $0.frequency > $1.frequency }
    }
    
    /// AI分析
    private func performAIAnalysis(
        records: [TextCorrectionRecord],
        endpoint: String,
        model: String,
        apiToken: String?,
        timeout: TimeInterval
    ) async throws -> [CommonMistake] {
        // 构建提示词
        let prompt = buildAnalysisPrompt(records: records)
        
        // 构建请求体
        let requestBody: [String: Any] = [
            "model": model,
            "prompt": prompt,
            "system": "你是一个专业的文本分析助手。你的任务是分析语音识别中的常见错误模式。",
            "stream": false,
            "options": [
                "temperature": 0.2,
                "top_p": 0.9
            ]
        ]
        
        // 构建 URL
        guard let url = URL(string: "\(endpoint)/api/generate") else {
            throw MistakeAnalyzerError.invalidEndpoint
        }
        
        // 构建请求
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        if let token = apiToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)
        request.timeoutInterval = timeout
        
        // 发送请求
        let (data, response) = try await URLSession.shared.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200 else {
            throw MistakeAnalyzerError.requestFailed
        }
        
        // 解析响应
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let responseText = json["response"] as? String else {
            throw MistakeAnalyzerError.invalidResponse
        }
        
        // 解析JSON格式的常错词列表
        return try parseMistakesFromResponse(responseText)
    }
    
    /// 构建分析提示词
    private func buildAnalysisPrompt(records: [TextCorrectionRecord]) -> String {
        var prompt = "分析以下校正记录，找出语音识别中常见的错误模式。\n\n"
        prompt += "校正记录（原始文本 -> 校正后文本）：\n"
        
        // 只取前50条记录，避免提示词过长
        let recordsToAnalyze = Array(records.prefix(50))
        for (index, record) in recordsToAnalyze.enumerated() {
            prompt += "\(index + 1). \"\(record.originalText)\" -> \"\(record.correctedText)\"\n"
        }
        
        prompt += "\n请返回JSON格式的常错词列表，格式如下：\n"
        prompt += "[\n"
        prompt += "  {\"wrong\": \"错误词\", \"correct\": \"正确词\", \"frequency\": 出现次数},\n"
        prompt += "  ...\n"
        prompt += "]\n\n"
        prompt += "只返回JSON数组，不要包含其他文字说明。"
        
        return prompt
    }
    
    /// 从AI响应中解析常错词
    private func parseMistakesFromResponse(_ responseText: String) throws -> [CommonMistake] {
        // 尝试提取JSON部分
        let cleanedText = responseText.trimmingCharacters(in: .whitespacesAndNewlines)
        
        // 查找JSON数组的开始和结束
        guard let startIndex = cleanedText.range(of: "["),
              let endIndex = cleanedText.range(of: "]", options: .backwards) else {
            throw MistakeAnalyzerError.invalidResponse
        }
        
        let jsonString = String(cleanedText[startIndex.lowerBound...endIndex.upperBound])
        
        guard let jsonData = jsonString.data(using: .utf8),
              let jsonArray = try JSONSerialization.jsonObject(with: jsonData) as? [[String: Any]] else {
            throw MistakeAnalyzerError.invalidResponse
        }
        
        var mistakes: [CommonMistake] = []
        for item in jsonArray {
            guard let wrong = item["wrong"] as? String,
                  let correct = item["correct"] as? String else {
                continue
            }
            
            let frequency = item["frequency"] as? Int ?? 1
            let confidence = min(1.0, Double(frequency) / 10.0)
            
            mistakes.append(CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: frequency,
                confidence: confidence
            ))
        }
        
        return mistakes
    }
    
    /// 合并本地和AI分析结果
    private func mergeMistakes(local: [CommonMistake], ai: [CommonMistake]) -> [CommonMistake] {
        var mergedMap: [String: CommonMistake] = [:]
        
        // 添加本地结果
        for mistake in local {
            let key = "\(mistake.wrong)|\(mistake.correct)"
            mergedMap[key] = mistake
        }
        
        // 合并AI结果
        for mistake in ai {
            let key = "\(mistake.wrong)|\(mistake.correct)"
            if let existing = mergedMap[key] {
                // 合并频率和置信度
                var updated = existing
                updated.frequency = max(existing.frequency, mistake.frequency)
                updated.confidence = max(existing.confidence, mistake.confidence)
                mergedMap[key] = updated
            } else {
                mergedMap[key] = mistake
            }
        }
        
        return Array(mergedMap.values).sorted { $0.frequency > $1.frequency }
    }
    
    /// 找出词级别的差异
    private func findWordDifferences(original: String, corrected: String) -> [(wrong: String, correct: String)] {
        let originalWords = original.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let correctedWords = corrected.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        
        var differences: [(wrong: String, correct: String)] = []
        
        // 简单的逐词比较
        let minCount = min(originalWords.count, correctedWords.count)
        for i in 0..<minCount {
            if originalWords[i] != correctedWords[i] {
                differences.append((wrong: originalWords[i], correct: correctedWords[i]))
            }
        }
        
        return differences
    }
}

enum MistakeAnalyzerError: LocalizedError {
    case invalidEndpoint
    case requestFailed
    case invalidResponse
    
    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "无效的API端点"
        case .requestFailed:
            return "AI分析请求失败"
        case .invalidResponse:
            return "AI返回格式无效"
        }
    }
}

/// 从 AI 校正前后记录中提炼可审核的术语纠错候选。
///
/// 只使用本地已经存在的 originalText → processedText 对照，不联网，也不会自动写入词库。
/// 用户在设置页审核后，才会把选中的候选加入术语包。
enum TerminologyCandidateAnalyzer {
    private static let maxTokenCount = 180
    private static let maxCandidateLength = 64

    static func analyze(
        records: [AIProcessingHistoryRecord],
        existingRules: [CommonMistake] = []
    ) -> [CommonMistake] {
        let existingKeys = Set(existingRules.map { normalizedKey(wrong: $0.wrong, correct: $0.correct) })
        var aggregated: [String: CommonMistake] = [:]

        for record in records where record.status == .succeeded && record.didModifyText {
            for pair in changedPairs(original: record.originalText, processed: record.processedText) {
                guard isUsefulCandidate(wrong: pair.wrong, correct: pair.correct) else { continue }

                let key = normalizedKey(wrong: pair.wrong, correct: pair.correct)
                guard !existingKeys.contains(key) else { continue }

                if var existing = aggregated[key] {
                    existing.frequency += 1
                    existing.confidence = confidence(for: existing.frequency)
                    existing.lastUpdated = Date()
                    aggregated[key] = existing
                } else {
                    aggregated[key] = CommonMistake(
                        wrong: pair.wrong,
                        correct: pair.correct,
                        frequency: 1,
                        confidence: confidence(for: 1),
                        category: .terminology
                    )
                }
            }
        }

        return aggregated.values.sorted {
            if $0.frequency != $1.frequency { return $0.frequency > $1.frequency }
            return $0.correct.localizedCaseInsensitiveCompare($1.correct) == .orderedAscending
        }
    }

    private static func normalizedKey(wrong: String, correct: String) -> String {
        "\(wrong.lowercased())\u{0}\(correct.lowercased())"
    }

    private static func confidence(for frequency: Int) -> Double {
        min(0.95, 0.45 + Double(max(0, frequency - 1)) * 0.12)
    }

    private static func isUsefulCandidate(wrong: String, correct: String) -> Bool {
        guard !wrong.isEmpty, !correct.isEmpty, wrong != correct,
              wrong.count <= maxCandidateLength, correct.count <= maxCandidateLength else {
            return false
        }

        let technicalSignal = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return wrong.unicodeScalars.contains(where: technicalSignal.contains)
            || correct.unicodeScalars.contains(where: technicalSignal.contains)
    }

    private static func changedPairs(original: String, processed: String) -> [(wrong: String, correct: String)] {
        let originalTokens = tokens(in: original)
        let processedTokens = tokens(in: processed)
        guard !originalTokens.isEmpty, !processedTokens.isEmpty,
              originalTokens.count <= maxTokenCount, processedTokens.count <= maxTokenCount else {
            return []
        }

        var lcs = Array(
            repeating: Array(repeating: 0, count: processedTokens.count + 1),
            count: originalTokens.count + 1
        )
        for i in stride(from: originalTokens.count - 1, through: 0, by: -1) {
            for j in stride(from: processedTokens.count - 1, through: 0, by: -1) {
                if originalTokens[i] == processedTokens[j] {
                    lcs[i][j] = lcs[i + 1][j + 1] + 1
                } else {
                    lcs[i][j] = max(lcs[i + 1][j], lcs[i][j + 1])
                }
            }
        }

        var i = 0
        var j = 0
        var removed: [String] = []
        var added: [String] = []
        var pairs: [(wrong: String, correct: String)] = []

        func flush() {
            guard !removed.isEmpty, !added.isEmpty else {
                removed.removeAll(keepingCapacity: true)
                added.removeAll(keepingCapacity: true)
                return
            }
            pairs.append((removed.joined(separator: " "), added.joined(separator: " ")))
            removed.removeAll(keepingCapacity: true)
            added.removeAll(keepingCapacity: true)
        }

        while i < originalTokens.count || j < processedTokens.count {
            if i < originalTokens.count, j < processedTokens.count,
               originalTokens[i] == processedTokens[j] {
                flush()
                i += 1
                j += 1
            } else if j == processedTokens.count
                        || (i < originalTokens.count && lcs[i + 1][j] >= lcs[i][j + 1]) {
                removed.append(originalTokens[i])
                i += 1
            } else {
                added.append(processedTokens[j])
                j += 1
            }
        }
        flush()
        return pairs
    }

    private static func tokens(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"[A-Za-z0-9]+(?:[._/+:#-][A-Za-z0-9]+)*|[\p{Han}]+"#
        ) else { return [] }

        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return regex.matches(in: text, range: range).map { nsText.substring(with: $0.range) }
    }
}

/// 可以安全读取的本地外部记录来源。
///
/// 这些来源只在用户点击“扫描外部记录”时读取；扫描结果是词频，不会把原始对话写入 QEcho。
enum ExternalTerminologySource: String, CaseIterable, Hashable, Identifiable, Sendable {
    case claudeCode
    case codex
    case chatGPT

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .chatGPT: "ChatGPT"
        }
    }
}

/// 外部对话中出现的高频技术词。term 是候选正确写法，不等同于可直接启用的纠错规则。
struct ExternalTerminologyToken: Identifiable, Equatable, Sendable {
    let id: UUID
    let term: String
    let frequency: Int
    let sources: Set<ExternalTerminologySource>

    nonisolated init(id: UUID = UUID(), term: String, frequency: Int, sources: Set<ExternalTerminologySource>) {
        self.id = id
        self.term = term
        self.frequency = frequency
        self.sources = sources
    }
}

/// 外部来源扫描器：Claude Code JSONL、Codex 本地线程库，以及 ChatGPT 桌面端可读的本地 JSON。
/// 不读取凭据文件，不记录原文，不会自动修改术语包。
enum ExternalTerminologyScanner {
    private nonisolated static let maxFileBytes = 8 * 1024 * 1024
    private nonisolated static let commonWords: Set<String> = [
        "the", "and", "for", "with", "from", "this", "that", "have", "your", "you", "are", "was",
        "will", "can", "not", "but", "use", "using", "into", "then", "than", "also", "just", "here",
        "there", "what", "when", "where", "how", "why", "all", "some", "only", "true", "false", "null",
        "return", "value", "values", "text", "file", "files", "data", "user", "input", "output"
    ]

    /// 读取已知来源并返回按频率倒序的技术词。
    nonisolated static func scan(sources: Set<ExternalTerminologySource>) -> [ExternalTerminologyToken] {
        var counts: [String: Int] = [:]
        var sourceMap: [String: Set<ExternalTerminologySource>] = [:]
        var displayMap: [String: String] = [:]

        for source in sources {
            let texts = texts(for: source)
            for text in texts {
                for token in extractTechnicalTokens(from: text) {
                    let key = token.lowercased()
                    counts[key, default: 0] += 1
                    sourceMap[key, default: []].insert(source)
                    displayMap[key] = displayMap[key] ?? token
                }
            }
        }

        return counts.compactMap { key, frequency in
            guard frequency >= 2 else { return nil }
            return ExternalTerminologyToken(
                term: displayMap[key] ?? key,
                frequency: frequency,
                sources: sourceMap[key] ?? []
            )
        }
        .sorted {
            if $0.frequency != $1.frequency { return $0.frequency > $1.frequency }
            return $0.term.localizedCaseInsensitiveCompare($1.term) == .orderedAscending
        }
        .prefix(120)
        .map { $0 }
    }

    /// 暴露纯文本提取逻辑，便于用固定样本测试，不触碰用户目录。
    nonisolated static func extractTechnicalTokens(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"[A-Za-z][A-Za-z0-9]*(?:[._/+:#-][A-Za-z0-9]+)*"#
        ) else { return [] }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return regex.matches(in: text, range: range).compactMap { match in
            let token = nsText.substring(with: match.range)
            let lower = token.lowercased()
            guard token.count >= 2, token.count <= 48,
                  lower.rangeOfCharacter(from: .letters) != nil,
                  !commonWords.contains(lower) else { return nil }
            let hasTechnicalSignal = token.rangeOfCharacter(from: .uppercaseLetters) != nil
                || token.rangeOfCharacter(from: .decimalDigits) != nil
                || token.rangeOfCharacter(from: CharacterSet(charactersIn: "._/+:#-")) != nil
                || token.count >= 4
            return hasTechnicalSignal ? token : nil
        }
    }

    private nonisolated static func texts(for source: ExternalTerminologySource) -> [String] {
        switch source {
        case .claudeCode:
            return readClaudeCodeTexts()
        case .codex:
            return readCodexTexts()
        case .chatGPT:
            return readChatGPTTexts()
        }
    }

    private nonisolated static func texts(for sources: Set<ExternalTerminologySource>) -> [String] {
        sources.flatMap { texts(for: $0) }
    }

    private nonisolated static func readClaudeCodeTexts() -> [String] {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects/-Users-rocky-Sites-fastv", isDirectory: true)
        return readJSONLTexts(in: root)
    }

    private nonisolated static func readJSONLTexts(in root: URL) -> [String] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var result: [String] = []
        for file in files where file.pathExtension == "jsonl" {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey]),
                  (values.fileSize ?? 0) <= maxFileBytes,
                  let data = try? Data(contentsOf: file),
                  let content = String(data: data, encoding: .utf8) else { continue }
            for line in content.split(separator: "\n", omittingEmptySubsequences: true) {
                guard let lineData = line.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: lineData) else { continue }
                result.append(contentsOf: strings(in: json))
            }
        }
        return result
    }

    private nonisolated static func readCodexTexts() -> [String] {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/thread_history_1.sqlite")
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else { return [] }
        defer { sqlite3_close(db) }

        let sql = "SELECT item_json FROM thread_items WHERE item_type = 'userMessage' ORDER BY created_at_ms DESC LIMIT 500;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        defer { sqlite3_finalize(statement) }

        var result: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let raw = sqlite3_column_text(statement, 0) else { continue }
            let jsonText = String(cString: raw)
            guard let data = jsonText.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            result.append(contentsOf: strings(in: json))
        }
        return result
    }

    private nonisolated static func readChatGPTTexts() -> [String] {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.openai.chat", isDirectory: true)
        // ChatGPT 桌面端当前没有发现可读的对话正文；保留这个来源以支持后续导出的 JSON 落盘格式。
        return readJSONTexts(in: root)
    }

    private nonisolated static func readJSONTexts(in root: URL) -> [String] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [String] = []
        for case let file as URL in enumerator where file.pathExtension == "json" {
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) <= maxFileBytes,
                  let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            result.append(contentsOf: strings(in: json))
        }
        return result
    }

    private nonisolated static func strings(in value: Any) -> [String] {
        switch value {
        case let string as String:
            return string.count >= 2 ? [string] : []
        case let dictionary as [String: Any]:
            return dictionary.flatMap { key, value in
                ["text", "content", "message", "prompt", "input", "output", "summary"].contains(key.lowercased())
                    ? strings(in: value)
                    : []
            }
        case let array as [Any]:
            return array.flatMap(strings(in:))
        default:
            return []
        }
    }

}

extension TerminologyCandidateAnalyzer {
    /// 使用应用当前 AI 配置，把外部高频词与语音历史中的变体归一化为待审核纠错候选。
    /// AI 只返回候选，不会直接写入规则。
    @MainActor
    static func normalizeWithAI(
        externalTerms: [ExternalTerminologyToken],
        voiceRecords: [VoiceInputHistoryRecord],
        existingRules: [CommonMistake]
    ) async throws -> [CommonMistake] {
        guard InputExperiencePreferences.shared.developerAccess else { throw CancellationError() }
        let config = UserPreferences.shared.getActiveConfig()
        let terms = externalTerms.prefix(100).map { "{\"term\":\"\($0.term)\",\"frequency\":\($0.frequency)}" }.joined(separator: ",")
        let voice = voiceRecords.prefix(120).map { $0.text }.joined(separator: "\n")
        let prompt = """
        你在帮助中文语音输入建立技术术语纠错规则。请根据外部对话中高频出现的英文技术词，以及用户真实语音识别历史，找出可能的中英文混合语音误识别。
        外部高频术语 JSON：[\(terms)]
        语音识别历史（每行一条）：
        \(voice.prefix(12000))

        只返回 JSON 数组，不要 Markdown。每项格式为 {"wrong":"语音中出现的错误片段","correct":"外部术语中的标准写法","frequency":1,"confidence":0.8}。
        只保留确实能从语音历史推断、且 correct 来自外部术语的候选；不要生成普通英语、不要把正确词映射到自己、不要解释。
        """
        let response = try await OllamaService.shared.optimizeTranscript(
            text: prompt,
            profile: config.profile,
            model: config.model,
            timeout: config.timeout,
            systemPrompt: "你是严格的术语归一化器，只输出合法 JSON 数组。",
            useMistakes: false,
            useHighFrequencyWords: false,
            isRawUserPrompt: true
        )

        let parsed = parseAIJSON(response)
        let existingKeys = Set(existingRules.map { "\($0.wrong.lowercased())\u{0}\($0.correct.lowercased())" })
        return parsed.compactMap { item in
            guard let wrong = item["wrong"] as? String,
                  let correct = item["correct"] as? String,
                  !wrong.isEmpty, !correct.isEmpty, wrong.lowercased() != correct.lowercased() else { return nil }
            let key = "\(wrong.lowercased())\u{0}\(correct.lowercased())"
            guard !existingKeys.contains(key) else { return nil }
            let frequency = max(1, item["frequency"] as? Int ?? 1)
            let confidence = min(0.95, max(0.5, item["confidence"] as? Double ?? 0.7))
            return CommonMistake(wrong: wrong, correct: correct, frequency: frequency, confidence: confidence, category: .terminology)
        }
    }

    private static func parseAIJSON(_ text: String) -> [[String: Any]] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "["), let end = trimmed.lastIndex(of: "]"), start <= end else { return [] }
        let json = String(trimmed[start...end])
        guard let data = json.data(using: .utf8), let value = try? JSONSerialization.jsonObject(with: data) else { return [] }
        return value as? [[String: Any]] ?? []
    }
}

