import AppKit
import AVFoundation
import SwiftUI

struct OnboardingView: View {
    static let version = 2
    private static let previewGuide = CommandLine.arguments.contains("--preview-input-guide")
    static let previewRequested = previewGuide || CommandLine.arguments.contains("--preview-onboarding")
    var endPreview: (() -> Void)? = nil
    @State private var requestingMicrophone = false
    @ObservedObject private var downloader = ModelDownloader.shared
    @ObservedObject private var workflow = InputExperiencePreferences.shared
    @State private var shareUsage = true
    @State private var phase: WelcomePhase = .checking
    @State private var correctionEnabled = InitialCorrectionChoice().trigger == .always
    @State private var structured = InitialCorrectionChoice().structured
    @ObservedObject private var installer = InputMethodInstaller.shared
    @ObservedObject private var imeSettings = InputMethodSettingsStore.shared
    @State private var useInputMethod = false
    @State private var selected = false
    @State private var trusted = false
    @State private var shortcutError: String?
    @State private var repair: SpeechModelVariant?
    @State private var requestedAccess = false
    @State private var followingDownload = false

    var body: some View {
        VoiceWelcomePanel(
            phase: displayedPhase,
            size: downloader.isDownloading ? downloader.totalBytes : (repair ?? .preferred).expectedByteSize,
            received: downloader.downloadedBytes,
            speed: downloader.downloadSpeed,
            showCorrection: endPreview != nil || workflow.needsInitialCorrectionChoice,
            inputMethodOnly: selected && !(trusted && globalAvailable),
            recognizesJapanese: UserPreferences.shared.voiceInputLanguage == TranscriptLanguage.ja.rawValue,
            selected: selected, trusted: trusted, installing: installer.isInstalling,
            install: installAction, canEnableGlobal: trusted && endPreview == nil,
            setupError: shortcutError ?? installer.lastError,
            postpone: { finish(confirm: false) },
            correctionEnabled: $correctionEnabled, structured: $structured,
            showUsage: endPreview != nil || InstallationStats.shared.choice == nil,
            shareUsage: $shareUsage,
            primary: performAction,
            secondary: performSecondary
        )
        .task {
            guard phase == .checking else { return }
            if endPreview != nil && !Self.previewGuide {
                phase = .download
            } else if downloader.isDownloading {
                followingDownload = true
            } else {
                await verifyInstalledModel()
            }
        }
        .onChange(of: downloader.isDownloading) { _, downloading in
            guard endPreview == nil || followingDownload else { return }
            if downloading && phase != .transferring { followingDownload = true }
            if !downloading && followingDownload {
                followingDownload = false
                Task { await verifyInstalledModel() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard phase.monitorsPermissions else { return }
            installer.refresh()
            imeSettings.reload()
            refreshPermissions()
        }
        .onChange(of: installer.state) { _, _ in
            if phase.monitorsPermissions { refreshPermissions() }
        }
        .task(id: phase) {
            guard phase.monitorsPermissions else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard phase.monitorsPermissions else { return }
                refreshPermissions()
            }
        }
    }

    private var installAction: (() -> Void)? {
        guard endPreview == nil, installer.state == .notInstalled || installer.state == .installedDisabled else {
            return nil
        }
        return { installer.installAndEnable() }
    }

    private var globalAvailable: Bool {
        VoiceHotkeyActivationPolicy.shouldTriggerNewPress(
            globalHotkeyEnabled: imeSettings.settings.enablesGlobalVoiceHotkey,
            isQechoInputSourceSelected: false, isIMEInstalledAndEnabled: installer.state == .enabled
        )
    }

    private var displayedPhase: WelcomePhase {
        guard downloader.isDownloading else { return phase }
        return downloader.downloadProgress >= 1 ? .checking : .transferring
    }

    private func performAction() {
        switch phase {
        case .download, .failed:
            guard !downloader.isDownloading else { return }
            phase = .transferring
            Task { await download() }
        case .microphone:
            guard !requestingMicrophone else { return }
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else {
                refreshPermissions()
                return
            }
            requestingMicrophone = true
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                requestingMicrophone = false
                refreshPermissions()
            }
        case .microphoneSettings:
            openSettings("Microphone")
        case .accessibility:
            if !requestedAccess {
                requestedAccess = true
                TextInsertionService.requestAccessibilityPermission()
            }
            AccessibilityTrustWatcher.openSystemSettings()
        case .inputMethod:
            if trusted && endPreview == nil {
                imeSettings.setGlobalVoiceHotkeyEnabled(true)
                imeSettings.reload()
                shortcutError = globalAvailable ? nil : NSLocalizedString("guide.globalFailed", comment: "")
            } else {
                useInputMethod = false
            }
            refreshPermissions()
        case .ready:
            guard !installer.isInstalling else { return }
            installer.refresh()
            refreshPermissions()
            guard phase == .ready else { return }
            guard endPreview != nil || SpeechModelLocator.hasAnyModel() else { phase = .download; return }
            finish(confirm: true)
        case .checking, .transferring:
            break
        }
    }

