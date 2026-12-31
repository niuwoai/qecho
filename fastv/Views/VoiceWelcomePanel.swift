import SwiftUI

/// 右侧每次只呈现一个主要操作。已有模型和已授权的权限不再询问。
enum WelcomePhase: Equatable {
    case download, transferring, checking, failed(String)
    case microphone, microphoneSettings, accessibility, inputMethod, ready

    static func afterVerification(microphoneGranted: Bool, canRequestMicrophone: Bool,
                                  accessibilityGranted: Bool, useInputMethod: Bool,
                                  inputSelected: Bool, globalAvailable: Bool) -> Self {
        guard microphoneGranted else { return canRequestMicrophone ? .microphone : .microphoneSettings }
        guard accessibilityGranted || useInputMethod else { return .accessibility }
        return inputSelected || (accessibilityGranted && globalAvailable) ? .ready : .inputMethod
    }

    var isPermission: Bool {
        self == .microphone || self == .microphoneSettings || self == .accessibility
    }

    var monitorsPermissions: Bool {
        isPermission || self == .inputMethod || self == .ready
    }

    var title: LocalizedStringKey {
        switch self {
        case .download: "welcome.greeting"
        case .transferring: "welcome.downloading"
        case .checking: "welcome.verifying"
        case .failed: "welcome.failed"
        case .microphone, .microphoneSettings: "welcome.mic"
        case .accessibility: "welcome.access"
        case .inputMethod: "guide.setup"
        case .ready: "welcome.ready"
        }
    }
}

struct VoiceWelcomePanel: View {
    let phase: WelcomePhase
    let size: Int64
    var received: Int64 = 0
    var speed = ""
    var showCorrection = true
    var inputMethodOnly = false
    var recognizesJapanese = false
    var selected = false
    var trusted = false
    var installing = false
    var install: (() -> Void)?
    var canEnableGlobal = false
    var setupError: String?
    var postpone: (() -> Void)?
    @Binding var correctionEnabled: Bool
    @Binding var structured: Bool
    @Binding var shareClips: Bool
    let primary: () -> Void
    let secondary: () -> Void

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                WelcomeArtwork()
                    .frame(width: min(geometry.size.width * 0.43, 540))
                ScrollView {
                    controls
                        .frame(maxWidth: 420, alignment: .leading)
                        .padding(.horizontal, 40)
                        .padding(.vertical, 20)
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .frame(minWidth: 760, idealWidth: 800, minHeight: 560, idealHeight: 600)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(phase.title)
                .font(.system(size: 29, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .lineSpacing(4)
                .padding(.top, 10)
            VStack(alignment: .leading, spacing: phase == .ready ? 14 : 24) {
                if phase.isPermission {
                    permissionRows
                } else if phase == .ready {
                    if recognizesJapanese && !inputMethodOnly && !selected {
                        DisclosureGroup("guide.optional") { inputGuide.padding(.top, 10) }
                    } else {
                        inputGuide
                    }
                    readyOptions
                } else if phase == .inputMethod {
                    inputGuide
                } else {
                    detail("waveform", "welcome.offline", "welcome.offlineHint")
                    detail("sparkles", "qecho.setup.title", "welcome.freeHint")
                }
            }
            .padding(.vertical, phase == .ready ? 14 : 30)
            actions
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var subtitle: LocalizedStringKey {
        switch phase {
        case .download: "welcome.intro"
        case .transferring: "welcome.wait"
        case .checking: "welcome.loading"
        case .failed: "welcome.retryHint"
        case .microphone, .microphoneSettings: "welcome.micHint"
        case .accessibility: "guide.accessHint"
        case .inputMethod: trusted ? "guide.blocked" : "guide.native"
        case .ready:
            if inputMethodOnly { "guide.activeHint" }
            else if recognizesJapanese { "welcome.tryJapanese" }
            else { "welcome.try" }
        }
    }

    private func detail(_ symbol: String, _ title: LocalizedStringKey, _ note: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.blue)
                .frame(width: 40, height: 40)
                .background(.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 16, weight: .semibold))
                Text(note).font(.system(size: 14)).foregroundStyle(.secondary).lineSpacing(3)
            }
        }
    }

    private var inputGuide: some View {
        VStack(alignment: .leading, spacing: 10) {
            if selected {
                Label("guide.selected", systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(.green)
            } else if phase == .ready && !recognizesJapanese {
                Text("guide.optional").font(.headline)
            }
            if installing {
                ProgressView().controlSize(.small)
            } else if let install {
                Button("guide.install", action: install).controlSize(.large)
            }
            if let setupError {
                Text(setupError).foregroundStyle(.red).font(.callout)
            }
            InputSourceGuide()
        }
    }

    @ViewBuilder private var readyOptions: some View {
        if showCorrection {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: $correctionEnabled) {
                    Label("qecho.setup.title", systemImage: "sparkles")
                        .font(.system(size: 16, weight: .semibold))
                }.toggleStyle(CorrectionSwitch())
                Toggle(isOn: Binding(
                    get: { correctionEnabled && structured },
                    set: { structured = $0 }
                )) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("welcome.structured").font(.system(size: 16, weight: .semibold))
                            Text("qecho.structured").font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "list.bullet")
                    }
                }
                .toggleStyle(CorrectionSwitch())
                .disabled(!correctionEnabled)
                .opacity(correctionEnabled ? 1 : 0.55)
                Text(correctionEnabled ? "welcome.disclosure" : "welcome.localHint")
                    .font(.system(size: 14)).lineSpacing(4).foregroundStyle(.secondary)
                Divider()
                ReviewSwitch(enabled: $shareClips)
                    .onChange(of: correctionEnabled) { _, enabled in
                        if !enabled { shareClips = false }
                    }
            }
        } else {
            detail("checkmark.circle", "welcome.installed", "welcome.preserved")
        }
    }

    @ViewBuilder private var permissionRows: some View {
        permission("welcome.installed", complete: true)
        permission("permission.microphone", complete: phase == .accessibility)
        permission("permission.accessibility", complete: false, muted: phase != .accessibility)
    }

    private func permission(_ title: LocalizedStringKey, complete: Bool, muted: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: complete ? "checkmark.circle.fill" : (muted ? "circle" : "circle.inset.filled"))
                .foregroundStyle(complete ? Color.green : (muted ? Color.secondary : Color.blue))
                .accessibilityLabel(complete ? "permission.granted" : "permission.notAuthorized")
            Text(title).foregroundStyle(muted ? .secondary : .primary)
        }.font(.system(size: 16, weight: .medium))
    }

    @ViewBuilder private var actions: some View {
        switch phase {
        case .download:
            action("welcome.download", icon: "arrow.down.circle", suffix: formatted(size))
            secondaryButton("welcome.keyboard")
        case .transferring:
            transferProgress
            secondaryButton("experience.download.cancel")
        case .checking:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 46)
        case let .failed(message):
            Text(message).foregroundStyle(.red).font(.callout).padding(.bottom, 12)
            action("welcome.retry", icon: "arrow.clockwise")
            secondaryButton("welcome.keyboard")
        case .microphone, .microphoneSettings:
            action(phase == .microphone ? "welcome.allowMic" : "permission.openSettings", icon: "mic")
            secondaryButton("welcome.later")
        case .accessibility:
            action("guide.access", icon: "arrow.up.forward.app")
            secondaryButton("guide.instead")
        case .inputMethod:
            if canEnableGlobal {
                action("guide.global", icon: "keyboard")
            } else if !trusted {
                action("guide.back", icon: "arrow.left")
            }
            if let postpone {
                Button("welcome.later", action: postpone).buttonStyle(.link)
                    .frame(maxWidth: .infinity).padding(.top, 14)
            }
        case .ready:
            action(showCorrection ? (shareClips ? "voiceShare.accept" : (correctionEnabled ? "voiceShare.skip" : "qecho.setup.local")) : "welcome.start",
                   icon: "arrow.right")
                .disabled(installing)
        }
    }

    private var transferProgress: some View {
        let fraction = min(1, Double(received) / Double(max(1, size)))
        return VStack(spacing: 10) {
            HStack {
                Text(verbatim: "\(formatted(received)) / \(formatted(size))")
                Spacer()
                Text(verbatim: speed).foregroundStyle(.secondary)
                Text(verbatim: "\(Int(fraction * 100))%").foregroundStyle(.blue).bold()
            }
            .font(.system(size: 13)).monospacedDigit()
            GeometryReader { frame in
                Capsule().fill(.secondary.opacity(0.16))
                    .overlay(alignment: .leading) {
                        Capsule().fill(LinearGradient(colors: [.blue, .indigo],
                                                       startPoint: .leading, endPoint: .trailing))
                            .frame(width: frame.size.width * fraction)
                    }
            }
            .frame(height: 7)
            .accessibilityElement()
            .accessibilityLabel("welcome.downloading")
            .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
        }.frame(minHeight: 46)
    }

    private func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func action(_ label: LocalizedStringKey, icon: String, suffix: String = "") -> some View {
        Button(action: primary) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(label)
                if !suffix.isEmpty { Text(verbatim: "·  " + suffix).opacity(0.9) }
            }
            .font(.system(size: 15, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
        }.buttonStyle(WelcomeActionStyle())
    }

    private func secondaryButton(_ title: LocalizedStringKey) -> some View {
        Button(title, action: secondary)
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).padding(.top, 16)
    }
}

