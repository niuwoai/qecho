import CryptoKit
import Foundation
import os

/// 不占用主线程。只在临时文件通过校验后替换目标，取消或断网不影响原模型。
nonisolated enum SpeechModelTransfer {
    enum Failure: LocalizedError {
        case invalidFile, http(Int)
        var errorDescription: String? {
            switch self {
            case .invalidFile: return NSLocalizedString("welcome.invalidFile", comment: "")
            case let .http(status):
                return String(format: NSLocalizedString("model.download.error.http", comment: ""), status)
            }
        }
    }

    static func install(_ variant: SpeechModelVariant, at destination: URL,
                        progress: @escaping @Sendable (Int64) -> Void) async throws {
        let url = URL(string: variant.officialDownloadURL)!
        let delegate = ModelProgressObserver(report: progress)
        let temporary = try await delegate.download(url)
        let files = FileManager.default
        defer { if files.fileExists(atPath: temporary.path) { try? files.removeItem(at: temporary) } }
        try Task.checkCancellation()
        try verify(temporary, variant: variant)
        try Task.checkCancellation()
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try files.moveItem(at: temporary, to: destination)
        }
    }

    static func verify(_ url: URL, variant: SpeechModelVariant) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard try handle.seekToEnd() == variant.expectedByteSize else { throw Failure.invalidFile }
        try handle.seek(toOffset: 0)
        var digest = SHA256()
        while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            digest.update(data: block)
        }
        let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == variant.sha256 else { throw Failure.invalidFile }
    }
}

nonisolated private final class ModelProgressObserver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let report: @Sendable (Int64) -> Void
    // 同一下载任务的回调串行执行。限制主线程更新频率。
    private var lastUpdate: TimeInterval = -.infinity

    init(report: @escaping @Sendable (Int64) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastUpdate >= 0.1 || totalBytesWritten == totalBytesExpectedToWrite else { return }
        lastUpdate = now
        report(totalBytesWritten)
    }

    private var continuation: CheckedContinuation<URL, Error>?

    func download(_ url: URL) async throws -> URL {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        // 先登记 continuation 再允许取消，避免用户刚点击就取消时丢失完成回调。
        let active = OSAllocatedUnfairLock<URLSessionDownloadTask?>(initialState: nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                active.withLock { task in
                    let download = session.downloadTask(with: url)
                    task = download
                    if Task.isCancelled { download.cancel() } else { download.resume() }
                }
            }
        } onCancel: {
            active.withLock { $0?.cancel() }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        defer { continuation = nil }
        do {
            guard let http = downloadTask.response as? HTTPURLResponse else {
                throw SpeechModelTransfer.Failure.invalidFile
            }
            guard http.statusCode == 200 else { throw SpeechModelTransfer.Failure.http(http.statusCode) }
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: location, to: temporary)
            continuation?.resume(returning: temporary)
        } catch {
            continuation?.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuation?.resume(throwing: error ?? URLError(.badServerResponse))
        continuation = nil
    }
}
