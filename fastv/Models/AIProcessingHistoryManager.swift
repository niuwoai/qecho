//
//  AIProcessingHistoryManager.swift
//  fastv
//
//  AI 文本处理记录管理器（SQLite 持久化，记录原始文本、AI 处理结果、状态与耗时）
//

import Combine
import Foundation
import SQLite3

private let aiHistoryTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// AI 文本处理记录管理器
@MainActor
final class AIProcessingHistoryManager: ObservableObject {
    static let shared = AIProcessingHistoryManager()

    static let defaultMaxRecords = 5_000
    static let defaultPageSize = 20

    /// 当前已加载到界面的记录（按时间倒序分页加载）
    @Published private(set) var records: [AIProcessingHistoryRecord] = []
    /// 持久化库中的总记录条数
    @Published private(set) var totalCount: Int = 0
    @Published private(set) var succeededCount: Int = 0
    @Published private(set) var fallbackCount: Int = 0
    @Published private(set) var failedCount: Int = 0
    @Published private(set) var averageDurationSeconds: TimeInterval?
    @Published private(set) var hasMoreRecords: Bool = false

    private var loadedLimit: Int
    let maxRecords: Int
    let pageSize: Int

    private let databaseURL: URL
    private var db: OpaquePointer?

    private static var defaultDatabaseURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QEcho", isDirectory: true)
            .appendingPathComponent("ai_processing_history.sqlite", isDirectory: false)
    }

    private convenience init() {
        self.init(
            databaseURL: Self.defaultDatabaseURL,
            maxRecords: Self.defaultMaxRecords,
            pageSize: Self.defaultPageSize
        )
    }

    init(
        databaseURL: URL,
        maxRecords: Int = AIProcessingHistoryManager.defaultMaxRecords,
        pageSize: Int = AIProcessingHistoryManager.defaultPageSize
    ) {
        self.databaseURL = databaseURL
        self.maxRecords = max(1, maxRecords)
        self.pageSize = max(1, pageSize)
        self.loadedLimit = self.pageSize

        openDatabase()
        reloadFromStore()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    /// 添加一条 AI 文本处理记录
    func add(
        originalText: String,
        processedText: String,
        status: AIProcessingStatus,
        kind: AIProcessingKind = .optimization,
        serviceName: String = "",
        model: String = "",
        durationSeconds: TimeInterval? = nil,
        errorMessage: String? = nil,
        instruction: String? = nil,
        timestamp: Date = Date()
    ) {
        let trimmedOriginal = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProcessed = processedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOriginal.isEmpty || !trimmedProcessed.isEmpty else { return }

        let record = AIProcessingHistoryRecord(
            timestamp: timestamp,
            originalText: originalText,
            processedText: processedText,
            status: status,
            kind: kind,
            serviceName: serviceName,
            model: model,
            durationSeconds: durationSeconds,
            errorMessage: errorMessage,
            instruction: instruction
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
    func remove(_ record: AIProcessingHistoryRecord) {
        guard deleteRecord(id: record.id) else { return }
        records.removeAll { $0.id == record.id }
        refreshStats()
    }

    /// 清空所有记录
    func clear() {
        guard execute("DELETE FROM ai_processing_history;") else { return }
        records.removeAll()
        loadedLimit = pageSize
        refreshStats()
    }

    /// 加载下一页更早的记录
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

    /// 按条件检索 AI 文本处理历史记录（供 MCP 查询 AI 校正前后结果）
    func queryRecords(
        status: AIProcessingStatus? = nil,
        kind: AIProcessingKind? = nil,
        query: String? = nil,
        onlyModified: Bool? = nil,
        since: Date? = nil,
        until: Date? = nil,
        limit: Int = 20,
        offset: Int = 0
    ) -> (records: [AIProcessingHistoryRecord], totalMatching: Int) {
        guard let db else { return ([], 0) }
        let safeLimit = min(max(1, limit), 200)
        let safeOffset = max(0, offset)
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines)

        var conditions: [String] = []
        if status != nil { conditions.append("status = ?") }
        if kind != nil { conditions.append("kind = ?") }
        if let trimmedQuery, !trimmedQuery.isEmpty {
            conditions.append("(original_text LIKE ? ESCAPE '\\' OR processed_text LIKE ? ESCAPE '\\' OR service_name LIKE ? ESCAPE '\\' OR model LIKE ? ESCAPE '\\' OR COALESCE(error_message, '') LIKE ? ESCAPE '\\')")
        }
        if let onlyModified {
            conditions.append(onlyModified ? "TRIM(original_text) != TRIM(processed_text)" : "TRIM(original_text) = TRIM(processed_text)")
        }
        if since != nil { conditions.append("timestamp >= ?") }
        if until != nil { conditions.append("timestamp <= ?") }
        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")

        func bindFilters(_ stmt: OpaquePointer) -> Int32 {
            var idx: Int32 = 1
            if let status {
                sqlite3_bind_text(stmt, idx, status.rawValue, -1, aiHistoryTransientDestructor)
                idx += 1
            }
            if let kind {
                sqlite3_bind_text(stmt, idx, kind.rawValue, -1, aiHistoryTransientDestructor)
                idx += 1
            }
            if let trimmedQuery, !trimmedQuery.isEmpty {
                let escaped = trimmedQuery
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_")
                let pattern = "%\(escaped)%"
                for _ in 0..<5 {
                    sqlite3_bind_text(stmt, idx, pattern, -1, aiHistoryTransientDestructor)
                    idx += 1
                }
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
        let countSQL = "SELECT COUNT(*) FROM ai_processing_history \(whereClause);"
        var countStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, countSQL, -1, &countStmt, nil) == SQLITE_OK, let countStmt {
            defer { sqlite3_finalize(countStmt) }
            _ = bindFilters(countStmt)
            if sqlite3_step(countStmt) == SQLITE_ROW {
                totalMatching = Int(sqlite3_column_int64(countStmt, 0))
            }
        }

        let sql = """
            SELECT id, timestamp, original_text, processed_text, status, kind, service_name, model, duration_seconds, error_message, instruction
            FROM ai_processing_history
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

        return (decodeRecords(from: stmt), totalMatching)
    }

    /// 按 ID 获取单条 AI 文本处理记录
    func record(id: UUID) -> AIProcessingHistoryRecord? {
        guard let db else { return nil }
        let sql = """
            SELECT id, timestamp, original_text, processed_text, status, kind, service_name, model, duration_seconds, error_message, instruction
            FROM ai_processing_history
            WHERE id = ?
            LIMIT 1;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id.uuidString, -1, aiHistoryTransientDestructor)
        return decodeRecords(from: stmt).first
    }

    private func decodeRecords(from stmt: OpaquePointer) -> [AIProcessingHistoryRecord] {
        var result: [AIProcessingHistoryRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idCString = sqlite3_column_text(stmt, 0),
                  let origCString = sqlite3_column_text(stmt, 2),
                  let procCString = sqlite3_column_text(stmt, 3),
                  let statusCString = sqlite3_column_text(stmt, 4),
                  let kindCString = sqlite3_column_text(stmt, 5) else {
                continue
            }
            let id = UUID(uuidString: String(cString: idCString)) ?? UUID()
            let timestamp = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 1))
            let originalText = String(cString: origCString)
            let processedText = String(cString: procCString)
            let status = AIProcessingStatus(rawValue: String(cString: statusCString)) ?? .succeeded
            let kind = AIProcessingKind(rawValue: String(cString: kindCString)) ?? .optimization
            let serviceName = sqlite3_column_text(stmt, 6).map { String(cString: $0) } ?? ""
            let model = sqlite3_column_text(stmt, 7).map { String(cString: $0) } ?? ""
            let duration: TimeInterval? = sqlite3_column_type(stmt, 8) == SQLITE_NULL
                ? nil
                : sqlite3_column_double(stmt, 8)
            let errorMessage: String? = sqlite3_column_type(stmt, 9) == SQLITE_NULL
                ? nil
                : sqlite3_column_text(stmt, 9).map { String(cString: $0) }
            let instruction: String? = sqlite3_column_type(stmt, 10) == SQLITE_NULL
                ? nil
                : sqlite3_column_text(stmt, 10).map { String(cString: $0) }

            result.append(
                AIProcessingHistoryRecord(
                    id: id,
                    timestamp: timestamp,
                    originalText: originalText,
                    processedText: processedText,
                    status: status,
                    kind: kind,
                    serviceName: serviceName,
                    model: model,
                    durationSeconds: duration,
                    errorMessage: errorMessage,
                    instruction: instruction
                )
            )
        }
        return result
    }

    /// 刷新统计指标
    func refreshStats() {
        let stats = queryStats()
        totalCount = stats.total
        succeededCount = stats.succeeded
        fallbackCount = stats.fallback
        failedCount = stats.failed
        averageDurationSeconds = stats.durationCount > 0
            ? stats.totalDuration / Double(stats.durationCount)
            : nil
        hasMoreRecords = records.count < totalCount
    }

    // MARK: - SQLite Persistence

    private struct AggregateStats {
        var total: Int = 0
        var succeeded: Int = 0
        var fallback: Int = 0
        var failed: Int = 0
        var totalDuration: TimeInterval = 0
        var durationCount: Int = 0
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
            CREATE TABLE IF NOT EXISTS ai_processing_history (
                id TEXT PRIMARY KEY,
                timestamp REAL NOT NULL,
                original_text TEXT NOT NULL,
                processed_text TEXT NOT NULL,
                status TEXT NOT NULL,
                kind TEXT NOT NULL,
                service_name TEXT NOT NULL,
                model TEXT NOT NULL,
                duration_seconds REAL,
                error_message TEXT,
                instruction TEXT
            );
            """)
        _ = execute("""
            CREATE INDEX IF NOT EXISTS idx_ai_processing_history_timestamp
            ON ai_processing_history(timestamp DESC);
            """)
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

    private func insertRecord(_ record: AIProcessingHistoryRecord) -> Bool {
        guard let db else { return false }
        let sql = """
            INSERT OR IGNORE INTO ai_processing_history
            (id, timestamp, original_text, processed_text, status, kind, service_name, model, duration_seconds, error_message, instruction)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, record.id.uuidString, -1, aiHistoryTransientDestructor)
        sqlite3_bind_double(stmt, 2, record.timestamp.timeIntervalSinceReferenceDate)
        sqlite3_bind_text(stmt, 3, record.originalText, -1, aiHistoryTransientDestructor)
        sqlite3_bind_text(stmt, 4, record.processedText, -1, aiHistoryTransientDestructor)
        sqlite3_bind_text(stmt, 5, record.status.rawValue, -1, aiHistoryTransientDestructor)
        sqlite3_bind_text(stmt, 6, record.kind.rawValue, -1, aiHistoryTransientDestructor)
        sqlite3_bind_text(stmt, 7, record.serviceName, -1, aiHistoryTransientDestructor)
        sqlite3_bind_text(stmt, 8, record.model, -1, aiHistoryTransientDestructor)

        if let duration = record.durationSeconds {
            sqlite3_bind_double(stmt, 9, duration)
        } else {
            sqlite3_bind_null(stmt, 9)
        }

        if let errorMessage = record.errorMessage {
            sqlite3_bind_text(stmt, 10, errorMessage, -1, aiHistoryTransientDestructor)
        } else {
            sqlite3_bind_null(stmt, 10)
        }

        if let instruction = record.instruction {
            sqlite3_bind_text(stmt, 11, instruction, -1, aiHistoryTransientDestructor)
        } else {
            sqlite3_bind_null(stmt, 11)
        }

        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func deleteRecord(id: UUID) -> Bool {
        guard let db else { return false }
        let sql = "DELETE FROM ai_processing_history WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, id.uuidString, -1, aiHistoryTransientDestructor)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func trimExcessRecords() {
        guard let db else { return }
        let sql = """
            DELETE FROM ai_processing_history
            WHERE rowid IN (
                SELECT rowid FROM ai_processing_history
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

    private func fetchRecords(limit: Int, offset: Int) -> [AIProcessingHistoryRecord] {
        guard let db else { return [] }
        let sql = """
            SELECT id, timestamp, original_text, processed_text, status, kind, service_name, model, duration_seconds, error_message, instruction
            FROM ai_processing_history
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

        var result: [AIProcessingHistoryRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idCString = sqlite3_column_text(stmt, 0),
                  let origCString = sqlite3_column_text(stmt, 2),
                  let procCString = sqlite3_column_text(stmt, 3),
                  let statusCString = sqlite3_column_text(stmt, 4),
                  let kindCString = sqlite3_column_text(stmt, 5) else {
                continue
            }
            let id = UUID(uuidString: String(cString: idCString)) ?? UUID()
            let timestamp = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 1))
            let originalText = String(cString: origCString)
            let processedText = String(cString: procCString)
            let status = AIProcessingStatus(rawValue: String(cString: statusCString)) ?? .succeeded
            let kind = AIProcessingKind(rawValue: String(cString: kindCString)) ?? .optimization
            let serviceName = sqlite3_column_text(stmt, 6).map { String(cString: $0) } ?? ""
            let model = sqlite3_column_text(stmt, 7).map { String(cString: $0) } ?? ""
            let duration: TimeInterval? = sqlite3_column_type(stmt, 8) == SQLITE_NULL
                ? nil
                : sqlite3_column_double(stmt, 8)
            let errorMessage: String? = sqlite3_column_type(stmt, 9) == SQLITE_NULL
                ? nil
                : sqlite3_column_text(stmt, 9).map { String(cString: $0) }
            let instruction: String? = sqlite3_column_type(stmt, 10) == SQLITE_NULL
                ? nil
                : sqlite3_column_text(stmt, 10).map { String(cString: $0) }

            result.append(
                AIProcessingHistoryRecord(
                    id: id,
                    timestamp: timestamp,
                    originalText: originalText,
                    processedText: processedText,
                    status: status,
                    kind: kind,
                    serviceName: serviceName,
                    model: model,
                    durationSeconds: duration,
                    errorMessage: errorMessage,
                    instruction: instruction
                )
            )
        }
        return result
    }

    private func queryStats() -> AggregateStats {
        guard let db else { return AggregateStats() }
        let sql = """
            SELECT
                COUNT(*),
                COALESCE(SUM(CASE WHEN status = 'succeeded' THEN 1 ELSE 0 END), 0),
                COALESCE(SUM(CASE WHEN status = 'fallback' THEN 1 ELSE 0 END), 0),
                COALESCE(SUM(CASE WHEN status = 'failed' THEN 1 ELSE 0 END), 0),
                COALESCE(SUM(CASE WHEN duration_seconds IS NOT NULL AND duration_seconds >= 0 THEN duration_seconds ELSE 0 END), 0),
                COALESCE(SUM(CASE WHEN duration_seconds IS NOT NULL AND duration_seconds >= 0 THEN 1 ELSE 0 END), 0)
            FROM ai_processing_history;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return AggregateStats()
        }
        defer { sqlite3_finalize(stmt) }

        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return AggregateStats()
        }

        return AggregateStats(
            total: Int(sqlite3_column_int64(stmt, 0)),
            succeeded: Int(sqlite3_column_int64(stmt, 1)),
            fallback: Int(sqlite3_column_int64(stmt, 2)),
            failed: Int(sqlite3_column_int64(stmt, 3)),
            totalDuration: sqlite3_column_double(stmt, 4),
            durationCount: Int(sqlite3_column_int64(stmt, 5))
        )
    }
}
