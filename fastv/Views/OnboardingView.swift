//
//  OnboardingView.swift
//  fastv
//
//  Created by rocky on 2025/11/19.
//

import SwiftUI
import AppKit
import AVFoundation

struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("inputExperienceOnboardingStep") private var currentStep = 0
    @AppStorage("inputExperienceWantsVoice") private var wantsVoice = false
    @ObservedObject private var preferences = UserPreferences.shared
    @ObservedObject private var downloader = ModelDownloader.shared
    @ObservedObject private var workflow = InputExperiencePreferences.shared
    @State private var correction = InitialCorrectionChoice()
    private let correctionStep = 3
    @State private var testText = ""
    private let steps = ["experience.onboarding.input", "experience.onboarding.appearance",
                         "experience.onboarding.voice", "experience.onboarding.ai", "experience.onboarding.finish"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("experience.onboarding.title").font(.title2.bold())
                        ForEach(steps.indices, id: \.self) { index in
                            HStack {
                                Image(systemName: index < currentStep ? "checkmark.circle.fill" : "\(index + 1).circle")
                                Text(NSLocalizedString(steps[index], comment: ""))
                            }
                            .foregroundStyle(index == currentStep ? Color.accentColor : .secondary)
                            .font(.callout)
                        }
                        Spacer()
                    }.padding(24).frame(width: 200)
                    Divider()
                    Form {
                        switch currentStep {
                        case 0:
                            InputChoiceSection()
                        case 1:
                            CandidateAppearanceView(compact: true)
                        case 2:
                            Section {
                                Toggle("experience.onboarding.enableVoice", isOn: $wantsVoice)
                                Text("experience.onboarding.voiceHint").foregroundStyle(.secondary)
                                if wantsVoice {
                                    SpeechModelSettingsView()
                                    Button("experience.onboarding.microphone") {
                                        AVCaptureDevice.requestAccess(for: .audio) { _ in }
                                    }
                                }
                            }
                        case correctionStep:
                            if workflow.needsInitialCorrectionChoice {
                                initialCorrectionSection
                            } else {
                                AITriggerSection()
                            }
                            AudioRetentionSection()
                        default:
                            InputMethodSettingsSection()
                            Section("experience.onboarding.try") {
                                TextField("experience.onboarding.tryPlaceholder", text: $testText, axis: .vertical)
                                Text("experience.onboarding.tryHint").font(.caption).foregroundStyle(.secondary)
                                Text(preferences.isModelDownloaded ? "experience.onboarding.voiceReady" : "experience.onboarding.voiceLater")
                            }
                        }
                    }.formStyle(.grouped)
                }
                Divider()
                HStack {
                    if currentStep > 0 {
                        Button("onboarding.previous") { currentStep -= 1 }
                    }
                    Spacer()
                    if downloader.isDownloading {
                        ProgressView(value: downloader.downloadProgress).frame(width: 100)
                        Text("experience.onboarding.downloading").font(.caption)
                    }
                    Button(advanceTitle) {
                        if currentStep == correctionStep {
                            workflow.confirmInitialCorrection(correction)
                        }
                        if currentStep == steps.count - 1 {
                            preferences.markOnboardingCompleted()
                            UserDefaults.standard.set(1, forKey: "inputExperienceOnboardingVersion")
                            currentStep = 0
                            dismiss()
                        } else { currentStep += 1 }
                    }.buttonStyle(.borderedProminent)
                }.padding(20)
            }
            .frame(minWidth: 800, idealWidth: 960, minHeight: 640, idealHeight: 720)
            .onAppear {
                let lastStep = workflow.needsInitialCorrectionChoice ? correctionStep : steps.count - 1
                currentStep = min(max(currentStep, 0), lastStep)
            }
        }
    }

    private var advanceTitle: LocalizedStringKey {
        if currentStep == correctionStep && workflow.needsInitialCorrectionChoice {
            return correction.trigger == .off ? "qecho.setup.local" : "qecho.setup.confirm"
        }
        return currentStep == steps.count - 1 ? "onboarding.complete" : "onboarding.next"
    }

    private var initialCorrectionSection: some View {
        Section("qecho.setup.title") {
            Text("qecho.setup.summary").fixedSize(horizontal: false, vertical: true)
            Picker("experience.ai.trigger", selection: $correction.trigger) {
                ForEach(VoiceAITrigger.allCases) { trigger in
                    Text(NSLocalizedString(trigger.titleKey, comment: "")).tag(trigger)
                }
            }.pickerStyle(.segmented)
            if correction.trigger != .off {
                Toggle("qecho.structured", isOn: $correction.structured)
            }
            Text("qecho.correction.privacy").fixedSize(horizontal: false, vertical: true)
            Text("qecho.setup.choice").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 步骤1: 选择语言
struct LanguageSelectionStep: View {
    @ObservedObject private var preferences = UserPreferences.shared
    
    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "globe")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
            
            Text("onboarding.select.language.title")
                .font(.title)
                .fontWeight(.bold)
            
            Text("onboarding.select.language.description")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            
            // 使用网格布局，一行排2个语言
            let languages = TranscriptLanguage.allCases.filter { $0 != .nospeech }
            let columns = [
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12)
            ]
            
            LazyVGrid(columns: columns, spacing: 12) {
                // 显示识别语言选项（排除 nospeech）
                ForEach(languages, id: \.self) { language in
                    Button(action: {
                        preferences.voiceInputLanguage = language.rawValue
                    }) {
                        HStack {
                            Text(language.displayName)
                                .font(.body)
                            Spacer()
                            if preferences.voiceInputLanguage == language.rawValue {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .padding()
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(preferences.voiceInputLanguage == language.rawValue ? 
                                      Color.accentColor.opacity(0.1) : Color.gray.opacity(0.1))
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 40)
        }
        .padding(40)
    }
}

// MARK: - 步骤2: 设置快捷键
struct ShortcutSetupStep: View {
    @ObservedObject private var preferences = UserPreferences.shared
    @State private var isCapturing = false
    
    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "keyboard")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
            
            Text("onboarding.set.shortcut.title")
                .font(.title)
                .fontWeight(.bold)
            
            Text("onboarding.set.shortcut.description")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            
            VStack(spacing: 8) {
                Text("current.shortcut")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                
                HStack(spacing: 4) {
                    if preferences.voiceInputShortcutModifiers.contains(.control) {
                        Text("⌃")
                            .font(.system(size: 14, weight: .medium))
                    }
                    if preferences.voiceInputShortcutModifiers.contains(.option) {
                        Text("⌥")
                            .font(.system(size: 14, weight: .medium))
                    }
                    if preferences.voiceInputShortcutModifiers.contains(.shift) {
                        Text("⇧")
                            .font(.system(size: 14, weight: .medium))
                    }
                    if preferences.voiceInputShortcutModifiers.contains(.command) {
                        Text("⌘")
                            .font(.system(size: 14, weight: .medium))
                    }
                    
                    Text(keyCodeToString(preferences.voiceInputShortcutKeyCode))
                        .font(.system(size: 14, weight: .medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.gray.opacity(0.1))
                }
            }
            
            Button(action: {
                isCapturing = true
            }) {
                Text(isCapturing ? NSLocalizedString("press.to.capture.shortcut", comment: "") : NSLocalizedString("set.shortcut", comment: ""))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(40)
        .sheet(isPresented: $isCapturing) {
            ShortcutCaptureSheetView(
                keyCode: Binding(
                    get: { preferences.voiceInputShortcutKeyCode },
                    set: { preferences.voiceInputShortcutKeyCode = $0 }
                ),
                modifiers: Binding(
                    get: { preferences.voiceInputShortcutModifiers },
                    set: { preferences.voiceInputShortcutModifiers = $0 }
                ),
                onDismiss: {
                    isCapturing = false
                }
            )
        }
    }
    
    private func keyCodeToString(_ keyCode: UInt16) -> String {
        switch keyCode {
        case 0xFFFF: return NSLocalizedString("key.left.control", comment: "")
        case 0x3F: return NSLocalizedString("key.fn", comment: "")
        default: return "\(NSLocalizedString("key", comment: ""))\(keyCode)"
        }
    }
}

// MARK: - 步骤3: 下载模型
struct ModelDownloadStep: View {
    @Binding var isDownloading: Bool
    @Binding var downloadProgress: Double
    @Binding var downloadStatus: String
    @Binding var downloadError: Error?
    
    @ObservedObject private var preferences = UserPreferences.shared
    @ObservedObject private var downloader = ModelDownloader.shared
    @State private var isEditingURL = false
    @State private var editedURL: String = ""
    
    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
            
            Text("onboarding.download.model.title")
                .font(.title)
                .fontWeight(.bold)
            
            Text("onboarding.download.model.description")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            
            // 显示模型大小提示
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text(
                    String(
                        format: NSLocalizedString("onboarding.model.size.warning", comment: ""),
                        "\(SpeechModelLocator.variant(forDownloadURL: preferences.modelDownloadURL).approximateMegabytes)"
                    )
                )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.orange.opacity(0.1))
            }
            
            // 显示其他文件说明
            Text("onboarding.model.other.files")
                .font(.caption)
                .foregroundStyle(.tertiary)
            
            // 下载地址显示和编辑
            VStack(spacing: 12) {
                if isEditingURL {
                    VStack(spacing: 12) {
                        TextField(NSLocalizedString("model.download.url.placeholder", comment: ""), text: $editedURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 13))
                        
                        HStack(spacing: 12) {
                            Button(NSLocalizedString("cancel", comment: "")) {
                                isEditingURL = false
                                editedURL = preferences.modelDownloadURL
                            }
                            .buttonStyle(.bordered)
                            
                            Button(NSLocalizedString("save", comment: "")) {
                                preferences.modelDownloadURL = editedURL
                                isEditingURL = false
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(.horizontal, 20)
                } else {
                    VStack(spacing: 8) {
                        HStack {
                            Text(NSLocalizedString("model.download.url.label", comment: ""))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            
                            Spacer()
                            
                            Button(action: {
                                editedURL = preferences.modelDownloadURL
                                isEditingURL = true
                            }) {
                                Text(NSLocalizedString("model.download.edit.url", comment: ""))
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.blue)
                        }
                        
                        Text(preferences.modelDownloadURL)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.gray.opacity(0.1))
                            }
                    }
                    .padding(.horizontal, 20)
                }
            }
            
            if downloader.isDownloading {
                VStack(spacing: 16) {
                    ProgressView(value: downloader.downloadProgress)
                        .progressViewStyle(.linear)
                    
                    VStack(spacing: 8) {
                        Text(downloader.downloadStatus)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                        
                        if !downloader.downloadSpeed.isEmpty {
                            Text(downloader.downloadSpeed)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
                .padding(.horizontal, 40)
            } else {
                // 使用状态变量管理模型检查，避免在视图渲染时阻塞
                ModelDownloadStatusContentView(
                    isDownloading: $isDownloading,
                    downloadProgress: $downloadProgress,
                    downloadStatus: $downloadStatus,
                    downloadError: $downloadError,
                    onStartDownload: {
                        Task {
                            await startDownload()
                        }
                    }
                )
            }
            
            if let error = downloadError {
                Text(String(format: NSLocalizedString("model.download.error", comment: ""), error.localizedDescription))
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(40)
    }
    
    private func startDownload() async {
        isDownloading = true
        downloadError = nil
        
        do {
            try await downloader.downloadModel(baseURL: preferences.modelDownloadURL) { progress, status, speed in
                downloadProgress = progress
                downloadStatus = status
                // speed 已经在 downloader.downloadSpeed 中更新了
            }
            // 下载完成后，同步状态
            if ModelDownloader.shared.checkModelFilesExist() {
                preferences.isModelDownloaded = true
            }
        } catch {
            downloadError = error
        }
        
        isDownloading = false
    }
}

// MARK: - 步骤5: 使用引导
struct UsageGuideStep: View {
    @ObservedObject private var preferences = UserPreferences.shared
    
    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "lightbulb.fill")
                .font(.system(size: 64))
                .foregroundStyle(.tint)
            
            Text(NSLocalizedString("onboarding.usage.guide.title", comment: ""))
                .font(.title)
                .fontWeight(.bold)
            
            Text(NSLocalizedString("onboarding.usage.guide.description", comment: ""))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            
            // 重要提示：可以在其他APP中使用
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "lightbulb.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    
                    Text(NSLocalizedString("onboarding.usage.guide.highlight", comment: ""))
                        .font(.body)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.orange.opacity(0.1))
                }
            }
            .padding(.horizontal, 40)
            
            // 根据用户选择的识别语言显示相应提示
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    Image(systemName: "info.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.blue)
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Text(usageHintText)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        
                        // 显示快捷键提示
                        HStack(spacing: 6) {
                            Text(NSLocalizedString("press.shortcut.to.start", comment: ""))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            
                            HStack(spacing: 4) {
                                if preferences.voiceInputShortcutModifiers.contains(.control) {
                                    Text("⌃")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                if preferences.voiceInputShortcutModifiers.contains(.option) {
                                    Text("⌥")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                if preferences.voiceInputShortcutModifiers.contains(.shift) {
                                    Text("⇧")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                if preferences.voiceInputShortcutModifiers.contains(.command) {
                                    Text("⌘")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                
                                Text(keyCodeToString(preferences.voiceInputShortcutKeyCode))
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.secondary.opacity(0.1))
                            }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.blue.opacity(0.1))
                }
            }
            .padding(.horizontal, 40)
        }
        .padding(40)
    }
    
    private var usageHintText: String {
        switch preferences.voiceInputLanguage {
        case "zh":
            return NSLocalizedString("onboarding.usage.guide.chinese", comment: "")
        case "en":
            return NSLocalizedString("onboarding.usage.guide.english", comment: "")
        case "yue":
            return NSLocalizedString("onboarding.usage.guide.cantonese", comment: "")
        case "ja":
            return NSLocalizedString("onboarding.usage.guide.japanese", comment: "")
        case "ko":
            return NSLocalizedString("onboarding.usage.guide.korean", comment: "")
        case "auto":
            return NSLocalizedString("onboarding.usage.guide.auto", comment: "")
        default:
            return NSLocalizedString("onboarding.usage.guide.auto", comment: "")
        }
    }
    
    private func keyCodeToString(_ keyCode: UInt16) -> String {
        switch keyCode {
        case 0xFFFF: return NSLocalizedString("key.left.control", comment: "")
        case 0x3F: return NSLocalizedString("key.fn", comment: "")
        case 0x09: return "V"
        case 0x31: return NSLocalizedString("key.space", comment: "")
        default: return "\(NSLocalizedString("key", comment: ""))\(keyCode)"
        }
    }
}

