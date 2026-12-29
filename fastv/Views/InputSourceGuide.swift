import AppKit
import SwiftUI

enum KeyboardSettingsLink {
    static let inputSources = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?InputSources"
    static let keyboard = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"

    @discardableResult
    static func open(using openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }) -> Bool {
        for address in [inputSources, keyboard] {
            if let url = URL(string: address), openURL(url) { return true }
        }
        return false
    }
}

/// 菜单是示意图，真实状态由外层通过 TIS 读取。只有下方按钮会打开系统设置。
struct InputSourceGuide: View {
    @State private var couldNotOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                menuIllustration
                    .frame(width: 148, height: 103)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 9) {
                    Text("guide.menu").font(.system(size: 14, weight: .medium))
                    Text("guide.choose").font(.system(size: 14)).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                couldNotOpen = !KeyboardSettingsLink.open()
            } label: {
                Label("guide.keyboard", systemImage: "arrow.up.forward.square")
            }
            .buttonStyle(.link)
            Text("guide.path").font(.caption).foregroundStyle(couldNotOpen ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var menuIllustration: some View {
        VStack(spacing: 4) {
            HStack(spacing: 9) {
                Spacer()
                Image(systemName: "a.square.fill").font(.system(size: 15))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.white.opacity(0.27), in: RoundedRectangle(cornerRadius: 5))
                Image(systemName: "wifi")
                Image(systemName: "battery.100")
                Image(systemName: "magnifyingglass")
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
            .padding(.horizontal, 9).frame(height: 27).background(.black.opacity(0.2))
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "a.square")
                    Text(verbatim: "ABC")
                }.foregroundStyle(.black.opacity(0.65)).padding(.horizontal, 7).frame(height: 23)
                HStack(spacing: 5) {
                    Image(systemName: "waveform")
                    Text("guide.name").lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 7).frame(height: 23)
                .background(.blue, in: RoundedRectangle(cornerRadius: 5))
            }
            .font(.system(size: 12, weight: .medium))
            .padding(4).background(.white.opacity(0.96), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [.indigo, .blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "cursorarrow").font(.system(size: 18, weight: .bold))
                .foregroundStyle(.black).shadow(color: .white, radius: 1).padding(.trailing, 21).padding(.bottom, 7)
        }
    }
}
