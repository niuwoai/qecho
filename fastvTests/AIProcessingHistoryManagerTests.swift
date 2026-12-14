//
//  AIProcessingHistoryManagerTests.swift
//  fastvTests
//
//  覆盖 AI 文本处理历史记录的 SQLite 持久化、统计聚合、分页裁剪及安全熔断原因判定
//

import Foundation
import Testing
@testable import musetype

@Suite("AI 文本处理历史持久化与状态统计", .serialized)
@MainActor
struct AIProcessingHistoryManagerTests {

    private func makeTempDBURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-processing-history-test-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("ai_processing_history.sqlite")
    }

    @Test("持久化保存原始文本、处理后文本、状态、耗时与指令，并在重开后完整恢复")
    func persistsRecordsAndStatsAcrossReopen() {
        let dbURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let base = Date()
        let manager = AIProcessingHistoryManager(databaseURL: dbURL, maxRecords: 100, pageSize: 2)

        manager.add(
            originalText: "嗯那个明天开会",
            processedText: "明天开会。",
            status: .succeeded,
            kind: .optimization,
            serviceName: "Magpie",
            model: "qwen2.5",
            durationSeconds: 0.6,
            timestamp: base.addingTimeInterval(1)
        )
        manager.add(
            originalText: "帮我看看这段话怎么改",
            processedText: "帮我看看这段话怎么改",
            status: .fallback,
            kind: .optimization,
            serviceName: "Magpie",
            model: "qwen2.5",
            durationSeconds: 1.4,
            errorMessage: "检测到疑似助手对话回复，已熔断回退原文",
            timestamp: base.addingTimeInterval(2)
        )
        manager.add(
            originalText: "原句内容",
            processedText: "改写后的内容。",
            status: .succeeded,
            kind: .rewrite,
            serviceName: "OpenAI",
            model: "gpt-4o-mini",
            durationSeconds: 1.0,
            instruction: "改正式一点",
            timestamp: base.addingTimeInterval(3)
        )
        manager.add(
            originalText: "测试超时文本",
            processedText: "测试超时文本",
            status: .failed,
            kind: .test,
            serviceName: "Ollama",
            model: "llama3",
            durationSeconds: 2.0,
            errorMessage: "请求超时",
            timestamp: base.addingTimeInterval(4)
        )

        #expect(manager.totalCount == 4)
        #expect(manager.succeededCount == 2)
        #expect(manager.fallbackCount == 1)
        #expect(manager.failedCount == 1)
        #expect(manager.averageDurationSeconds != nil)
        #expect(abs((manager.averageDurationSeconds ?? 0) - 1.25) < 0.001)

        // 首屏仅加载 pageSize = 2 条，按时间倒序
        #expect(manager.records.count == 2)
        #expect(manager.hasMoreRecords == true)
        #expect(manager.records[0].originalText == "测试超时文本")
        #expect(manager.records[0].status == .failed)
        #expect(manager.records[0].kind == .test)
        #expect(manager.records[1].originalText == "原句内容")
        #expect(manager.records[1].processedText == "改写后的内容。")
        #expect(manager.records[1].instruction == "改正式一点")
        #expect(manager.records[1].didModifyText == true)

        manager.loadMore()
        #expect(manager.records.count == 4)
        #expect(manager.hasMoreRecords == false)
        #expect(manager.records[2].status == .fallback)
        #expect(manager.records[3].originalText == "嗯那个明天开会")
        #expect(manager.records[3].processedText == "明天开会。")

        // 重新打开数据库验证持久化
        let reopened = AIProcessingHistoryManager(databaseURL: dbURL, maxRecords: 100, pageSize: 10)
        #expect(reopened.totalCount == 4)
        #expect(reopened.succeededCount == 2)
        #expect(reopened.fallbackCount == 1)
        #expect(reopened.failedCount == 1)
        #expect(reopened.records.count == 4)
        #expect(reopened.records[1].instruction == "改正式一点")
        #expect(reopened.records[2].errorMessage == "检测到疑似助手对话回复，已熔断回退原文")
    }

    @Test("超过上限自动裁剪最旧记录，支持单条删除与清空")
    func trimsOldestAndSupportsRemoveAndClear() {
        let dbURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let manager = AIProcessingHistoryManager(databaseURL: dbURL, maxRecords: 3, pageSize: 10)
        let base = Date()
        for idx in 1...5 {
            manager.add(
                originalText: "原文\(idx)",
                processedText: "处理后\(idx)",
                status: .succeeded,
                timestamp: base.addingTimeInterval(Double(idx))
            )
        }

        #expect(manager.totalCount == 3)
        #expect(manager.records.map(\.originalText) == ["原文5", "原文4", "原文3"])

        manager.remove(manager.records[1])
        #expect(manager.totalCount == 2)
        #expect(manager.records.map(\.originalText) == ["原文5", "原文3"])

        manager.clear()
        #expect(manager.totalCount == 0)
        #expect(manager.records.isEmpty)
        #expect(manager.succeededCount == 0)
        #expect(manager.averageDurationSeconds == nil)
    }

    @Test("evaluateOptimizationOutput 正确区分正常优化与安全熔断回退")
    func evaluatesOptimizationOutcomeAndFallbackReason() {
        let original = "当然需要了，你首先提交代码都合并的主干分支，然后推送远单。"
        let normal = OllamaService.evaluateOptimizationOutput(
            "当然需要了，你首先把代码合并到主干分支，然后推送到远端。",
            originalText: original
        )
        #expect(normal.didFallback == false)
        #expect(normal.fallbackReason == nil)
        #expect(normal.text == "当然需要了，你首先把代码合并到主干分支，然后推送到远端。")

        let hijacked = OllamaService.evaluateOptimizationOutput(
            "这段文字看起来像是一句口语化的表达，你希望我帮你分析这句话的含义吗？",
            originalText: "我好像这个刚升级过呀，帮我装到最新版吧。"
        )
        #expect(hijacked.didFallback == true)
        #expect(hijacked.fallbackReason != nil)
        #expect(hijacked.text == "我好像这个刚升级过呀，帮我装到最新版吧。")
    }
}
