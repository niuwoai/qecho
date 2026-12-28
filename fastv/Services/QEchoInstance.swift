import AppKit
import SwiftUI
import Darwin
import os

/// Launch Services may start two processes for the old and new file identities
/// during a Sparkle swap. Hold the same per-user inode across application versions.
nonisolated final class QEchoInstance {
    private let descriptor: Int32

    init?(at url: URL) throws {
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            close(fd)
            if error == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        descriptor = fd
    }

    // Never unlink the lock file. A concurrently opening process must see the same inode.
    deinit { close(descriptor) }

    @MainActor static func launch() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QEcho", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let instance = try QEchoInstance(at: folder.appendingPathComponent("main.lock")) else {
                notifyRunningApp()
                return
            }
            withExtendedLifetime(instance) {
                SpeechModelPreloadManager.shared.startPreloadIfNeeded()
                fastvApp.main()
            }
        } catch {
            Logger(subsystem: "com.17push.musetype", category: "launch")
                .error("Single instance lock unavailable, error \((error as NSError).code, privacy: .public)")
            // A storage failure must not leave the user without a working input method.
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: InputMethodBridgeContract.mainAppBundleID)
            guard !apps.contains(where: { $0.processIdentifier < getpid() && !$0.isTerminated }) else {
                notifyRunningApp()
                return
            }
            fastvApp.main()
        }
    }

    @MainActor private static func notifyRunningApp() {
        guard !BackgroundLaunchController.shared.isBackgroundLaunch else { return }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(InputMethodBridgeContract.openSettingsDistributedNotification),
            object: nil, userInfo: nil, deliverImmediately: true
        )
    }
}
