//
//  VoiceInputHistoryManagerTests.swift
//  fastvTests
//
//  覆盖语音输入文本历史 SQLite 持久化、10 万条上限、UserDefaults 迁移与分页统计
//

import Testing
import Foundation
@testable import musetype

@Suite("语音输入文本历史持久化与分页", .serialized)
@MainActor
struct VoiceInputHistoryManagerTests {

    private func makeTempDBURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-history-test-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("voice_input_history.sqlite")
    }

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "com.17push.musetype.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    @Test("默认保留上限为 100,000 条")
    func defaultMaxRecordsIsOneHundredThousand() {
        #expect(VoiceInputHistoryManager.defaultMaxRecords == 100_000)
    }

    @Test("首次启动自动从 UserDefaults 迁移旧记录并清理旧键")
    func migratesLegacyUserDefaultsRecords() throws {
        let dbURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date()
        let legacy = [
            VoiceInputHistoryRecord(
                text: "最新一条",
                timestamp: now,
                audioDurationSeconds: 4.0,
                transcriptionDurationSeconds: 0.4
            ),
            VoiceInputHistoryRecord(
                text: "较早一条",
                timestamp: now.addingTimeInterval(-60),
                audioDurationSeconds: 2.0,
                transcriptionDurationSeconds: 0.2
            )
        ]
        let encoded = try JSONEncoder().encode(legacy)
        defaults.set(encoded, forKey: "voiceInputHistoryRecords")

        let manager = VoiceInputHistoryManager(
            databaseURL: dbURL,
            userDefaults: defaults,
            maxRecords: 100_000,
            pageSize: 10
        )

        #expect(manager.totalCount == 2)
        #expect(manager.records.map(\.text) == ["最新一条", "较早一条"])
        #expect(manager.records.map(\.id) == legacy.map(\.id))
        #expect(manager.totalCharacterCount == 8)
        #expect(abs(manager.totalAudioSeconds - 6.0) < 0.001)
        #expect(defaults.data(forKey: "voiceInputHistoryRecords") == nil)
    }

    @Test("分页加载与全量统计在超过单页数量时保持准确，且重启后完整保留")
    func paginationStatsAndPersistenceWorkAcrossReopen() {
        let dbURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base = Date()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: base)!

        let manager = VoiceInputHistoryManager(
            databaseURL: dbURL,
            userDefaults: defaults,
            maxRecords: 100,
            pageSize: 3
        )

        // 插入 2 条昨天的记录 + 5 条今天的记录（共 7 条，单页 3 条）
        manager.add(text: "旧一", timestamp: yesterday.addingTimeInterval(-10), audioDurationSeconds: 2.0, transcriptionDurationSeconds: 0.5)
        manager.add(text: "旧二", timestamp: yesterday, audioDurationSeconds: 2.0, transcriptionDurationSeconds: 0.5)
        for idx in 1...5 {
            manager.add(
                text: "今\(idx)",
                timestamp: base.addingTimeInterval(Double(idx)),
                audioDurationSeconds: 1.0,
                transcriptionDurationSeconds: 0.1
            )
        }

        #expect(manager.totalCount == 7)
        #expect(manager.records.count == 3)
        #expect(manager.records.map(\.text) == ["今5", "今4", "今3"])
        #expect(manager.hasMoreRecords == true)
        #expect(manager.totalCharacterCount == 14)
        #expect(manager.todayCharacterCount == 10)
        #expect(abs(manager.totalAudioSeconds - 9.0) < 0.001)
        #expect(abs(manager.todayAudioSeconds - 5.0) < 0.001)

        manager.loadMore()
        #expect(manager.records.map(\.text) == ["今5", "今4", "今3", "今2", "今1", "旧二"])
        #expect(manager.hasMoreRecords == true)

        manager.loadMore()
        #expect(manager.records.map(\.text) == ["今5", "今4", "今3", "今2", "今1", "旧二", "旧一"])
        #expect(manager.hasMoreRecords == false)

        // 重新打开数据库验证持久化
        let reopened = VoiceInputHistoryManager(
            databaseURL: dbURL,
            userDefaults: defaults,
            maxRecords: 100,
            pageSize: 3
        )
        #expect(reopened.totalCount == 7)
        #expect(reopened.records.count == 3)
        #expect(reopened.records.first?.text == "今5")
    }

    @Test("超过上限自动裁剪最旧记录，支持单条删除与清空")
    func trimsOldestBeyondMaxAndSupportsRemoveAndClear() {
        let dbURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = VoiceInputHistoryManager(
            databaseURL: dbURL,
            userDefaults: defaults,
            maxRecords: 5,
            pageSize: 10
        )

        let base = Date()
        for idx in 1...8 {
            manager.add(text: "记录\(idx)", timestamp: base.addingTimeInterval(Double(idx)))
        }

        #expect(manager.totalCount == 5)
        #expect(manager.records.map(\.text) == ["记录8", "记录7", "记录6", "记录5", "记录4"])

        let toRemove = manager.records[1]
        manager.remove(toRemove)
        #expect(manager.totalCount == 4)
        #expect(manager.records.map(\.text) == ["记录8", "记录6", "记录5", "记录4"])

        manager.clear()
        #expect(manager.totalCount == 0)
        #expect(manager.records.isEmpty)
        #expect(manager.totalCharacterCount == 0)
        #expect(manager.hasMoreRecords == false)
    }
}
