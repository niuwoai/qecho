//
//  VoiceInputHistoryManager.swift
//  fastv
//
//  语音输入历史记录管理器（SQLite 持久化，默认保留 10 万条并分页加载）
//

import Combine
import Foundation
import SQLite3

private let sqliteTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// 语音输入历史记录管理器
@MainActor
class VoiceInputHistoryManager: ObservableObject {
    static let shared = VoiceInputHistoryManager()

    static let defaultMaxRecords = 100_000
    static let defaultPageSize = 100

    /// 当前已加载到界面的记录（按时间倒序分页加载，避免 10 万条全量常驻内存）
    @Published private(set) var records: [VoiceInputHistoryRecord] = []
    /// 持久化库中的总记录条数
    @Published private(set) var totalCount: Int = 0
    /// 是否还有更多更早的历史记录可加载
    @Published private(set) var hasMoreRecords: Bool = false

    @Published private(set) var totalCharacterCount: Int = 0
    @Published private(set) var totalAudioSeconds: TimeInterval = 0
    @Published private(set) var totalTranscriptionSeconds: TimeInterval = 0
    @Published private(set) var todayCharacterCount: Int = 0
    @Published private(set) var todayAudioSeconds: TimeInterval = 0
    @Published private(set) var todayTranscriptionSeconds: TimeInterval = 0

    private var totalCharacterCountWithDuration: Int = 0
    private var todayCharacterCountWithDuration: Int = 0
    private var loadedLimit: Int

    let maxRecords: Int
    let pageSize: Int

    private let legacyStorageKey = "voiceInputHistoryRecords"
    private let userDefaults: UserDefaults
    private let databaseURL: URL
    private var db: OpaquePointer?

