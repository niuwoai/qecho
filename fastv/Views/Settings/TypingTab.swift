//
//  TypingTab.swift
//  fastv
//
//  设置 - 输入法·打字：系统输入法安装/方案/词频、候选窗外观与候选个数。
//

import SwiftUI

struct TypingTab: View {
    var body: some View {
        Form {
            InputChoiceSection()
            InputMethodSettingsSection()
        }
        .settingsFormStyle()
    }
}
