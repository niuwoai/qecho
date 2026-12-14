//
//  AIVendorProbeService.swift
//  fastv
//
//  AI Provider「端点检查 / 检测协议 / 获取模型 / 测试模型」的网络执行层。
//  全程基于表单当前值即测即所得，不落盘；纯 URL/Body/解析逻辑全部在 AIVendorProbe 中以便单测。
//

import Foundation

enum AIVendorProbeError: LocalizedError {
    case invalidURL
    case httpStatus(Int, String?)
    case emptyModelList

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return NSLocalizedString("ai.provider.error.invalid_url", comment: "")
        case .httpStatus(let code, let detail):
            if let detail, !detail.isEmpty {
                return "HTTP \(code) · \(detail)"
            }
            return "HTTP \(code)"
        case .emptyModelList:
            return NSLocalizedString("ai.provider.models.empty", comment: "")
        }
    }
}

final class AIVendorProbeService {
    static let shared = AIVendorProbeService()

    private enum Constants {
        static let endpointTimeout: TimeInterval = 8
        static let modelsTimeout: TimeInterval = 12
        static let probeTimeout: TimeInterval = 20
        static let maxConcurrentModelTests = 4
        static let maxTestableModels = 30
    }

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - 1. 端点可用性检查

    /// 对当前选定协议的 `/models` 端点发轻量 GET，判定端点是否可达以及鉴权状态（8s 超时）。
    func checkEndpoint(
        baseURL: String,
        apiKey: String,
        kind: ProviderProtocolKind
    ) async -> EndpointCheckResult {
        guard let url = AIVendorProbe.modelsURL(base: baseURL, kind: kind) else {
            return EndpointCheckResult(
                url: baseURL,
                verdict: .failed,
                statusCode: nil,
                latencyMs: 0,
                message: NSLocalizedString("ai.provider.error.invalid_url", comment: "")
            )
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = Constants.endpointTimeout
        for (k, v) in AIVendorProbe.requestHeaders(kind: kind, apiKey: apiKey) {
            request.setValue(v, forHTTPHeaderField: k)
        }

        let start = CFAbsoluteTimeGetCurrent()
        do {
            let (data, response) = try await session.data(for: request)
            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
            guard let http = response as? HTTPURLResponse else {
                return EndpointCheckResult(
                    url: url.absoluteString,
                    verdict: .failed,
                    statusCode: nil,
                    latencyMs: elapsedMs,
                    message: NSLocalizedString("ai.service.test.error.invalid_response", comment: "")
                )
            }
            let verdict = AIVendorProbe.classifyEndpointStatus(http.statusCode)
            let detail = verdict == .ok ? nil : AIVendorProbe.extractErrorMessage(from: data)
            return EndpointCheckResult(
                url: url.absoluteString,
                verdict: verdict,
                statusCode: http.statusCode,
                latencyMs: elapsedMs,
                message: detail
            )
        } catch {
            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
            return EndpointCheckResult(
                url: url.absoluteString,
                verdict: .failed,
                statusCode: nil,
                latencyMs: elapsedMs,
                message: Self.friendlyNetworkError(error)
            )
        }
    }

    // MARK: - 2. 获取模型列表

    /// 拉取指定协议的模型列表（OpenAI 系 GET {base}/models；Anthropic GET {root}/v1/models；Gemini GET {base}/models?pageSize=1000）。
    func fetchModels(
        baseURL: String,
        apiKey: String,
        kind: ProviderProtocolKind
    ) async throws -> [String] {
        guard let primaryURL = AIVendorProbe.modelsURL(base: baseURL, kind: kind) else {
            throw AIVendorProbeError.invalidURL
        }

        var candidateURLs: [URL] = [primaryURL]
        // Anthropic 兼容中转站有时同时支持 Bearer 认证或 /models 路径，给出次级兜底
        if kind == .anthropic {
            let root = AIVendorProbe.normalizeBase(baseURL, for: .anthropic)
            if let alt = URL(string: root + "/models"), alt != primaryURL {
                candidateURLs.append(alt)
            }
        }

        var lastError: Error = AIVendorProbeError.emptyModelList
        for url in candidateURLs {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = Constants.modelsTimeout
            for (k, v) in AIVendorProbe.requestHeaders(kind: kind, apiKey: apiKey) {
                request.setValue(v, forHTTPHeaderField: k)
            }

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    lastError = AIVendorProbeError.httpStatus(0, nil)
                    continue
                }
                guard (200...299).contains(http.statusCode) else {
                    lastError = AIVendorProbeError.httpStatus(
                        http.statusCode,
                        AIVendorProbe.extractErrorMessage(from: data)
                    )
                    continue
                }
                let ids = AIVendorProbe.parseModelIDs(from: data, for: kind)
                if !ids.isEmpty {
                    return ids
                }
                lastError = AIVendorProbeError.emptyModelList
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    // MARK: - 3. 四协议并发探测（检测协议）

    /// 对 chat / responses / anthropic / gemini 四种协议并发发最小请求（20s 单探超时）。
    /// - Parameters:
    ///   - baseURL: 表单当前输入的 Base URL（支持粘贴完整端点或裸域名）
    ///   - apiKey: 表单当前输入的 API Key
    ///   - explicitModel: 用户手输/选中的模型（可选）；为空时会先尝试从 candidateModels 或拉一次模型列表挑对口模型
    ///   - candidateModels: 表单中已拉取或勾选的模型列表
    func detectProtocols(
        baseURL: String,
        apiKey: String,
        explicitModel: String? = nil,
        candidateModels: [String] = []
    ) async -> [ProtocolProbeResult] {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty else {
            return ProviderProtocolKind.allCases.map { kind in
                ProtocolProbeResult(
                    kind: kind,
                    baseURL: "",
                    model: nil,
                    verdict: .failed,
                    statusCode: nil,
                    latencyMs: 0,
                    errorMessage: NSLocalizedString("ai.provider.error.invalid_url", comment: "")
                )
            }
        }

        // 若无手输模型且候选项为空，先静默尝试拉一次模型列表以便给各协议挑对口模型
        var pool = candidateModels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let trimmedExplicit = explicitModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedExplicit.isEmpty && !pool.contains(trimmedExplicit) {
            pool.insert(trimmedExplicit, at: 0)
        }
        if pool.isEmpty {
            if let fetched = try? await fetchModels(baseURL: trimmedBase, apiKey: apiKey, kind: .chat), !fetched.isEmpty {
                pool = fetched
            } else if let fetched = try? await fetchModels(baseURL: trimmedBase, apiKey: apiKey, kind: .gemini), !fetched.isEmpty {
                pool = fetched
            }
        }

        let kinds = ProviderProtocolKind.allCases
        var resultsByKind: [ProviderProtocolKind: ProtocolProbeResult] = [:]

        await withTaskGroup(of: ProtocolProbeResult.self) { group in
            for kind in kinds {
                let model = resolveProbeModel(for: kind, explicitModel: trimmedExplicit, pool: pool)
                group.addTask {
                    await self.probeSingleProtocol(
                        baseURL: trimmedBase,
                        apiKey: apiKey,
                        kind: kind,
                        model: model
                    )
                }
            }
            for await result in group {
                resultsByKind[result.kind] = result
            }
        }

        return kinds.compactMap { resultsByKind[$0] }
    }

    // MARK: - 4. 逐个模型测试（并发 ≤ 4，上限 30 个）

    /// 对给定模型列表逐个按对口协议发最小请求（最多前 30 个，并发上限 4）。
    func testModels(
        models: [String],
        baseURL: String,
        apiKey: String,
        kind: ProviderProtocolKind
    ) async -> [ModelProbeResult] {
        var unique: [String] = []
        var seen: Set<String> = []
        for raw in models {
            let m = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !m.isEmpty && seen.insert(m).inserted {
                unique.append(m)
            }
            if unique.count >= Constants.maxTestableModels { break }
        }
        guard !unique.isEmpty else { return [] }

        var resultsByModel: [String: ModelProbeResult] = [:]
        var nextIndex = 0

        await withTaskGroup(of: ModelProbeResult.self) { group in
            let initialBatch = min(Constants.maxConcurrentModelTests, unique.count)
            for _ in 0..<initialBatch {
                let model = unique[nextIndex]
                nextIndex += 1
                group.addTask {
                    let probe = await self.probeSingleProtocol(
                        baseURL: baseURL,
                        apiKey: apiKey,
                        kind: kind,
                        model: model
                    )
                    return ModelProbeResult(
                        model: model,
                        kind: kind,
                        verdict: probe.verdict,
                        statusCode: probe.statusCode,
                        latencyMs: probe.latencyMs,
                        errorMessage: probe.errorMessage
                    )
                }
            }

            for await result in group {
                resultsByModel[result.model] = result
                if nextIndex < unique.count {
                    let model = unique[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let probe = await self.probeSingleProtocol(
                            baseURL: baseURL,
                            apiKey: apiKey,
                            kind: kind,
                            model: model
                        )
                        return ModelProbeResult(
                            model: model,
                            kind: kind,
                            verdict: probe.verdict,
                            statusCode: probe.statusCode,
                            latencyMs: probe.latencyMs,
                            errorMessage: probe.errorMessage
                        )
                    }
                }
            }
        }

        return unique.compactMap { resultsByModel[$0] }
    }

    // MARK: - Private

    private func resolveProbeModel(
        for kind: ProviderProtocolKind,
        explicitModel: String,
        pool: [String]
    ) -> String {
        // 优先从候选池挑协议对口模型；若候选池没有对口模型但用户手输了模型名，退回用户手输模型；再否则给各协议最小默认探针名
        if let matched = AIVendorProbe.preferredModel(from: pool, for: kind) {
            return matched
        }
        if !explicitModel.isEmpty {
            return explicitModel
        }
        if let any = pool.first {
            return any
        }
        switch kind {
        case .chat, .responses:
            return "gpt-4o-mini"
        case .anthropic:
            return "claude-3-5-haiku-latest"
        case .gemini:
            return "gemini-2.5-flash"
        }
    }

    private func probeSingleProtocol(
        baseURL: String,
        apiKey: String,
        kind: ProviderProtocolKind,
        model: String
    ) async -> ProtocolProbeResult {
        let normalizedBase = AIVendorProbe.normalizeBase(baseURL, for: kind)
        guard let url = AIVendorProbe.probeURL(base: baseURL, kind: kind, model: model),
              let bodyDict = AIVendorProbe.tinyBody(kind: kind, model: model),
              let bodyData = try? JSONSerialization.data(withJSONObject: bodyDict) else {
            return ProtocolProbeResult(
                kind: kind,
                baseURL: normalizedBase,
                model: model,
                verdict: .failed,
                statusCode: nil,
                latencyMs: 0,
                errorMessage: NSLocalizedString("ai.provider.error.invalid_url", comment: "")
            )
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = Constants.probeTimeout
        request.httpBody = bodyData
        for (k, v) in AIVendorProbe.requestHeaders(kind: kind, apiKey: apiKey) {
            request.setValue(v, forHTTPHeaderField: k)
        }

        let start = CFAbsoluteTimeGetCurrent()
        do {
            let (data, response) = try await session.data(for: request)
            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
            guard let http = response as? HTTPURLResponse else {
                return ProtocolProbeResult(
                    kind: kind,
                    baseURL: normalizedBase,
                    model: model,
                    verdict: .failed,
                    statusCode: nil,
                    latencyMs: elapsedMs,
                    errorMessage: NSLocalizedString("ai.service.test.error.invalid_response", comment: "")
                )
            }
            let verdict = AIVendorProbe.classifyProbeStatus(http.statusCode)
            let errorMessage: String?
            if verdict == .ok {
                errorMessage = nil
            } else {
                let extracted = AIVendorProbe.extractErrorMessage(from: data.prefix(4096))
                errorMessage = extracted ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            }
            return ProtocolProbeResult(
                kind: kind,
                baseURL: normalizedBase,
                model: model,
                verdict: verdict,
                statusCode: http.statusCode,
                latencyMs: elapsedMs,
                errorMessage: errorMessage
            )
        } catch {
            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
            return ProtocolProbeResult(
                kind: kind,
                baseURL: normalizedBase,
                model: model,
                verdict: .failed,
                statusCode: nil,
                latencyMs: elapsedMs,
                errorMessage: Self.friendlyNetworkError(error)
            )
        }
    }

    private static func friendlyNetworkError(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return NSLocalizedString("ai.service.test.error.timeout", comment: "")
            case .cannotFindHost, .cannotConnectToHost:
                return NSLocalizedString("ai.service.test.error.cannot_connect", comment: "")
            case .networkConnectionLost, .notConnectedToInternet:
                return NSLocalizedString("ai.service.test.error.connection_lost", comment: "")
            default:
                return urlError.localizedDescription
            }
        }
        return error.localizedDescription
    }
}
