//
//  InputMethodInstaller.swift
//  fastv
//
//  把随主 App 分发的 QechoIME.app 安装到 ~/Library/Input Methods，
//  并通过 TIS 注册、启用输入源。选中输入源仍由用户在系统输入法菜单完成。
//

import AppKit
import Carbon
import Combine
import OSLog

@MainActor
final class InputMethodInstaller: ObservableObject {
    enum InstallState: Equatable {
        /// 构建产物里没有嵌入 QechoIME.app（打包问题）
        case embeddedMissing
        case notInstalled
        case installedDisabled
        case enabled
    }

    static let shared = InputMethodInstaller()
    private static let log = Logger(subsystem: "com.17push.musetype", category: "ime.install")

    @Published private(set) var state: InstallState = .notInstalled
    @Published private(set) var lastError: String?
    @Published private(set) var isInstalling = false

    private init() {
        refresh()
    }

    var embeddedIMEURL: URL? {
        Bundle.main.url(forResource: "QechoIME", withExtension: "app")
    }

    var installedIMEURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Input Methods/QechoIME.app", isDirectory: true)
    }

    func refresh() {
        guard embeddedIMEURL != nil else {
            state = .embeddedMissing
            return
        }
        guard FileManager.default.fileExists(atPath: installedIMEURL.path) else {
            state = .notInstalled
            return
        }
        if activation != .disabled {
            state = .enabled
        } else {
            state = .installedDisabled
        }
    }

    enum Activation: Equatable {
        case disabled, enabled, selected

        func desired(automatic: Bool) -> Self {
            automatic || self == .selected ? self : .enabled
        }
    }

    func updateIfInstalled() {
        install(automatic: true)
    }

    func installAndEnable() {
        install(automatic: false)
    }

    private func install(automatic: Bool) {
        guard !isInstalling else { return }
        guard let source = embeddedIMEURL else {
            state = .embeddedMissing
            return
        }
        let target = installedIMEURL
        isInstalling = true
        lastError = nil
        Task {
            defer {
                isInstalling = false
                refresh()
            }
            do {
                let prepared = try await Task.detached(priority: .utility) {
                    try InputMethodPackage.prepare(source: source, target: target, automatic: automatic)
                }.value
                guard let prepared else { return }
                if automatic { try await waitForTypingPause() }
                try apply(prepared, automatic: automatic)
                if !automatic {
                    refresh()
                    InstallationStats.shared.record(InstallationStats.componentEvents(state))
                }
            } catch {
                lastError = NSLocalizedString("ime.update.failed", comment: "")
                Self.log.error("IME installation failed, code \((error as NSError).code, privacy: .public)")
            }
        }
    }

    // 选中输入法也会静默拉起主程序。等待键盘输入暂停后再替换正在使用的进程。
    private func waitForTypingPause() async throws {
        let quietSeconds: TimeInterval = 2
        while activation == .selected,
              CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < quietSeconds {
            try await Task.sleep(for: .seconds(1))
        }
    }

    private func apply(_ package: InputMethodPackage, automatic: Bool) throws {
        let previous = activation
        let running = NSRunningApplication
            .runningApplications(withBundleIdentifier: InputMethodBridgeContract.inputMethodBundleID)
            .filter { $0.bundleURL?.standardizedFileURL.path == installedIMEURL.standardizedFileURL.path }
        var attemptedRegistration = false
        do {
            try package.install {
                attemptedRegistration = true
                try register(previous.desired(automatic: automatic))
            }
        } catch {
            if attemptedRegistration, FileManager.default.fileExists(atPath: installedIMEURL.path) {
                do { try register(previous) }
                catch { Self.log.error("Restoring IME registration failed") }
            }
            throw error
        }
        // 只结束交换之前的进程，避免误关 macOS 刚刚拉起的新版。
        for app in running where !app.isTerminated {
            if !app.terminate() { Self.log.notice("IME will reload at its next launch") }
        }
    }

    private var activation: Activation {
        guard let source = findInputSource(), flag(kTISPropertyInputSourceIsEnabled, on: source) else {
            return .disabled
        }
        return flag(kTISPropertyInputSourceIsSelected, on: source) ? .selected : .enabled
    }

    private func register(_ desired: Activation) throws {
        let status = TISRegisterInputSource(installedIMEURL as CFURL)
        guard status == noErr else { throw installError("TISRegisterInputSource", status) }
        guard let source = findInputSource() else { throw installError("TISCreateInputSourceList", -1) }
        let shouldEnable = desired != .disabled
        if shouldEnable != flag(kTISPropertyInputSourceIsEnabled, on: source) {
            let change = shouldEnable ? TISEnableInputSource(source) : TISDisableInputSource(source)
            guard change == noErr else { throw installError("TIS input source state", change) }
        }
        if desired == .selected, !flag(kTISPropertyInputSourceIsSelected, on: source) {
            let selection = TISSelectInputSource(source)
            guard selection == noErr else { throw installError("TISSelectInputSource", selection) }
        }
    }

    private func findInputSource() -> TISInputSource? {
        let properties = [
            kTISPropertyInputSourceID as String: InputMethodBridgeContract.inputSourceID
        ] as CFDictionary
        // includeAllInstalled = true：未启用的输入源也要能找到
        guard let unmanagedList = TISCreateInputSourceList(properties, true) else {
            return nil
        }
        let list = unmanagedList.takeRetainedValue() as NSArray
        guard list.count > 0 else { return nil }
        return (list[0] as! TISInputSource)
    }

    private func flag(_ key: CFString, on source: TISInputSource) -> Bool {
        guard let pointer = TISGetInputSourceProperty(source, key) else {
            return false
        }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue())
    }

    private func installError(_ api: String, _ status: OSStatus) -> NSError {
        NSError(
            domain: "InputMethodInstaller",
            code: Int(status),
            userInfo: [NSLocalizedDescriptionKey: "\(api) failed (status \(status))"]
        )
    }
}