// MARK: - 快捷键捕获 Sheet 视图
struct ShortcutCaptureSheetView: View {
    @Binding var keyCode: UInt16
    @Binding var modifiers: NSEvent.ModifierFlags
    var onDismiss: () -> Void
    @State private var isCapturing = false
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                // 说明文字
                VStack(spacing: 12) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 48))
                        .foregroundStyle(.tint)
                    
                    Text("shortcut.capture.title")
                        .font(.title2)
                        .fontWeight(.semibold)
                    
                    Text("shortcut.capture.description")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 20)
                
                // 快捷键捕获视图
                ShortcutCaptureView(
                    keyCode: $keyCode,
                    modifiers: $modifiers
                )
                .padding(.horizontal, 40)
                
                Spacer()
                
                // 底部按钮
                HStack(spacing: 12) {
                    Button(NSLocalizedString("cancel", comment: "")) {
                        onDismiss()
                    }
                    .buttonStyle(.bordered)
                    
                    Spacer()
                    
                    Button(NSLocalizedString("onboarding.complete", comment: "")) {
                        onDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .padding(.horizontal, 40)
                .padding(.bottom, 20)
            }
            .frame(width: 500, height: 400)
        }
    }
}

// MARK: - 模型下载状态内容视图（异步检查，避免阻塞UI）
struct ModelDownloadStatusContentView: View {
    @Binding var isDownloading: Bool
    @Binding var downloadProgress: Double
    @Binding var downloadStatus: String
    @Binding var downloadError: Error?
    let onStartDownload: () -> Void
    
