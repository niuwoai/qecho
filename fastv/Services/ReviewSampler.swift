import Foundation

nonisolated struct ReviewProposal: Sendable {
    let sentence: String
    let range: Range<Int>
    let priority: Int
    let word: String
    let clip: ReviewClip
}

actor ReviewSampler {
    private struct Seen {
        let sentence: String
        let left: String
        let right: String
        let suggestion: String?
    }
    private var history = [[String: Seen]]()
    private var dictionary: Set<String>?
    private let resource: URL?
    private let window = 200
    private let sentenceLimit = 120
    private let observationLimit = 512

    init(resource: URL?, dictionary: Set<String>? = nil) {
        self.resource = resource
        self.dictionary = dictionary
    }

    private func loadDictionary() -> Bool {
        if dictionary != nil { return true }
        guard let resource, let data = try? String(contentsOf: resource, encoding: .utf8) else { return false }
        let words = data.split(separator: "\n").compactMap { line -> String? in
            let fields = line.split(separator: "\t")
            guard fields.count == 3, fields[0].count >= 2, (Int(fields[2]) ?? 0) > 0 else { return nil }
            return String(fields[0])
        }
        guard !words.isEmpty else { return false }
        dictionary = Set(words)
        return true
    }

    static func priority(_ count: Int, varied: Bool, consistent: Bool) -> Int? {
        guard count >= 2 else { return nil }
        return min(count - 1, 3) * 20 + (varied ? 25 : 0) + (consistent ? 15 : 0)
    }

    // Exclude the entire recording when surrounding audio may also contain sensitive data.
    static func sensitive(_ raw: String) -> Bool {
        let pattern = #"(?i)密码|验证码|身份证|银行卡|手机号|电话|邮箱|口令|密钥|令牌|住址|地址|password|secret|token|api[ _-]?key|https?[:：]|www\.|[@＠]|[A-Za-z0-9_-]{20}|(?:[0-9０-９零〇一二三四五六七八九幺][\s.、-]*){4}"#
        return raw.range(of: pattern, options: .regularExpression) != nil
    }

    func propose(_ snapshot: ReviewCapture.Snapshot, raw: String, known: Set<String>,
                 ai: String?, excluded: Set<String>) -> ReviewProposal? {
        guard !Task.isCancelled, !Self.sensitive(raw), loadDictionary(),
              let timeline = ReviewTimeline(snapshot, raw: raw) else { return nil }
        var seen = [String: Seen]()
        var best: ReviewProposal?
        let sentences = timeline.scalars.indices.split { "。？！；，\n!?;,".unicodeScalars.contains(timeline.scalars[$0]) }
        for indices in sentences {
            guard !Task.isCancelled, let start = indices.first, indices.count <= sentenceLimit else { continue }
            let sentence = timeline.text(start..<(start + indices.count))
            for range in ranges(sentence, known: known) {
                if seen.count >= observationLimit { break }
                let global = (start + range.lowerBound)..<(start + range.upperBound)
                let word = timeline.text(global).lowercased()
                guard seen[word] == nil, !excluded.contains(word) else { continue }
                let evidence = observation(sentence, range, raw: raw, global: global, ai: ai)
                seen[word] = evidence
                guard let score = score(word, evidence), score >= 45, score >= (best?.priority ?? 0),
                      score != best?.priority || range.count > (best?.range.count ?? 0),
                      let clip = timeline.clip(global) else { continue }
                best = ReviewProposal(sentence: sentence, range: range, priority: score, word: word, clip: clip)
            }
            if seen.count >= observationLimit { break }
        }
        if history.count >= window { history.removeFirst() }
        history.append(seen)
        return best
    }

    private func observation(_ sentence: String, _ range: Range<Int>, raw: String, global: Range<Int>, ai: String?) -> Seen {
        let chars = Array(sentence.unicodeScalars)
        let left = range.lowerBound == 0 ? "" : String(chars[range.lowerBound - 1])
        let right = range.upperBound == chars.count ? "" : String(chars[range.upperBound])
        var suggestion: String?
        if let ai, ai != raw {
            let prefix = raw.unicodeScalars.prefix(global.lowerBound)
            let suffix = raw.unicodeScalars.dropFirst(global.upperBound)
            let output = ai.unicodeScalars
            let length = output.count - prefix.count - suffix.count
            if (1...32).contains(length), output.starts(with: prefix), output.suffix(suffix.count).elementsEqual(suffix) {
                suggestion = String(output.dropFirst(prefix.count).prefix(length))
            }
        }
        return Seen(sentence: sentence.lowercased().filter { !$0.isWhitespace }, left: left, right: right, suggestion: suggestion)
    }

    private func score(_ word: String, _ current: Seen) -> Int? {
        var sentences = Set([current.sentence])
        let previous = history.compactMap { $0[word] }.filter { sentences.insert($0.sentence).inserted }
        let varied = previous.contains { $0.left != current.left } && previous.contains { $0.right != current.right }
        let suggestions = (previous + [current]).compactMap(\.suggestion)
        let consistent = suggestions.count >= 2 && Set(suggestions).count == 1
        return Self.priority(sentences.count, varied: varied, consistent: consistent)
    }

    private func ranges(_ text: String, known: Set<String>) -> [Range<Int>] {
        let chars = Array(text.unicodeScalars)
        var masked = Set<Int>()
        for word in known where !word.isEmpty {
            var rest = text[...]
            while let match = rest.range(of: word, options: .caseInsensitive) {
                let start = text.unicodeScalars.distance(from: text.startIndex, to: match.lowerBound)
                masked.formUnion(start..<(start + text[match].unicodeScalars.count))
                rest = text[match.upperBound...]
            }
        }
        for i in chars.indices where chars[i].properties.isIdeographic {
            for length in 2...6 where i + length <= chars.count {
                let range = i..<(i + length)
                if dictionary?.contains(String(String.UnicodeScalarView(chars[range]))) == true { masked.formUnion(range) }
            }
        }
        return Self.unmaskedRanges(chars, masked: masked)
    }

    private static func unmaskedRanges(_ chars: [Unicode.Scalar], masked: Set<Int>) -> [Range<Int>] {
        var result = [Range<Int>]()
        for i in chars.indices where !masked.contains(i) && chars[i].properties.isIdeographic {
            for end in (i + 1)..<min(chars.count, i + 6) {
                guard !masked.contains(end), chars[end].properties.isIdeographic else { break }
                result.append(i..<(end + 1))
            }
        }
        let words = chars.indices.split { !chars[$0].isASCII || !CharacterSet.alphanumerics.contains(chars[$0]) }
        for word in words where (2...18).contains(word.count) && masked.isDisjoint(with: word) {
            guard let first = word.first, word.contains(where: { CharacterSet.letters.contains(chars[$0]) }),
                  word.contains(where: { CharacterSet.uppercaseLetters.contains(chars[$0]) || CharacterSet.decimalDigits.contains(chars[$0]) }) else { continue }
            result.append(first..<(first + word.count))
        }
        return result
    }
}
