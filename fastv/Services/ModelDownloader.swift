import Foundation
import Combine

/// 引导和设置共享同一下载任务，避免重复下载或取消后旧进度覆盖新任务。
@MainActor
final class ModelDownloader: ObservableObject {
    static let shared = ModelDownloader()

    @Published private(set) var isDownloading = false
    @Published private(set) var downloadedBytes: Int64 = 0
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var downloadSpeed = ""
    private var transfer: Task<Void, Error>?
    private var currentID: UUID?
    private var lastSample: (time: TimeInterval, bytes: Int64) = (0, 0)

    var downloadProgress: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(downloadedBytes) / Double(totalBytes))
    }

    var downloadStatus: String {
        if downloadProgress == 1 { return NSLocalizedString("model.download.status.processing", comment: "") }
        return "\(Int(downloadProgress * 100))%  \(downloadSpeed)"
    }

    private init() {}

    func downloadModel(_ variant: SpeechModelVariant, replacing: Bool = false, preview: Bool = false) async throws {
        guard !isDownloading else { throw URLError(.resourceUnavailable) }
        if !preview && !replacing && SpeechModelLocator.isInstalled(variant) { return }
        let id = UUID()
        currentID = id
        totalBytes = variant.expectedByteSize
        downloadedBytes = 0
        downloadSpeed = ""
        lastSample = (ProcessInfo.processInfo.systemUptime, 0)
        isDownloading = true
        defer {
            currentID = nil
            transfer = nil
            isDownloading = false
        }

        // 体验引导复用真实 CDN、进度和校验流程，不更换用户正在使用的模型。
        let destination = preview
            ? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            : SpeechModelLocator.fileURL(for: variant)
        defer {
            if preview && FileManager.default.fileExists(atPath: destination.path) {
                do { try FileManager.default.removeItem(at: destination) }
                catch { print("[ModelDownloader] Preview cleanup failed: \((error as NSError).code)") }
            }
        }
        let task = Task {
            try await SpeechModelTransfer.install(variant, at: destination) { bytes in
                Task { @MainActor in self.record(bytes, id: id) }
            }
        }
        transfer = task
        do {
            try await task.value
        } catch {
            if task.isCancelled { throw CancellationError() }
            throw error
        }
        downloadedBytes = totalBytes
        if preview {
            // 临时副本已完成 SHA-256 校验，试用仍使用当前已安装的识别会话。
            if SpeechModelLocator.hasAnyModel() {
                _ = await SpeechTranscriptionModel.shared.preload()
            }
            return
        }
        invalidateCache()
        UserPreferences.shared.isModelDownloaded = true
    }

    private func record(_ bytes: Int64, id: UUID) {
        guard currentID == id, bytes > downloadedBytes else { return }
        downloadedBytes = min(bytes, totalBytes)
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastSample.time
        guard elapsed >= 0.75 else { return }
        let speed = Int64(Double(bytes - lastSample.bytes) / elapsed)
        downloadSpeed = ByteCountFormatter.string(fromByteCount: speed, countStyle: .file) + "/s"
        lastSample = (now, bytes)
    }

    func cancelDownload() {
        transfer?.cancel()
    }

    /// 删除指定变体的模型文件。用于装上加速版之后回收历史 fp32 占的约 894MB 磁盘。
    /// - Returns: 释放的字节数；文件不存在或删除失败返回 0。
    @discardableResult
    func removeModelFile(variant: SpeechModelVariant) -> Int64 {
        let fileURL = SpeechModelLocator.fileURL(for: variant)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return 0 }
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attributes?[.size] as? Int64) ?? 0
        do {
            try FileManager.default.removeItem(at: fileURL)
            invalidateCache()
            print("🧹 [ModelDownloader] 已删除 \(variant.rawValue) 模型，释放 \(size) 字节")
            return size
        } catch {
            print("⚠️ [ModelDownloader] 删除 \(variant.rawValue) 模型失败: \(error)")
            return 0
        }
    }

    // 缓存文件检查结果，避免重复检查
    private var cachedModelExists: Bool?
    private var lastCheckTime: Date?
    private let cacheTimeout: TimeInterval = 5.0 // 5秒缓存

    /// 检查模型文件是否存在（加速版或历史 fp32 任一即可）
    /// 使用缓存避免频繁的文件系统访问
    func checkModelFilesExist() -> Bool {
        // 如果缓存有效，直接返回
        if let cached = cachedModelExists,
           let lastCheck = lastCheckTime,
           Date().timeIntervalSince(lastCheck) < cacheTimeout {
            return cached
        }

        // 使用同步检查（文件系统操作通常很快，但为了安全可以改为异步）
        let exists = SpeechModelLocator.hasAnyModel()

        // 更新缓存
        cachedModelExists = exists
        lastCheckTime = Date()

        return exists
    }

    /// 异步检查模型文件是否存在（不阻塞UI）
    func checkModelFilesExistAsync() async -> Bool {
        // 如果缓存有效，直接返回
        if let cached = cachedModelExists,
           let lastCheck = lastCheckTime,
           Date().timeIntervalSince(lastCheck) < cacheTimeout {
            return cached
        }

        // 在后台线程检查文件
        let exists = await Task.detached(priority: .userInitiated) {
            SpeechModelLocator.hasAnyModel()
        }.value
        
        // 更新缓存（在主线程）
        await MainActor.run {
            cachedModelExists = exists
            lastCheckTime = Date()
        }
        
        return exists
    }
    
    /// 清除缓存，强制重新检查
    func invalidateCache() {
        cachedModelExists = nil
        lastCheckTime = nil
    }
}
