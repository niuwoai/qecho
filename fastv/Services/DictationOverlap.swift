import Foundation

/// 按收到的音频时长推进，不受主线程调度抖动或蓝牙缓冲区长度影响。
nonisolated struct DictationWindowTrigger {
    enum Reason: Sendable { case pause, continuous, release }
    private static let preferQuietAfter = 7.8
    private static let limit = 8.8
    private var elapsed: TimeInterval = 0

    mutating func observe(seconds: TimeInterval, quiet: Bool, pause: Bool) -> Reason? {
        if seconds.isFinite, seconds > 0 { elapsed += seconds }
        guard pause || elapsed >= Self.limit || (quiet && elapsed >= Self.preferQuietAfter) else { return nil }
        elapsed = 0
        return pause && quiet ? .pause : .continuous
    }
}

nonisolated struct DictationPiece: Sendable, Equatable {
    let frame: Int
    let text: String

    /// 日语模型有时逐词输出 SentencePiece 空格。保留英语词间距、全角空格和换行。
    static func japaneseText(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"(?<=[\p{Hiragana}\p{Katakana}\p{Han}ー々、。]) +(?=[\p{Hiragana}\p{Katakana}\p{Han}ー々、。])"#,
            with: "", options: .regularExpression
        ).replacingOccurrences(of: #"ござ[、。](?=いま[すしせ])"#, with: "ござ", options: .regularExpression)
    }

    static func render(_ pieces: [Self], trim: Bool = true) -> String {
        let text = pieces.map(\.text).joined().replacingOccurrences(of: "▁", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
        return trim ? text.trimmingCharacters(in: .whitespaces) : text
    }
}

/// 每个连续窗口暂存最后约 2.4 秒。两个窗口的起点相差整数个 LFR 步长，
/// 因而同一声音的 CTC 峰值可直接比较。模型的前置控制帧也会同步平移。
nonisolated struct DictationOverlap {
    static let steps = 40
    private static let margin = 8
    private static let drift = 2
    private(set) var pcm = Data()
    private(set) var deferred = [DictationPiece]()
    private(set) var lastJoinPrefix: String?
    private(set) var joins = 0
    private(set) var unanchored = 0
    private var preferredFrame = steps / 2

    mutating func accept(_ pieces: [DictationPiece], input: Data, stepBytes: Int,
                         continuous: Bool) -> [DictationPiece] {
        lastJoinPrefix = nil
        let resolved = pcm.isEmpty ? pieces : join(pieces)
        let start = input.count / stepBytes - Self.steps
        guard continuous, start > Self.steps else {
            pcm.removeAll()
            deferred.removeAll()
            return resolved
        }
        pcm = Data(input.dropFirst(start * stepBytes))
        preferredFrame = Self.quietFrame(pcm, stepBytes: stepBytes)
        deferred = resolved.filter { $0.frame >= start }.map {
            DictationPiece(frame: $0.frame - start, text: $0.text)
        }
        return resolved.filter { $0.frame < start }
    }

    /// 只在两次识别相互覆盖的中央区域选取同时同字的锚点。
    /// 锚点左侧取前窗，右侧取后窗。相同词在不同时间出现必须全部保留。
    private mutating func join(_ next: [DictationPiece]) -> [DictationPiece] {
        joins += 1
        if next.isEmpty || deferred.isEmpty {
            unanchored += 1
            lastJoinPrefix = DictationPiece.render(deferred)
            return deferred + next
        }
        let range = Self.margin..<(Self.steps - Self.margin)
        var best: (left: Int, right: Int, cost: Int)?
        for (i, left) in deferred.enumerated() where range.contains(left.frame) {
            for (j, right) in next.enumerated() {
                if right.frame > left.frame + Self.drift { break }
                let drift = abs(left.frame - right.frame)
                guard drift <= Self.drift, left.text == right.text,
                      left.text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
                // 优先选两边连相邻词也一致的位置，避免一句中的多个同音叠词错配。
                let context = Self.agreement(deferred, i, next, j)
                let cost = drift * Self.margin + abs(left.frame - preferredFrame) - context * Self.margin
                if cost < (best?.cost ?? Int.max) { best = (i, j, cost) }
            }
        }
        if let best {
            let prefix = Array(deferred[...best.left])
            lastJoinPrefix = DictationPiece.render(prefix)
            return prefix + next.dropFirst(best.right + 1)
        }
        // 换气、标点、数字规范化等可能没有公共字，选两窗共同的最大空白。
        // 旧窗右边缘和新窗左边缘均不作为孤立的断词依据。
        unanchored += 1
        let peaks = (deferred + next.prefix { $0.frame < Self.steps }).map(\.frame)
        let boundary = range.max { a, b in
            score(a, peaks) < score(b, peaks)
        } ?? preferredFrame
        let prefix = deferred.filter { $0.frame < boundary }
        lastJoinPrefix = DictationPiece.render(prefix)
        return prefix + next.filter { $0.frame >= boundary }
    }

    private static func agreement(_ left: [DictationPiece], _ i: Int,
                                  _ right: [DictationPiece], _ j: Int) -> Int {
        var count = 0
        for offset in [-2, -1, 1, 2] {
            guard left.indices.contains(i + offset), right.indices.contains(j + offset) else { continue }
            let first = left[i + offset], second = right[j + offset]
            if first.text == second.text && abs(first.frame - second.frame) <= drift { count += 1 }
        }
        return count
    }

    private func score(_ frame: Int, _ peaks: [Int]) -> Int {
        let distance = peaks.map { abs(2 * ($0 - frame) + 1) }.min() ?? 0
        return min(distance, Self.margin) * Self.steps - abs(frame - preferredFrame)
    }

    private static func quietFrame(_ audio: Data, stepBytes: Int) -> Int {
        // 在交叠区中间寻找低能量的 120 ms，避开首尾上下文不足的区域。
        audio.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var best = steps / 2
            var minimum = Double.infinity
            for step in margin..<(steps - margin) {
                var energy = 0.0
                for offset in stride(from: (step - 1) * stepBytes, to: (step + 1) * stepBytes, by: 2) {
                    let value = Double(bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))
                    energy += value * value
                }
                if energy < minimum {
                    minimum = energy
                    best = step
                }
            }
            return best
        }
    }
}
