//
//  AIProcessingHistoryRecord.swift
//  fastv
//
//  AI 文本处理历史记录数据模型
//

import Foundation

/// AI 文本处理来源类型
enum AIProcessingKind: String, Codable, CaseIterable, Sendable {
    case optimization
    case rewrite
    case test

    var localizationKey: String {
        switch self {
        case .optimization: "experience.ai.activity.kind.optimization"
        case .rewrite: "experience.ai.activity.kind.rewrite"
        case .test: "experience.ai.activity.kind.test"
        }
    }
}

/// AI 文本处理状态
enum AIProcessingStatus: String, Codable, CaseIterable, Sendable {
    case succeeded
    case fallback
    case failed
}

/// 单条 AI 文本处理记录（包含原始文本、AI 处理后文本、状态及耗时）
struct AIProcessingHistoryRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let originalText: String
    let processedText: String
    let status: AIProcessingStatus
    let kind: AIProcessingKind
    let serviceName: String
    let model: String
    let durationSeconds: TimeInterval?
    let errorMessage: String?
    let instruction: String?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        originalText: String,
        processedText: String,
        status: AIProcessingStatus,
        kind: AIProcessingKind = .optimization,
        serviceName: String = "",
        model: String = "",
        durationSeconds: TimeInterval? = nil,
        errorMessage: String? = nil,
        instruction: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.originalText = originalText
        self.processedText = processedText
        self.status = status
        self.kind = kind
        self.serviceName = serviceName
        self.model = model
        self.durationSeconds = durationSeconds
        self.errorMessage = errorMessage
        self.instruction = instruction
    }

    /// 文本是否发生了实际改动
    var didModifyText: Bool {
        originalText.trimmingCharacters(in: .whitespacesAndNewlines)
            != processedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
