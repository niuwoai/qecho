import SwiftUI

struct SettingsView: View {
    @ObservedObject private var workflow = InputExperiencePreferences.shared
    @State private var selectedTab: SettingsTab = .typing
    @State private var historyTab: HistorySettingsTab = .text

    enum SettingsTab: String, CaseIterable, Identifiable {
        case typing
        case appearance
        case voice
        case aiModel
        case aiProviders
        case history
        case data
        case mcp
        case help
        case about

        var id: String { rawValue }

        func isVisible(developerMode: Bool) -> Bool {
            switch self {
            case .aiModel, .aiProviders, .mcp: developerMode
            default: true
            }
        }

        var title: LocalizedStringKey {
            switch self {
            case .typing: "experience.nav.input"
            case .appearance: "experience.nav.appearance"
            case .voice: "settings.tab.voice"
            case .aiModel: "experience.nav.ai"
            case .aiProviders: "experience.ai.provider"
            case .history: "experience.nav.history"
            case .data: "experience.nav.privacy"
            case .mcp: "settings.tab.mcp"
            case .help: "settings.tab.help"
            case .about: "settings.tab.about"
            }
        }

        var icon: String {
            switch self {
            case .typing: "keyboard"
            case .appearance: "paintpalette"
            case .voice: "mic"
            case .aiModel: "text.badge.star"
            case .aiProviders: "server.rack"
            case .history: "clock"
            case .data: "lock.shield"
            case .mcp: "terminal"
            case .help: "questionmark.circle"
            case .about: "info.circle"
            }
        }
    }

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                sidebar
                Divider()
                VStack(spacing: 0) {
                    pageHeader
                    Divider()
                    tabContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: 940)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .windowBackgroundColor))
            }
            .navigationTitle(Text("settings.title"))
            .onChange(of: workflow.developerMode) { _, enabled in
                if !selectedTab.isVisible(developerMode: enabled) { selectedTab = .voice }
            }
        }
        .frame(
            minWidth: MainWindowLayout.minimumSize.width,
            idealWidth: 960,
            minHeight: MainWindowLayout.minimumSize.height,
            idealHeight: 720
        )
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("settings.title")
                .font(.headline)
                .padding(.horizontal, 10)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 4) {
                ForEach(SettingsTab.allCases.filter { $0.isVisible(developerMode: workflow.developerMode) }) { tab in
                    SidebarItem(tab: tab, isSelected: selectedTab == tab) {
                        if selectedTab != tab {
                            if tab == .history { historyTab = .text }
                            selectedTab = tab
                        }
                    }
                }
            }

            Spacer(minLength: 12)

            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                Text(verbatim: version)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 24)
        .padding(.bottom, 16)
        .frame(width: 194, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial)
    }

    private var pageHeader: some View {
        HStack(spacing: 16) {
            Text(selectedTab.title)
                .font(.system(size: 25, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if selectedTab == .history {
                Picker("experience.nav.history", selection: $historyTab) {
                    ForEach(HistorySettingsTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
        .frame(minHeight: 68)
        .padding(.horizontal, SettingsLayout.gutter)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .typing:
            TypingTab()
        case .appearance:
            Form { CandidateAppearanceView() }.settingsFormStyle()
        case .voice:
            VoiceInputTab()
        case .aiModel:
            if workflow.developerMode { AITextProcessingView(onManageProviders: { selectedTab = .aiProviders }) }
        case .aiProviders:
            if workflow.developerMode { AIProviderManagementView(showsTitleHeader: false) }
        case .history:
            HistoryEvaluationSettingsView(tab: historyTab)
        case .data:
            PrivacyStorageSettingsView()
        case .mcp:
            if workflow.developerMode { MCPSettingsView() }
        case .help:
            HelpTab()
        case .about:
            AboutTab()
        }
    }
}

/// 「关于」独立标签页：版本、作者主页与其他 App，内容对齐 museterm 的关于窗。
struct AboutTab: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                updateSection
                Divider()
                recommendedAppsSection
            }
            .padding(.horizontal, SettingsLayout.gutter)
            .padding(.vertical, 20)
            .frame(maxWidth: 940, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            AboutPenguinAnimationView()
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(NSLocalizedString("app.name", comment: ""))
                        .font(.title2.weight(.semibold))
                    Text("v\(AppVersionManager.fullVersion)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(NSLocalizedString("about.summary", comment: ""))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Link(destination: URL(string: "https://83d.me")!) {
                    Label(NSLocalizedString("about.author_homepage", comment: ""), systemImage: "link")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.link)
            }
        }
    }

    private var updateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(NSLocalizedString("help.section.update", comment: ""))
                .font(.headline)
            HStack {
                Spacer(minLength: 0)
                Button(NSLocalizedString("help.update.check", comment: "")) {
                    SomeIMUpdateController.shared.checkForUpdates()
                }
            }
        }
    }

    private var recommendedAppsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(NSLocalizedString("about.other_apps", comment: ""))
                .font(.headline)
            Text(NSLocalizedString("about.other_apps.summary", comment: ""))
                .font(.callout)
                .foregroundStyle(.secondary)
            RecommendedAppsGrid()
        }
    }
}

enum SettingsLayout {
    static let gutter: CGFloat = 28
}

extension View {
    func settingsFormStyle() -> some View {
        formStyle(.grouped)
            .contentMargins(.horizontal, SettingsLayout.gutter, for: .scrollContent)
            .contentMargins(.top, 16, for: .scrollContent)
            .contentMargins(.bottom, 24, for: .scrollContent)
    }
}

private struct SidebarItem: View {
    let tab: SettingsView.SettingsTab
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: tab.icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(isHovered ? 0.055 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .focusable(false)
        .focusEffectDisabled()
    }
}

#Preview {
    SettingsView()
}