    private func performSecondary() {
        switch displayedPhase {
        case .transferring: downloader.cancelDownload()
        case .accessibility:
            useInputMethod = true
            refreshPermissions()
        case .download, .failed, .microphone, .microphoneSettings: finish(confirm: false)
        default: break
        }
    }

    private func download() async {
        do {
            if endPreview != nil {
                try await downloader.downloadModel(.preferred, preview: true)
                refreshPermissions()
            } else {
                try await downloader.downloadModel(repair ?? .preferred, replacing: repair != nil)
                await verifyInstalledModel()
            }
        } catch is CancellationError {
            phase = .download
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func verifyInstalledModel() async {
        guard let variant = SpeechModelLocator.resolvedVariant() else { phase = .download; return }
        phase = .checking
        async let tokens: Void = SpeechTranscriber.preloadTokens()
        let loaded = await SpeechTranscriptionModel.shared.preload()
        await tokens
        if endPreview == nil { UserPreferences.shared.isModelDownloaded = loaded }
        guard loaded else {
            repair = variant
            phase = .failed(NSLocalizedString("experience.model.failed", comment: ""))
            return
        }
        repair = nil
        refreshPermissions()
    }

    private func refreshPermissions() {
        let hasTrust = AccessibilityTrustWatcher.isTrusted
        if hasTrust != trusted {
            trusted = hasTrust
            if trusted { AccessibilityTrustWatcher.shared.checkNow() }
            else { AccessibilityTrustWatcher.shared.startIfNeeded() }
        }
        let current = InputMethodBridgeService.shared.isQechoInputSourceSelected
        if current != selected { installer.refresh() }
        let isSelected = current && installer.state == .enabled
        if selected != isSelected { selected = isSelected }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let next = WelcomePhase.afterVerification(
            microphoneGranted: mic == .authorized, canRequestMicrophone: mic == .notDetermined,
            accessibilityGranted: trusted, useInputMethod: useInputMethod,
            inputSelected: selected, globalAvailable: globalAvailable
        )
        if next != phase { phase = next }
    }

    private func openSettings(_ name: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(name)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func finish(confirm: Bool) {
        if let endPreview { endPreview(); return }
        if confirm {
            if InstallationStats.shared.choice == nil && !Self.previewRequested {
                InstallationStats.shared.set(shareUsage)
            }
            workflow.confirmInitialCorrection(InitialCorrectionChoice(
                trigger: correctionEnabled ? .always : .off, structured: correctionEnabled && structured
            ))
        }
        UserDefaults.standard.set(Self.version, forKey: "inputExperienceOnboardingVersion")
        UserPreferences.shared.markOnboardingCompleted()
        StatusBarManager.shared.refreshReadiness()
    }
}

#Preview {
    OnboardingView()
}