private struct CorrectionSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label
                Spacer()
                Capsule()
                    .fill(configuration.isOn ? Color.blue : Color.secondary.opacity(0.38))
                    .frame(width: 44, height: 25)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).padding(3)
                    }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

private struct WelcomeActionStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(.white)
            .background(Color(red: 0.10, green: 0.35, blue: 0.91).gradient,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .brightness(configuration.isPressed ? -0.08 : (hovering ? 0.05 : 0))
            .onHover { hovering = $0 }
    }
}

private struct WelcomeArtwork: View {
    private static let artwork = Bundle.main.url(forResource: "qecho-fn", withExtension: "webp")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.023, green: 0.034, blue: 0.09)
                RadialGradient(colors: [.indigo.opacity(0.20), .clear], center: .trailing,
                               startRadius: 0, endRadius: geo.size.height * 0.60)
                if let image = Self.artwork {
                    Image(nsImage: image).resizable().scaledToFit().blendMode(.screen)
                        .frame(width: min(geo.size.width * 1.55, geo.size.height * 0.92))
                        .position(x: geo.size.width / 2, y: geo.size.height * 0.62)
                }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Image(nsImage: NSApplication.shared.applicationIconImage)
                            .resizable().frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
                        Text("app.name").font(.system(size: 19, weight: .semibold))
                    }
                    Spacer().frame(height: geo.size.height * 0.075)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("welcome.hero1")
                        Text("welcome.hero2")
                            .foregroundStyle(LinearGradient(colors: [.cyan, Color(red: 0.73, green: 0.62, blue: 1)],
                                                             startPoint: .leading, endPoint: .trailing))
                    }
                    .font(.system(size: min(geo.size.width * 0.125, 52), weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    Spacer()
                    Text("welcome.shortcut").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(34)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            }
        }.foregroundStyle(.white).compositingGroup().clipped()
    }
}
