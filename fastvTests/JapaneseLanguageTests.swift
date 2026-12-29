import Foundation
import Testing
@testable import musetype

@MainActor
@Suite("日本語の初期設定")
struct JapaneseLanguageTests {
    @Test("日语为首选时首次直接使用日本語", arguments: ["ja", "ja-JP", "ja_JP", "ja-US"])
    func firstRun(language: String) throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = UserPreferences(defaults: defaults, preferredLanguages: [language, "en"], interfaceLanguage: "ja")
        #expect(prefs.defaultLanguage == "ja")
        #expect(prefs.voiceInputLanguage == "ja")
        #expect(TranscriptLanguage(rawValue: prefs.voiceInputLanguage)?.languageID == 11)
        defaults.set(true, forKey: "hasCompletedOnboarding")
        #expect(UserPreferences(defaults: defaults, preferredLanguages: ["en"]).voiceInputLanguage == "ja")
    }

    @Test("用户指定的识别语言与界面语言优先", arguments: ["auto", "zh", "en", "ko", "yue", "ja"])
    func explicitChoice(language: String) throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(language, forKey: "voiceInputLanguage")
        defaults.set("en", forKey: "defaultLanguage")
        let prefs = UserPreferences(defaults: defaults, preferredLanguages: ["ja-JP"], interfaceLanguage: "ja")
        #expect(prefs.voiceInputLanguage == language)
        #expect(prefs.defaultLanguage == "en")
    }

    @Test("日本地区、次选日语和已完成设置的老用户继续自动识别")
    func preserveAutomatic() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for languages in [["en-JP", "ja"], ["zh-Hans", "ja"], []] {
            #expect(UserPreferences(defaults: defaults, preferredLanguages: languages).voiceInputLanguage == "auto")
        }
        defaults.set(true, forKey: "hasCompletedOnboarding")
        #expect(UserPreferences(defaults: defaults, preferredLanguages: ["ja"]).voiceInputLanguage == "auto")
    }

    @Test("日语排版保留英文字间空格、全角空格和句界")
    func wordBoundaries() {
        #expect(DictationPiece.japaneseText("ありがとうござ。います。次 の 文。") == "ありがとうございます。次の文。")
        #expect(DictationPiece.japaneseText("山田　太郎\nNew York を 確認。") == "山田　太郎\nNew York を確認。")
    }

    @Test("日语系统启动时不必手动切换语言",
          .enabled(if: ProcessInfo.processInfo.environment["QECHO_TEST_JAPANESE_LAUNCH"] == "1"))
    func launchInJapanese() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = UserPreferences(defaults: defaults)
        #expect(Bundle.main.preferredLocalizations.first == "ja")
        #expect(prefs.defaultLanguage == "ja")
        #expect(prefs.voiceInputLanguage == "ja")
        #expect(NSLocalizedString("welcome.greeting", comment: "") == "QEcho へようこそ")
        #expect((Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String)?.contains("マイク") == true)
    }

    @Test("本地日语资源可用")
    func localizedBundle() throws {
        let preferred = Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: ["ja-JP"])
        #expect(preferred.first == "ja")
        let url = try #require(Bundle.main.url(forResource: "ja", withExtension: "lproj"))
        let japanese = try #require(Bundle(url: url))
        #expect(japanese.localizedString(forKey: "japanese", value: nil, table: nil) == "日本語")
        #expect(japanese.localizedString(forKey: "experience.ai.always", value: nil, table: nil) == "毎回")
        #expect(japanese.localizedString(forKey: "experience.download.cancel", value: nil, table: nil) == "ダウンロードをキャンセル")
    }
}