    @ObservedObject private var preferences = UserPreferences.shared
    @State private var modelExists: Bool? = nil
    @State private var isChecking: Bool = false
    
    var body: some View {
        Group {
            if isChecking {
                // 检查中
                ProgressView()
                    .progressViewStyle(.circular)
                    .padding()
            } else if modelExists == true {
                // 模型已存在
                HStack {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("onboarding.model.ready")
                        .font(.body)
                }
            } else {
                // 模型不存在，显示下载按钮
                Button(action: onStartDownload) {
                    Text("onboarding.start.download")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .task {
            // 视图出现时异步检查模型文件
            await checkModelAsync()
        }
    }
    
    private func checkModelAsync() async {
        isChecking = true
        defer { isChecking = false }
        
        let exists = await ModelDownloader.shared.checkModelFilesExistAsync()
        await MainActor.run {
            modelExists = exists
            if exists {
                preferences.isModelDownloaded = true
            }
        }
    }
}

// MARK: - 步骤2: 完成页
//
// v2.0.0-rc3 新增。代替原来的 5 步流程末页 UsageGuideStep。
// 内容只做三件事：1) 庆祝 2) 一句话说明默认行为 3) 指路到设置去自定义。
// 不再罗列"如何使用"——用户自己按住快捷键说一句话就知道了。
struct OnboardingCompletionStep: View {
    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 64))
                .foregroundStyle(.green)
                .symbolRenderingMode(.hierarchical)

            Text(NSLocalizedString("onboarding.complete.title", comment: ""))
                .font(.title)
                .fontWeight(.bold)

            Text(NSLocalizedString("onboarding.complete.subtitle", comment: ""))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "keyboard")
                        .foregroundStyle(.tint)
                        .frame(width: 20)
                    Text(NSLocalizedString("onboarding.complete.hint.shortcut", comment: ""))
                        .font(.callout)
                }
                HStack(spacing: 10) {
                    Image(systemName: "globe")
                        .foregroundStyle(.tint)
                        .frame(width: 20)
                    Text(NSLocalizedString("onboarding.complete.hint.language", comment: ""))
                        .font(.callout)
                }
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.tint)
                        .frame(width: 20)
                    Text(NSLocalizedString("onboarding.complete.hint.ai", comment: ""))
                        .font(.callout)
                }
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(.green)
                        .frame(width: 20)
                    Text(NSLocalizedString("onboarding.complete.hint.privacy", comment: ""))
                        .font(.callout)
                }
            }
            .padding(20)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.gray.opacity(0.08))
            }
            .padding(.horizontal, 40)
        }
        .padding(40)
    }
}

#Preview {
    OnboardingView()
}
