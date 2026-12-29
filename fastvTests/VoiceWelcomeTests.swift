import Foundation
import Testing
@testable import musetype

@Suite("首次使用轻语")
@MainActor
struct VoiceWelcomeTests {
    @Test("麦克风未授权时先询问，拒绝后改为跳转设置")
    func missingMicrophone() {
        for canRequest in [true, false] {
            let phase = WelcomePhase.afterVerification(
                microphoneGranted: false, canRequestMicrophone: canRequest,
                accessibilityGranted: true, useInputMethod: true, inputSelected: true, globalAvailable: true
            )
            #expect(phase == (canRequest ? .microphone : .microphoneSettings))
        }
    }

    @Test("麦克风就绪后，按实际可用的快捷键通道决定下一步")
    func shortcutReadiness() {
        for trusted in [true, false] {
            for useIME in [true, false] {
                for selected in [true, false] {
                    for global in [true, false] {
                        let phase = WelcomePhase.afterVerification(
                            microphoneGranted: true, canRequestMicrophone: false,
                            accessibilityGranted: trusted, useInputMethod: useIME,
                            inputSelected: selected, globalAvailable: global
                        )
                        if !trusted && !useIME {
                            #expect(phase == .accessibility)
                        } else if selected || (trusted && global) {
                            #expect(phase == .ready)
                        } else {
                            #expect(phase == .inputMethod)
                        }
                    }
                }
            }
        }
    }

    @Test("设置优先打开输入源，无法打开时退回键盘页")
    func inputSettings() {
        for successIndex in [1, 2, 3] {
            var urls = [String]()
            let opened = KeyboardSettingsLink.open { url in
                urls.append(url.absoluteString)
                return urls.count == successIndex
            }
            #expect(opened == (successIndex <= 2))
            #expect(urls.first == KeyboardSettingsLink.inputSources)
            #expect(urls.count == min(successIndex, 2))
            if successIndex > 1 { #expect(urls.last == KeyboardSettingsLink.keyboard) }
        }
    }

    @Test("空文件和不完整的响应不能作为语音模型安装")
    func rejectsTruncatedModel() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("invalid".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        for variant in SpeechModelVariant.allCases {
            #expect(throws: SpeechModelTransfer.Failure.self) {
                try SpeechModelTransfer.verify(url, variant: variant)
            }
        }
    }

    @Test("引导主图随轻语打包")
    func welcomeResource() {
        #expect(Bundle.main.url(forResource: "qecho-fn", withExtension: "webp") != nil)
    }
}
