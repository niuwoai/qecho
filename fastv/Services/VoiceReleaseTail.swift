import Foundation

/// The input tap may deliver 100 ms even when asked for 22 ms. Count audio
/// duration and elapsed time separately so queued callbacks cannot end capture.
nonisolated struct VoiceReleaseTail {
    private static let maxBlock: TimeInterval = 0.11
    static let defaultLimit: TimeInterval = 0.3
    private static let roundingTolerance: TimeInterval = 0.000_001
    private static let maximumLevel: Float = 0.01
    private static let jitterFraction = 0.15
    private var lastBlock: Double?
    private var blockSize: TimeInterval?
    private var deadline: Double?
    private var remaining: TimeInterval = 0
    private var threshold: Float = 0

    mutating func begin(wait: TimeInterval, threshold: Float, at now: Double) {
        // Preserve a longer guard chosen for a slow input device.
        guard abs(wait - Self.defaultLimit) <= Self.roundingTolerance,
              threshold.isFinite, threshold > 0, let blockSize,
              let lastBlock, now >= lastBlock, now - lastBlock <= blockSize else { return }
        self.threshold = min(threshold, Self.maximumLevel)
        remaining = wait
        deadline = now + wait
    }

    /// Keep every expected block, including quiet context used by SenseVoice.
    /// Only skip the gap between the last complete block and the timer.
    mutating func observe(level: Float, seconds: TimeInterval, at now: Double) -> Bool {
        let previous = lastBlock
        lastBlock = now
        guard seconds.isFinite, seconds > 0, seconds <= Self.maxBlock,
              level.isFinite, level >= 0 else {
            blockSize = nil
            deadline = nil
            return false
        }
        guard let deadline else {
            blockSize = seconds
            return false
        }
        let jitter = seconds * Self.jitterFraction
        guard let previous, now < deadline, seconds == blockSize, level < threshold,
              abs(now - previous - seconds) <= jitter else {
            self.deadline = nil
            return false
        }
        remaining -= seconds
        return remaining <= Self.roundingTolerance && deadline - now < seconds - jitter
    }
}