    private static var defaultDatabaseURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QEcho", isDirectory: true)
            .appendingPathComponent("voice_input_history.sqlite", isDirectory: false)
    }

    private convenience init() {
        self.init(
            databaseURL: Self.defaultDatabaseURL,
            userDefaults: .standard,
            maxRecords: Self.defaultMaxRecords,
            pageSize: Self.defaultPageSize
        )
    }

    init(
        databaseURL: URL,
        userDefaults: UserDefaults = .standard,
        maxRecords: Int = VoiceInputHistoryManager.defaultMaxRecords,
        pageSize: Int = VoiceInputHistoryManager.defaultPageSize
    ) {
        self.databaseURL = databaseURL
        self.userDefaults = userDefaults
        self.maxRecords = max(1, maxRecords)
        self.pageSize = max(1, pageSize)
        self.loadedLimit = self.pageSize

        openDatabase()
        migrateLegacyUserDefaultsIfNeeded()
        reloadFromStore()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    /// 添加一条语音输入记录
    /// - Parameters:
    ///   - text: 识别文本
    ///   - audioDurationSeconds: 语音时长（秒），用于统计输入速度
    ///   - transcriptionDurationSeconds: 识别耗时（秒），用于统计识别速度
    func add(
        text: String,
        timestamp: Date = Date(),
        audioDurationSeconds: TimeInterval? = nil,
        transcriptionDurationSeconds: TimeInterval? = nil
    ) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let record = VoiceInputHistoryRecord(
            text: text,
            timestamp: timestamp,
            audioDurationSeconds: audioDurationSeconds,
            transcriptionDurationSeconds: transcriptionDurationSeconds
        )

        if insertRecord(record) {
            if totalCount + 1 > maxRecords {
                trimExcessRecords()
            }
            if let newest = records.first, record.timestamp < newest.timestamp {
                records = fetchRecords(limit: min(loadedLimit, maxRecords), offset: 0)
            } else {
                records.insert(record, at: 0)
                let window = min(loadedLimit, maxRecords)
                if records.count > window {
                    records.removeLast(records.count - window)
                }
            }
            refreshStats()
        }
    }

    /// 删除指定记录
    func remove(_ record: VoiceInputHistoryRecord) {
        guard deleteRecord(id: record.id) else { return }
        records.removeAll { $0.id == record.id }
        refreshStats()
    }

    /// 清空所有记录
    func clear() {
        guard execute("DELETE FROM voice_input_history;") else { return }
        records.removeAll()
        loadedLimit = pageSize
        refreshStats()
    }

    /// 加载下一页更早的历史记录
    func loadMore() {
        guard hasMoreRecords else { return }
        let nextBatch = fetchRecords(limit: pageSize, offset: records.count)
        guard !nextBatch.isEmpty else {
            hasMoreRecords = false
            return
        }
        records.append(contentsOf: nextBatch)
        loadedLimit = max(loadedLimit, records.count)
        hasMoreRecords = records.count < totalCount
    }

    /// 按关键词与时间区间分页检索语音转写历史（供 MCP 等外部查询使用，直接查询 SQLite，不改变界面分页窗口）
    func queryRecords(
        query: String? = nil,
        since: Date? = nil,
        until: Date? = nil,
        limit: Int = 20,
        offset: Int = 0
    ) -> (records: [VoiceInputHistoryRecord], totalMatching: Int) {
        guard let db else { return ([], 0) }
        let safeLimit = min(max(1, limit), 200)
        let safeOffset = max(0, offset)
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines)

        var conditions: [String] = []
        if let trimmedQuery, !trimmedQuery.isEmpty {
            conditions.append("text LIKE ? ESCAPE '\\'")
        }
        if since != nil {
            conditions.append("timestamp >= ?")
        }
        if until != nil {
            conditions.append("timestamp <= ?")
        }
        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")

        func bindFilters(_ stmt: OpaquePointer) -> Int32 {
            var idx: Int32 = 1
            if let trimmedQuery, !trimmedQuery.isEmpty {
                let escaped = trimmedQuery
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_")
                sqlite3_bind_text(stmt, idx, "%\(escaped)%", -1, sqliteTransientDestructor)
                idx += 1
            }
            if let since {
                sqlite3_bind_double(stmt, idx, since.timeIntervalSinceReferenceDate)
                idx += 1
            }
            if let until {
                sqlite3_bind_double(stmt, idx, until.timeIntervalSinceReferenceDate)
                idx += 1
            }
            return idx
        }

        var totalMatching = 0
        let countSQL = "SELECT COUNT(*) FROM voice_input_history \(whereClause);"
        var countStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, countSQL, -1, &countStmt, nil) == SQLITE_OK, let countStmt {
            defer { sqlite3_finalize(countStmt) }
            _ = bindFilters(countStmt)
            if sqlite3_step(countStmt) == SQLITE_ROW {
                totalMatching = Int(sqlite3_column_int64(countStmt, 0))
            }
        }

        let sql = """
            SELECT id, text, timestamp, audio_duration_seconds, transcription_duration_seconds
            FROM voice_input_history
            \(whereClause)
            ORDER BY timestamp DESC, rowid DESC
            LIMIT ? OFFSET ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return ([], totalMatching)
        }
        defer { sqlite3_finalize(stmt) }

        let nextIdx = bindFilters(stmt)
        sqlite3_bind_int64(stmt, nextIdx, Int64(safeLimit))
        sqlite3_bind_int64(stmt, nextIdx + 1, Int64(safeOffset))

        var result: [VoiceInputHistoryRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idCString = sqlite3_column_text(stmt, 0),
                  let textCString = sqlite3_column_text(stmt, 1) else {
                continue
            }
            let id = UUID(uuidString: String(cString: idCString)) ?? UUID()
            let text = String(cString: textCString)
            let timestamp = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 2))
            let audioDuration: TimeInterval? = sqlite3_column_type(stmt, 3) == SQLITE_NULL
                ? nil
                : sqlite3_column_double(stmt, 3)
            let transcriptionDuration: TimeInterval? = sqlite3_column_type(stmt, 4) == SQLITE_NULL
                ? nil
                : sqlite3_column_double(stmt, 4)

            result.append(
                VoiceInputHistoryRecord(
                    id: id,
                    text: text,
                    timestamp: timestamp,
                    audioDurationSeconds: audioDuration,
                    transcriptionDurationSeconds: transcriptionDuration
                )
            )
        }
        return (result, totalMatching)
    }

    /// 刷新统计数据（例如跨零点重新进入历史页面时更新「今日」统计）
    func refreshStats() {
        let totals = queryAggregates(from: nil, to: nil)
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart)
        let today = queryAggregates(from: todayStart, to: tomorrowStart)

        totalCount = totals.count
        totalCharacterCount = totals.charCount
        totalCharacterCountWithDuration = totals.charCountWithDuration
        totalAudioSeconds = totals.audioSeconds
        totalTranscriptionSeconds = totals.transcriptionSeconds

        todayCharacterCount = today.charCount
        todayCharacterCountWithDuration = today.charCountWithDuration
        todayAudioSeconds = today.audioSeconds
        todayTranscriptionSeconds = today.transcriptionSeconds

        hasMoreRecords = records.count < totalCount
    }

    /// 平均每条字数（字/条）
    var averageCharactersPerRecord: Double {
        guard totalCount > 0 else { return 0 }
        return Double(totalCharacterCount) / Double(totalCount)
    }

    // MARK: - 全部统计（含输入速度、识别速度）

    /// 全部：字/分钟（语音输入速度），无有效数据时返回 nil
    var totalCharactersPerMinute: Double? {
        let seconds = totalAudioSeconds
        guard seconds > 0 else { return nil }
        return Double(totalCharacterCountWithDuration) * 60 / seconds
    }

    /// 全部：实时率（每秒识别多少秒语音），无有效数据时返回 nil
    var totalRealtimeFactor: Double? {
        let trans = totalTranscriptionSeconds
        guard trans > 0 else { return nil }
        return totalAudioSeconds / trans
    }

    // MARK: - 今日统计

    /// 今日：字/分钟（语音输入速度），无有效数据时返回 nil
    var todayCharactersPerMinute: Double? {
        let seconds = todayAudioSeconds
        guard seconds > 0 else { return nil }
        return Double(todayCharacterCountWithDuration) * 60 / seconds
    }

    /// 今日：实时率（每秒识别多少秒语音），无有效数据时返回 nil
    var todayRealtimeFactor: Double? {
        let trans = todayTranscriptionSeconds
        guard trans > 0 else { return nil }
        return todayAudioSeconds / trans
    }

    // MARK: - SQLite Persistence

    private struct AggregateStats {
        var count: Int = 0
        var charCount: Int = 0
        var charCountWithDuration: Int = 0
        var audioSeconds: TimeInterval = 0
        var transcriptionSeconds: TimeInterval = 0
    }

    private func openDatabase() {
        let dir = databaseURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databaseURL.path, &handle, flags, nil) != SQLITE_OK {
            if let handle {
                sqlite3_close(handle)
            }
            return
        }
        db = handle

        _ = execute("PRAGMA journal_mode = WAL;")
        _ = execute("PRAGMA synchronous = NORMAL;")
        _ = execute("""
            CREATE TABLE IF NOT EXISTS voice_input_history (
                id TEXT PRIMARY KEY,
                text TEXT NOT NULL,
                char_count INTEGER NOT NULL,
                timestamp REAL NOT NULL,
                audio_duration_seconds REAL,
                transcription_duration_seconds REAL
            );
            """)
        _ = execute("""
            CREATE INDEX IF NOT EXISTS idx_voice_input_history_timestamp
            ON voice_input_history(timestamp DESC);
            """)
    }

    private func migrateLegacyUserDefaultsIfNeeded() {
        guard db != nil,
              let data = userDefaults.data(forKey: legacyStorageKey) else {
            return
        }
        guard let decoded = try? JSONDecoder().decode([VoiceInputHistoryRecord].self, from: data) else {
            return
        }

        if decoded.isEmpty {
            userDefaults.removeObject(forKey: legacyStorageKey)
            return
        }

        guard execute("BEGIN IMMEDIATE TRANSACTION;") else { return }
        var allSucceeded = true
        // 逆序插入，保持相同时间戳下原本靠前的记录 rowid 更大
        for record in decoded.reversed() {
            if !insertRecord(record) {
                allSucceeded = false
                break
            }
        }
        if allSucceeded && execute("COMMIT;") {
            trimExcessRecords()
            userDefaults.removeObject(forKey: legacyStorageKey)
        } else {
            _ = execute("ROLLBACK;")
        }
    }

    private func reloadFromStore() {
        trimExcessRecords()
        records = fetchRecords(limit: pageSize, offset: 0)
        refreshStats()
    }

    @discardableResult
    private func execute(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func insertRecord(_ record: VoiceInputHistoryRecord) -> Bool {
        guard let db else { return false }
        let sql = """
            INSERT OR IGNORE INTO voice_input_history
            (id, text, char_count, timestamp, audio_duration_seconds, transcription_duration_seconds)
            VALUES (?, ?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }

        let idString = record.id.uuidString
        sqlite3_bind_text(stmt, 1, idString, -1, sqliteTransientDestructor)
        sqlite3_bind_text(stmt, 2, record.text, -1, sqliteTransientDestructor)
        sqlite3_bind_int64(stmt, 3, Int64(record.text.count))
        sqlite3_bind_double(stmt, 4, record.timestamp.timeIntervalSinceReferenceDate)

        if let audioDuration = record.audioDurationSeconds {
            sqlite3_bind_double(stmt, 5, audioDuration)
        } else {
            sqlite3_bind_null(stmt, 5)
        }

        if let transcriptionDuration = record.transcriptionDurationSeconds {
            sqlite3_bind_double(stmt, 6, transcriptionDuration)
        } else {
            sqlite3_bind_null(stmt, 6)
        }

        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func deleteRecord(id: UUID) -> Bool {
        guard let db else { return false }
        let sql = "DELETE FROM voice_input_history WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, id.uuidString, -1, sqliteTransientDestructor)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func trimExcessRecords() {
        guard let db else { return }
        let sql = """
            DELETE FROM voice_input_history
            WHERE rowid IN (
                SELECT rowid FROM voice_input_history
                ORDER BY timestamp DESC, rowid DESC
                LIMIT -1 OFFSET ?
            );
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, Int64(maxRecords))
        _ = sqlite3_step(stmt)
    }

    private func fetchRecords(limit: Int, offset: Int) -> [VoiceInputHistoryRecord] {
        guard let db else { return [] }
        let sql = """
            SELECT id, text, timestamp, audio_duration_seconds, transcription_duration_seconds
            FROM voice_input_history
            ORDER BY timestamp DESC, rowid DESC
            LIMIT ? OFFSET ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int64(stmt, 1, Int64(limit))
        sqlite3_bind_int64(stmt, 2, Int64(offset))

        var result: [VoiceInputHistoryRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idCString = sqlite3_column_text(stmt, 0),
                  let textCString = sqlite3_column_text(stmt, 1) else {
                continue
            }
            let idStr = String(cString: idCString)
            let id = UUID(uuidString: idStr) ?? UUID()
            let text = String(cString: textCString)
            let timestamp = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 2))
            let audioDuration: TimeInterval? = sqlite3_column_type(stmt, 3) == SQLITE_NULL
                ? nil
                : sqlite3_column_double(stmt, 3)
            let transcriptionDuration: TimeInterval? = sqlite3_column_type(stmt, 4) == SQLITE_NULL
                ? nil
                : sqlite3_column_double(stmt, 4)

            result.append(
                VoiceInputHistoryRecord(
                    id: id,
                    text: text,
                    timestamp: timestamp,
                    audioDurationSeconds: audioDuration,
                    transcriptionDurationSeconds: transcriptionDuration
                )
            )
        }
        return result
    }

    private func queryAggregates(from startDate: Date?, to endDate: Date?) -> AggregateStats {
        guard let db else { return AggregateStats() }
        var conditions: [String] = []
        if startDate != nil { conditions.append("timestamp >= ?") }
        if endDate != nil { conditions.append("timestamp < ?") }
        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let sql = """
            SELECT
                COUNT(*),
                COALESCE(SUM(char_count), 0),
                COALESCE(SUM(CASE WHEN audio_duration_seconds IS NOT NULL AND audio_duration_seconds > 0 THEN char_count ELSE 0 END), 0),
                COALESCE(SUM(CASE WHEN audio_duration_seconds IS NOT NULL AND audio_duration_seconds > 0 THEN audio_duration_seconds ELSE 0 END), 0),
                COALESCE(SUM(CASE WHEN transcription_duration_seconds IS NOT NULL AND transcription_duration_seconds > 0 THEN transcription_duration_seconds ELSE 0 END), 0)
            FROM voice_input_history
            \(whereClause);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return AggregateStats()
        }
        defer { sqlite3_finalize(stmt) }

        var bindIndex: Int32 = 1
        if let startDate {
            sqlite3_bind_double(stmt, bindIndex, startDate.timeIntervalSinceReferenceDate)
            bindIndex += 1
        }
        if let endDate {
            sqlite3_bind_double(stmt, bindIndex, endDate.timeIntervalSinceReferenceDate)
        }

        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return AggregateStats()
        }

        return AggregateStats(
            count: Int(sqlite3_column_int64(stmt, 0)),
            charCount: Int(sqlite3_column_int64(stmt, 1)),
            charCountWithDuration: Int(sqlite3_column_int64(stmt, 2)),
            audioSeconds: sqlite3_column_double(stmt, 3),
            transcriptionSeconds: sqlite3_column_double(stmt, 4)
        )
    }
}
