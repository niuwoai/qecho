import Darwin
import Foundation
import OSLog
import Security

/// 只替换输入法程序包。词库和偏好位于独立的 Application Support 目录。
nonisolated struct InputMethodPackage: Sendable {
    enum Failure: Error {
        case invalidBundle, invalidSignature, targetChanged, rollbackFailed
    }

    private static let log = Logger(subsystem: "com.17push.musetype", category: "ime.install")
    private let staged: URL
    private let target: URL
    private let previousBuild: Int?

    private static func build(at url: URL) throws -> Int {
        let attributes = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard attributes.isDirectory == true, attributes.isSymbolicLink == false else { throw Failure.invalidBundle }
        // Bundle(url:) 会缓存旧版 Info.plist，升级后须从磁盘直接读取。
        let data = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard plist?["CFBundleIdentifier"] as? String == InputMethodBridgeContract.inputMethodBundleID,
              plist?["TISInputSourceID"] as? String == InputMethodBridgeContract.inputSourceID,
              let value = plist?["CFBundleVersion"] as? String,
              let number = Int(value), number > 0 else { throw Failure.invalidBundle }
        return number
    }

    static func verifySignature(at url: URL) throws {
        let identifier = InputMethodBridgeContract.inputMethodBundleID
        let rule = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"ZH2S7D6PL6\""
        var requirement: SecRequirement?
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw Failure.invalidSignature
        }
    }

    /// 在目标卷预备副本。自动更新不能替用户首次安装，也不能覆盖同版或更新的版本。
    static func prepare(source: URL, target: URL, automatic: Bool,
                        verify: (URL) throws -> Void = verifySignature) throws -> Self? {
        let files = FileManager.default
        let exists = files.fileExists(atPath: target.path)
        if automatic && !exists { return nil }
        let previous = exists ? try build(at: target) : nil
        let next = try build(at: source)
        if automatic, let previous, previous >= next { return nil }

        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let directory = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: target, create: true)
        let staged = directory.appendingPathComponent(target.lastPathComponent, isDirectory: true)
        do {
            try files.copyItem(at: source, to: staged)
            try verify(staged)
            guard try build(at: staged) == next else { throw Failure.invalidBundle }
            return Self(staged: staged, target: target, previousBuild: previous)
        } catch {
            removeTemporaryDirectory(directory)
            throw error
        }
    }

    /// 在主线程捕获当前输入源后同步交换目录与注册，失败时原子换回旧包。
    @MainActor
    func install(register: () throws -> Void) throws {
        var keepBackup = false
        defer {
            if !keepBackup { Self.removeTemporaryDirectory(staged.deletingLastPathComponent()) }
        }
        if let previousBuild, try Self.build(at: target) != previousBuild { throw Failure.targetChanged }
        let flags = UInt32(previousBuild == nil ? RENAME_EXCL : RENAME_SWAP)
        try rename(staged, target, flags)
        do {
            try register()
        } catch {
            do {
                try rename(target, staged, flags)
            } catch {
                keepBackup = true
                throw Failure.rollbackFailed
            }
            throw error
        }
    }

    private func rename(_ from: URL, _ to: URL, _ flags: UInt32) throws {
        guard renamex_np(from.path, to.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func removeTemporaryDirectory(_ directory: URL) {
        do { try FileManager.default.removeItem(at: directory) }
        catch { log.error("Could not remove IME staging directory") }
    }
}
