//
//  CommonMistakeManager.swift
//  fastv
//
//  Created by rocky on 2025/11/19.
//

import Foundation
import Combine

/// 常错词管理器
@MainActor
class CommonMistakeManager: ObservableObject {
    static let shared = CommonMistakeManager()
    
    @Published private(set) var mistakes: [CommonMistake] = []
    /// 词库无法解码时为 true：禁止静默覆盖原数据，界面需要提示用户只读。
    @Published private(set) var isStorageReadOnly = false
    @Published var enableAutoCorrection: Bool {
        didSet {
            defaults.set(enableAutoCorrection, forKey: "commonMistakeEnableAutoCorrection")
        }
    }
    
    static let maximumAIHints = 20
    private static let maximumLocalCorrections = 100
    private var storageIsReadable = true
    private let defaults: UserDefaults
    private let storageKey = "commonMistakes"
    private var correctionCache: [String: String] = [:] // 缓存：错误词 -> 正确词
    private var sortedMistakesCache: [CommonMistake]? // 缓存排序后的常错词
    private var regexCache: [String: NSRegularExpression] = [:] // 缓存正则表达式
    
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enableAutoCorrection = defaults.bool(forKey: "commonMistakeEnableAutoCorrection")
        loadMistakes()
        initializeBuiltInRules()
        updateCache()
    }
    
    /// 添加或更新常错词
    func addOrUpdate(
        wrong: String,
        correct: String,
        frequency: Int = 1,
        confidence: Double = 0.5,
        category: CorrectionCategory = .other
    ) {
        // 查找是否已存在
        if let index = mistakes.firstIndex(where: { $0.wrong == wrong && $0.correct == correct }) {
            // 更新现有记录
            var mistake = mistakes[index]
            let newFrequency = mistake.frequency + frequency
            let newConfidence = max(mistake.confidence, confidence)
            mistake.update(frequency: newFrequency, confidence: newConfidence)
            // 如果显式传入了术语类别，把已有条目升级为术语
            if category == .terminology {
                mistake.category = .terminology
            }
            mistakes[index] = mistake
        } else {
            // 添加新记录
            let mistake = CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: frequency,
                confidence: confidence,
                category: category
            )
            mistakes.append(mistake)
        }

        invalidateCaches()
        saveMistakes()
    }
    
    /// 删除常错词
    func remove(_ mistake: CommonMistake) {
        mistakes.removeAll { $0.id == mistake.id }
        invalidateCaches()
        saveMistakes()
    }
    
    /// 删除多个常错词
    func remove(_ mistakes: [CommonMistake]) {
        let ids = Set(mistakes.map { $0.id })
        self.mistakes.removeAll { ids.contains($0.id) }
        invalidateCaches()
        saveMistakes()
    }
    
    /// 更新常错词
    func update(_ mistake: CommonMistake) {
        if let index = mistakes.firstIndex(where: { $0.id == mistake.id }) {
            mistakes[index] = mistake
            invalidateCaches()
            saveMistakes()
        }
    }
    
    /// 应用常错词修正
    func applyCorrections(to text: String) -> String {
        guard enableAutoCorrection, !mistakes.isEmpty, !text.isEmpty else { return text }
        let matched = prioritizedMatches(in: text, limit: Self.maximumLocalCorrections)
        guard !matched.isEmpty else { return text }

        var replacements: [(range: NSRange, text: String)] = []
        for entry in matched {
            for range in entry.ranges {
                replacements.append((range, entry.mistake.correct))
            }
        }

        // 始终匹配原文，优先级高的规则占用范围；不让后续规则再次改写术语结果。
        let result = NSMutableString(string: text)
        for replacement in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            result.replaceCharacters(in: replacement.range, with: replacement.text)
        }
        return result as String
    }

    /// 本地替换和 AI 词典共用同一命中与优先级规则；本地总开关只控制自动替换。
    func matchingCorrections(in text: String, limit: Int) -> [CommonMistake] {
        prioritizedMatches(in: text, limit: limit).map(\.mistake)
    }

    /// 一次扫描同时得到命中规则与范围，`applyCorrections` 与 AI 词典不再各跑一遍正则。
    private func prioritizedMatches(in text: String, limit: Int) -> [(mistake: CommonMistake, ranges: [NSRange])] {
        guard !text.isEmpty, limit > 0 else { return [] }
        let range = NSRange(location: 0, length: text.utf16.count)
        var selected: [(mistake: CommonMistake, ranges: [NSRange])] = []
        var occupiedRanges: [NSRange] = []
        for mistake in getSortedMistakes() {
            guard mistake.isEnabled, !mistake.wrong.isEmpty else { continue }
            // 术语用大小写不敏感正则，Unicode case folding 不等于 lowercased().contains，跳过预筛。
            if !mistake.category.isTerminology {
                guard text.contains(mistake.wrong) else { continue }
            }
            let regex = getOrCreateRegex(for: mistake.wrong, caseInsensitive: mistake.category.isTerminology)
            let matches = regex.matches(in: text, range: range).map(\.range).filter { match in
                !occupiedRanges.contains { NSIntersectionRange($0, match).length > 0 }
            }
            guard !matches.isEmpty else { continue }
            selected.append((mistake, matches))
            occupiedRanges.append(contentsOf: matches)
            if selected.count == limit { break }
        }
        return selected
    }

    /// 获取排序后的常错词（使用缓存）
    /// 术语类（.terminology）始终排在最前，确保 "OpenAI"/"GitHub" 这种专有名词
    /// 优先于一般的错字纠正生效；同类内部仍按 confidence 降序。
    private func getSortedMistakes() -> [CommonMistake] {
        if let cached = sortedMistakesCache {
            return cached
        }
        let sorted = mistakes.sorted { lhs, rhs in
            if lhs.category.isTerminology != rhs.category.isTerminology {
                return lhs.category.isTerminology
            }
            if lhs.isBuiltIn != rhs.isBuiltIn { return !lhs.isBuiltIn }
            if lhs.wrong.count != rhs.wrong.count { return lhs.wrong.count > rhs.wrong.count }
            if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        sortedMistakesCache = sorted
        return sorted
    }

    /// 获取或创建正则表达式（使用缓存）。
    /// `caseInsensitive=true` 用于术语包：用户说 "open ai" / "Open AI" 都能命中术语 "OpenAI"。
    private func getOrCreateRegex(for pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        let cacheKey = caseInsensitive ? "ci::\(pattern)" : pattern
        if let cached = regexCache[cacheKey] {
            return cached
        }
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
        let hasASCIIToken = pattern.range(of: "[A-Za-z0-9_]", options: .regularExpression) != nil
        let escapedPattern = hasASCIIToken
            ? "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])"
            : escaped
        var options: NSRegularExpression.Options = []
        if caseInsensitive { options.insert(.caseInsensitive) }
        if let regex = try? NSRegularExpression(pattern: escapedPattern, options: options) {
            regexCache[cacheKey] = regex
            return regex
        }
        // 如果创建失败，返回一个不会匹配任何内容的正则
        return try! NSRegularExpression(pattern: "(?!.*)", options: [])
    }
    
    /// 获取统计信息
    func totalCount() -> Int {
        mistakes.count
    }
    
    /// 获取总修正次数
    func totalCorrections() -> Int {
        mistakes.reduce(0) { $0 + $1.frequency }
    }
    
    /// 切换内置规则的启用状态
    func toggleBuiltInRule(_ mistake: CommonMistake) {
        guard mistake.isBuiltIn else { return }
        
        if let index = mistakes.firstIndex(where: { $0.id == mistake.id }) {
            mistakes[index].isEnabled.toggle()
            invalidateCaches()
            saveMistakes()
        }
    }
    
    /// 获取内置规则数量
    func builtInRulesCount() -> Int {
        mistakes.filter { $0.isBuiltIn }.count
    }
    
    /// 获取自定义规则数量
    func customRulesCount() -> Int {
        mistakes.filter { !$0.isBuiltIn }.count
    }
    
    /// 获取启用的内置规则数量
    func enabledBuiltInRulesCount() -> Int {
        mistakes.filter { $0.isBuiltIn && $0.isEnabled }.count
    }
    
    /// 更新缓存
    private func updateCache() {
        correctionCache.removeAll()
        for mistake in mistakes {
            correctionCache[mistake.wrong] = mistake.correct
        }
    }
    
    /// 使缓存失效
    private func invalidateCaches() {
        updateCache()
        sortedMistakesCache = nil
        regexCache.removeAll()
    }
    
    // MARK: - Persistence
    
    @discardableResult
    private func saveMistakes() -> Bool {
        guard storageIsReadable else {
            print("⚠️ [CommonMistakeManager] 词库读取失败，保留原始数据，跳过保存")
            return false
        }
        do {
            defaults.set(try JSONEncoder().encode(mistakes), forKey: storageKey)
            return true
        } catch {
            print("⚠️ [CommonMistakeManager] 编码纠错规则失败: \(error.localizedDescription)")
            return false
        }
    }
    
    private func loadMistakes() {
        guard let stored = defaults.object(forKey: storageKey) else {
            mistakes = []
            return
        }
        guard let data = stored as? Data else {
            storageIsReadable = false
            isStorageReadOnly = true
            print("⚠️ [CommonMistakeManager] 已保存词库的数据类型无效，保留原始数据并跳过迁移")
            return
        }

        do {
            mistakes = try JSONDecoder().decode([CommonMistake].self, from: data)
        } catch {
            storageIsReadable = false
            isStorageReadOnly = true
            print("⚠️ [CommonMistakeManager] 无法解码已保存词库，保留原始数据并跳过迁移")
        }
    }
    
    // MARK: - Built-in Rules
    
    /// v4 对所有旧版本执行一次保守迁移，只退役能确认属于旧出厂配置的规则。
    private func initializeBuiltInRules() {
        // v5 增加了从本机语音/AI 历史中提炼出的高置信技术术语别名。
        // 只追加术语，不覆盖用户已有条目或用户手动关闭的规则。
        let migrationKey = "hasInitializedBuiltInRules_v5"
        guard storageIsReadable else { return }
        if !defaults.bool(forKey: migrationKey) {
            let legacy = legacyBuiltInRules()
            let safeRules = legacy.filter { $0.category == .terminology || $0.category == .punctuation }
            let retiredKeys = Set(legacy.filter {
                $0.category != .terminology && $0.category != .punctuation
            }.map(Self.ruleKey))
            mistakes.removeAll { $0.isBuiltIn && retiredKeys.contains(Self.ruleKey($0)) }
            // 极老用户可能跳过 v2/v3：v1 里曾有、之后已移除的叠词规则也要一并退役。
            let v1Pairs = Set(Self.legacyV1OnlyRepetitions.map { "\($0.0)\u{0}\($0.1)" })
            mistakes.removeAll { $0.isBuiltIn && v1Pairs.contains("\($0.wrong)\u{0}\($0.correct)") }

            // 自定义同映射也算已存在，避免重新引入启用的出厂副本覆盖用户选择。
            let existingPairs = Set(mistakes.map { "\($0.wrong)\u{0}\($0.correct)" })
            mistakes.append(contentsOf: safeRules.filter {
                !existingPairs.contains("\($0.wrong)\u{0}\($0.correct)")
            })
            guard saveMistakes() else { return }
            defaults.set(true, forKey: migrationKey)
        }

        initializePublishedTerminology()
    }

    /// 随当前版本发布的一组高频技术术语初始化规则。
    ///
    /// 这些规则来自本机语音/AI 历史中反复出现的中英文混合输入，首启时只追加缺失项；
    /// 用户已有的自定义映射或已关闭的同映射不会被覆盖。
    private func initializePublishedTerminology() {
        let migrationKey = "hasInitializedBuiltInRules_v6"
        guard !defaults.bool(forKey: migrationKey) else { return }

        let publishedRules: [(String, String)] = [
            ("openai", "OpenAI"),
            ("chatgpt", "ChatGPT"),
            ("claude code", "Claude Code"),
            ("clod code", "Claude Code"),
            ("cloud code", "Claude Code"),
            ("codex", "Codex"),
            ("source kit", "SourceKit"),
            ("sourcekit", "SourceKit"),
            ("swift package manager", "Swift Package Manager"),
            ("swiftpm", "Swift Package Manager"),
            ("x test", "XCTest"),
            ("xctest", "XCTest"),
            ("json l", "JSONL"),
            ("jsonl", "JSONL"),
            ("web socket", "WebSocket"),
            ("websocket", "WebSocket"),
            ("url session", "URLSession"),
            ("user defaults", "UserDefaults"),
            ("app intents", "AppIntents"),
            ("appintents", "AppIntents"),
            ("sqlite 3", "SQLite3"),
            ("sqlite3", "SQLite3"),
            ("onnx runtime", "ONNX Runtime"),
            ("core ml", "CoreML"),
            ("natural language", "Natural Language"),
            ("swift concurrency", "Swift Concurrency"),
            ("async await", "async/await"),
            ("api endpoint", "API endpoint"),
            ("open ai api", "OpenAI API"),
            ("open ai sdk", "OpenAI SDK"),
            ("git hub actions", "GitHub Actions"),
            ("github actions", "GitHub Actions"),
            ("postgre sql", "PostgreSQL"),
            ("mongo db", "MongoDB"),
            ("tailwind css", "Tailwind CSS"),
            ("vite js", "Vite"),
            ("x code", "Xcode"),
            ("swift ui", "SwiftUI"),
            ("mac os", "macOS"),
            ("i phone", "iPhone")
        ]

        let existingPairs = Set(mistakes.map { "\($0.wrong)\u{0}\($0.correct)" })
        let additions = publishedRules.compactMap { wrong, correct -> CommonMistake? in
            guard !existingPairs.contains("\(wrong)\u{0}\(correct)") else { return nil }
            return CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: 0,
                confidence: 1.0,
                isBuiltIn: true,
                isEnabled: true,
                category: .terminology
            )
        }
        mistakes.append(contentsOf: additions)
        guard saveMistakes() else { return }
        defaults.set(true, forKey: migrationKey)
    }

    private static func ruleKey(_ rule: CommonMistake) -> String {
        "\(rule.category.rawValue)\u{0}\(rule.wrong)\u{0}\(rule.correct)"
    }

    /// v1 出厂规则里已移除、但仍可能留在极老用户词库中的叠词映射。
    private static let legacyV1OnlyRepetitions: [(String, String)] = [
        ("谢谢", "谢"), ("看看", "看"), ("说说", "说"), ("想想", "想"),
        ("听听", "听"), ("做做", "做"), ("用用", "用"), ("去去", "去"),
        ("来来", "来"), ("走走", "走"), ("学学", "学"), ("写写", "写"),
        ("读读", "读"), ("买买", "买"), ("吃吃", "吃"), ("喝喝", "喝"),
        ("睡睡", "睡"), ("玩玩", "玩"), ("等等", "等"), ("帮帮", "帮")
    ]

    /// 历史出厂目录只用于确认退役映射；新出厂仅启用术语与标点。
    private func legacyBuiltInRules() -> [CommonMistake] {
        var rules: [CommonMistake] = []
        
        // 重复词规则（v2 精简：移除会误伤合理叠词的规则，如谢谢、看看、说说、我看看、100 等）
        // 仅保留明显口吃/误识别的重复，不处理动词重叠（说说、看看、想想）、谢谢、连续数字
        let repetitionRules: [(String, String)] = [
            ("就就", "就"), ("这这", "这"), ("那那", "那"),
            ("的的", "的"), ("了了", "了"), ("在在", "在"),
            ("是是", "是"), ("有有", "有"), ("会会", "会"),
            ("能能", "能"), ("要要", "要"),
            ("卖卖", "卖"),
            ("对对", "对"), ("错错", "错"), ("好好", "好"),
            ("坏坏", "坏"), ("大大", "大"), ("小小", "小"),
            ("多多", "多"), ("少少", "少"), ("新新", "新"),
            ("旧旧", "旧"), ("快快", "快"), ("慢慢", "慢"),
            ("高高", "高"), ("低低", "低"), ("长长", "长"),
            ("短短", "短"), ("热热", "热"), ("冷冷", "冷"),
            ("开开", "开"), ("关关", "关"), ("上上", "上"),
            ("下下", "下"), ("前前", "前"), ("后后", "后"),
            ("左左", "左"), ("右右", "右"), ("里里", "里"),
            ("外外", "外"), ("中中", "中"), ("间间", "间"),
            ("就是就是", "就是"), ("然后然后", "然后"),
            ("所以所以", "所以"), ("但是但是", "但是"),
            ("因为因为", "因为"), ("如果如果", "如果"),
            ("虽然虽然", "虽然"), ("不过不过", "不过"),
            ("而且而且", "而且"), ("并且并且", "并且"),
            ("或者或者", "或者"), ("还是还是", "还是"),
            ("这个这个", ""), ("那个那个", ""),
            ("什么什么", "什么"), ("怎么怎么", "怎么"),
            ("为什么为什么", "为什么"), ("怎么样怎么样", "怎么样"),
            ("哪里哪里", "哪里"), ("哪个哪个", "哪个"),
            ("哪些哪些", "哪些"), ("多少多少", "多少"),
            ("很很", "很"), ("非常非常", "非常"),
            ("特别特别", "特别"), ("超级超级", "超级"),
            ("十分十分", "十分"), ("相当相当", "相当"),
            ("比较比较", "比较"), ("有点有点", "有点"),
            // 已移除：说说、做做、用用、去去、来来、走走、想想、听听、学学、写写、读读、买买、吃吃、喝喝、睡睡、玩玩、等等、帮帮（会误伤"谢谢""我看看"等合理叠词）
            // 已移除：看看看、说说说 等三连（会误伤"我看看"）
        ]
        
        for (wrong, correct) in repetitionRules {
            rules.append(CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: 0,
                confidence: 1.0,
                isBuiltIn: true,
                isEnabled: true,
                category: .repetition
            ))
        }
        
        // 填充词规则
        let fillerRules: [(String, String)] = [
            ("嗯", ""), ("啊", ""), ("呃", ""), ("哦", ""), ("哎", ""), ("诶", ""),
            ("额", ""), ("嗯嗯", ""), ("啊啊", ""), ("呃呃", ""), ("哦哦", ""),
            ("就是说", ""), ("然后呢", ""),
            ("嗯那个", ""), ("啊那个", ""), ("呃那个", ""),
            ("那个什么", ""), ("这个什么", ""),
            ("就是那个", ""), ("就是那个什么", ""),
            ("然后那个", ""), ("然后那个什么", ""),
            ("怎么说呢", ""), ("怎么说", ""),
            ("其实", ""), ("其实呢", ""), ("其实那个", ""),
            ("反正", ""), ("反正呢", ""), ("反正那个", ""),
            ("大概", ""), ("大概呢", ""), ("大概那个", ""),
            ("可能", ""), ("可能呢", ""), ("可能那个", ""),
            ("应该", ""), ("应该呢", ""), ("应该那个", ""),
            ("好像", ""), ("好像呢", ""), ("好像那个", ""),
            ("感觉", ""), ("感觉呢", ""), ("感觉那个", ""),
            ("觉得", ""), ("觉得呢", ""), ("觉得那个", ""),
            ("嗯啊", ""), ("啊嗯", ""), ("呃啊", ""),
            ("哦啊", ""), ("哎啊", ""), ("诶啊", ""),
            ("那个啥", ""), ("这个啥", ""),
            ("是吧", ""), ("对吧", ""),
        ]
        
        for (wrong, correct) in fillerRules {
            rules.append(CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: 0,
                confidence: 1.0,
                isBuiltIn: true,
                isEnabled: true,
                category: .filler
            ))
        }
        
        // 数字规则（仅单字重复口误，不处理阿拉伯数字如 100）
        let numberRules: [(String, String)] = [
            ("一一", "一"), ("二二", "二"), ("三三", "三"),
            ("四四", "四"), ("五五", "五"), ("六六", "六"),
            ("七七", "七"), ("八八", "八"), ("九九", "九"),
            ("十十", "十"), ("千千", "千"),
            // 已移除万万：会误伤"万万不可"等合理用法
        ]
        
        for (wrong, correct) in numberRules {
            rules.append(CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: 0,
                confidence: 1.0,
                isBuiltIn: true,
                isEnabled: true,
                category: .number
            ))
        }
        
        // 时间规则（移除"年年"：会误伤"年年有余"等）
        let timeRules: [(String, String)] = [
            ("月月", "月"), ("日日", "日"),
            ("时时", "时"), ("分分", "分"), ("秒秒", "秒"),
            ("周周", "周"), ("天天", "天"),
            ("今天今天", "今天"), ("明天明天", "明天"),
            ("昨天昨天", "昨天"), ("现在现在", "现在"),
            ("刚才刚才", "刚才"), ("以后以后", "以后"),
            ("以前以前", "以前"), ("之前之前", "之前"),
            ("之后之后", "之后"),
        ]
        
        for (wrong, correct) in timeRules {
            rules.append(CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: 0,
                confidence: 1.0,
                isBuiltIn: true,
                isEnabled: true,
                category: .time
            ))
        }
        
        // 地点规则
        let locationRules: [(String, String)] = [
            ("这里这里", "这里"), ("那里那里", "那里"),
            ("这边这边", "这边"), ("那边那边", "那边"),
            ("上面上面", "上面"), ("下面下面", "下面"),
            ("前面前面", "前面"), ("后面后面", "后面"),
        ]
        
        for (wrong, correct) in locationRules {
            rules.append(CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: 0,
                confidence: 1.0,
                isBuiltIn: true,
                isEnabled: true,
                category: .location
            ))
        }
        
        // 人称规则
        let pronounRules: [(String, String)] = [
            ("我我", "我"), ("你你", "你"), ("他他", "他"),
            ("她她", "她"), ("它它", "它"), ("我们我们", "我们"),
            ("你们你们", "你们"), ("他们他们", "他们"),
            ("她们她们", "她们"), ("它们它们", "它们"),
        ]
        
        for (wrong, correct) in pronounRules {
            rules.append(CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: 0,
                confidence: 1.0,
                isBuiltIn: true,
                isEnabled: true,
                category: .pronoun
            ))
        }

        let mixedLanguageTerminologyRules: [(String, String)] = [
            ("麦克 app", "Mac app"),
            ("麦克APP", "Mac app"),
            ("麦克应用", "Mac app"),
            ("麦克软件", "Mac app"),
            ("马克 app", "Mac app"),
            ("mac app", "Mac app"),
            ("麦克 OS", "macOS"),
            ("麦克OS", "macOS"),
            ("麦克系统", "macOS"),
            ("Mac OS", "macOS"),
            ("mac os", "macOS"),
            ("麦克电脑", "Mac"),
            ("open ai", "OpenAI"),
            ("chat gpt", "ChatGPT"),
            ("g p t", "GPT"),
            ("git hub", "GitHub"),
            ("github", "GitHub"),
            ("git lab", "GitLab"),
            ("type script", "TypeScript"),
            ("java script", "JavaScript"),
            ("node js", "Node.js"),
            ("react js", "React"),
            ("vue js", "Vue.js"),
            ("next js", "Next.js"),
            ("nuxt js", "Nuxt.js"),
            ("tail wind", "Tailwind CSS"),
            ("vs code", "VS Code"),
            ("visual studio code", "Visual Studio Code"),
            ("x code", "Xcode"),
            ("swift ui", "SwiftUI"),
            ("uikit", "UIKit"),
            ("app kit", "AppKit"),
            ("i o s", "iOS"),
            ("i pad o s", "iPadOS"),
            ("watch o s", "watchOS"),
            ("k 8 s", "Kubernetes"),
            ("k8s", "Kubernetes"),
            ("库伯内提斯", "Kubernetes"),
            ("docker", "Docker"),
            ("postgre sql", "PostgreSQL"),
            ("postgres", "PostgreSQL"),
            ("my sql", "MySQL"),
            ("sqlite", "SQLite"),
            ("mongo db", "MongoDB"),
            ("redis", "Redis"),
            // 本机混合输入语料中反复出现的英文拆词、近音和大小写错误。
            // 别名必须足够具体，避免把普通的 "air"、"hub" 等英文误改成技术词。
            ("m c p", "MCP"),
            ("a p i", "API"),
            ("a p i k", "API Key"),
            ("api k", "API Key"),
            ("s s o", "SSO"),
            ("j s o n", "JSON"),
            ("y m l", "YAML"),
            ("h t t p", "HTTP"),
            ("h t t p s", "HTTPS"),
            ("s s h", "SSH"),
            ("d n s", "DNS"),
            ("t t s", "TTS"),
            ("c i c d", "CI/CD"),
            ("air providerder", "AI Provider"),
            ("air provider", "AI Provider"),
            ("aipro", "AI Provider"),
            ("apro", "AI Provider"),
            ("providerder", "Provider"),
            ("getthub", "GitHub"),
            ("gitthub", "GitHub"),
            ("gatet hub", "GitHub"),
            ("get hub", "GitHub"),
            ("g i t h u b", "GitHub"),
            ("geth actions", "GitHub Actions"),
            ("orent", "Origin"),
            ("ron 定时任务", "cron 定时任务"),
            ("SW bent", "SWE-bench"),
            ("SW奔奇", "SWE-bench"),
            ("S W 奔奇", "SWE-bench"),
            ("s w e bent", "SWE-bench"),
            ("swe bench", "SWE-bench"),
            ("swebench", "SWE-bench"),
            ("APIK", "API Key"),
            ("m克down", "Markdown"),
            ("m 克 down", "Markdown"),
            ("mark 克 down", "Markdown"),
            ("ihone", "iPhone"),
            ("clsim", "eSIM"),
            ("ecsim", "eSIM"),
            ("codeX", "Codex"),
            ("clo code", "Claude Code"),
            ("mus term", "MuseTerm"),
            ("willd", "WillDeep"),
            ("克劳德", "Claude"),
            ("吉特哈布", "GitHub"),
            ("查特 GPT", "ChatGPT"),
            ("cha载GBT", "ChatGPT"),
            ("chatCPT", "ChatGPT"),
            ("chatgP", "ChatGPT"),
            ("swift ui", "SwiftUI"),
            ("s w i f t u i", "SwiftUI"),
            ("core ml", "CoreML"),
            ("o n n x", "ONNX"),
            ("sense voice", "SenseVoice"),
            ("token hub", "TokenHub"),
            ("tokenh", "TokenHub"),
        ]

        for (wrong, correct) in mixedLanguageTerminologyRules {
            rules.append(CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: 0,
                confidence: 1.0,
                isBuiltIn: true,
                isEnabled: true,
                category: .terminology
            ))
        }
        
        // 标点规则
        let punctuationRules: [(String, String)] = [
            ("，，，", "，"), ("。。。", "。"),
            ("？？？", "？"), ("！！！", "！"),
        ]
        
        for (wrong, correct) in punctuationRules {
            rules.append(CommonMistake(
                wrong: wrong,
                correct: correct,
                frequency: 0,
                confidence: 1.0,
                isBuiltIn: true,
                isEnabled: true,
                category: .punctuation
            ))
        }
        
        return rules
    }
}
