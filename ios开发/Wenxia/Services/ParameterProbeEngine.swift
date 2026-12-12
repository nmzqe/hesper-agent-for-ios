import Foundation

/// 主动探测某 (配置 + 请求格式 + 模型) 支持哪些请求参数。
actor ParameterProbeEngine {
    private static let parameterRejectionStatusCodes: Set<Int> = [400, 415, 422]
    private static let parameterAttributionStatusCodes: Set<Int> = [400, 415, 422, 500]
    private static let maxTransientRequestRetries = 5
    private static let transientRetryDelay: TimeInterval = 0.51
    private static let imageInputRejectionKeywords = [
        "image", "vision", "multimodal", "input_image", "image_url",
        "inline_data", "media_type", "图片", "视觉", "多模态"
    ]
    private static let webSearchRejectionKeywords = [
        "web_search", "web search", "web_search_options", "google_search",
        "googlesearch", "google_search_retrieval", "googlesearchretrieval",
        "enable_search", "enable_web_search", "search_engine",
        "web-search-2025-03-05", "web_search_preview_2025_03_11", "联网", "搜索"
    ]
    private static let reasoningRejectionKeywords = [
        "reasoning_effort", "reasoning effort", "reasoning", "effort",
        "enable_thinking", "thinking", "thinkingconfig", "推理"
    ]
    private let transport = HTTPTransport()

    func probe(
        configuration: APIConfiguration,
        apiKey: String,
        parameters: [ModelParameter]
    ) async -> ParameterProbeResult {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBaseURL = configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let applicableParameters = parameters.filter {
            $0.isApplicable(to: configuration.protocolMode) && $0 != .reasoningEffort
        }
        let key = ModelKey(
            configID: configuration.id,
            baseURL: configuration.baseURL,
            protocolMode: configuration.protocolMode,
            model: configuration.model
        )

        guard !trimmedKey.isEmpty,
              !trimmedBaseURL.isEmpty,
              !configuration.protocolMode.isImageGeneration else {
            return ParameterProbeResult(key: key)
        }

        // 先用不带任何可选参数的请求验证 URL、Key 和模型本身。
        // 基础请求失败时继续探测只会制造一串相同的“能力失败”。
        let usesDashScopeMultimodalEndpoint = preferredDashScopeMultimodalEndpoint(for: configuration)
        let baseline = await probeBaseline(
            configuration: configuration,
            apiKey: trimmedKey,
            useDashScopeMultimodalEndpoint: usesDashScopeMultimodalEndpoint
        )
        guard baseline.succeeded else {
            return ParameterProbeResult(
                key: key,
                lastErrorSnippet: baseline.errorSnippet,
                baselineStatusCode: baseline.statusCode,
                baselineSucceeded: false
            )
        }

        // 思考强度必须先独立探测；后续能力请求只能使用已经确认支持的最低档位。
        let shouldProbeReasoning = parameters.contains(.reasoningEffort)
        let reasoningProbe = shouldProbeReasoning
            ? await probeReasoningEffortLevels(
                configuration: configuration,
                apiKey: trimmedKey,
                useDashScopeMultimodalEndpoint: usesDashScopeMultimodalEndpoint
            )
            : ReasoningProbeResult()
        let reasoningEffortLevels = reasoningProbe.levels

        // 认证、限流、服务异常或网络错误会影响随后所有参数请求。
        // 统一重试耗尽后立即暂停整轮，避免继续逐档位请求而加重限流。
        if let interruption = reasoningProbe.interruption {
            return ParameterProbeResult(
                key: key,
                lastErrorSnippet: interruption.details,
                reasoningRequestStrategy: reasoningProbe.selectedStrategy,
                reasoningDisabledRequestStrategy: reasoningProbe.selectedDisabledStrategy,
                reasoningStrategyProbeStates: reasoningProbe.strategyStates,
                reasoningEffortLevels: reasoningProbe.levels,
                successfulDashScopeEndpointKind: configuration.protocolMode.isDashScopeNativeChat
                    ? (usesDashScopeMultimodalEndpoint ? .multimodal : .text)
                    : nil,
                parameterStatusCode: interruption.statusCode,
                parameterProbeCompleted: false,
                reasoningProbeCompleted: false,
                baselineSucceeded: true
            )
        }

        var remaining = Set(applicableParameters)
        var supported = Set<ModelParameter>()
        var unsupported: [ModelParameter: String] = [:]
        var lastSnippet: String?
        var parameterStatusCode: Int?
        var roundsRemaining = applicableParameters.count + 2

        while !remaining.isEmpty, roundsRemaining > 0 {
            roundsRemaining -= 1

            do {
                var request = try makeCapabilityRequest(
                    configuration: configuration,
                    apiKey: trimmedKey,
                    useDashScopeMultimodalEndpoint: usesDashScopeMultimodalEndpoint
                )
                // 普通参数与思考强度解耦，避免某个思考档位失败后把所有参数一起拖成失败。
                request.httpBody = try makeBody(
                    configuration: configuration,
                    parameters: remaining,
                    reasoningEffort: nil,
                    useDashScopeMultimodalEndpoint: usesDashScopeMultimodalEndpoint
                )
                _ = try await performProbeRequest(
                    request,
                    protocolMode: configuration.protocolMode,
                    parameterCandidates: remaining
                )
                supported.formUnion(remaining)
                remaining.removeAll()
            } catch let apiError as APIError {
                let statusCode: Int?
                let details: String
                let attributionBody: String?
                switch apiError {
                case let .httpStatus(code, body):
                    statusCode = code
                    details = body
                    attributionBody = Self.parameterAttributionStatusCodes.contains(code)
                        ? body
                        : nil
                case let .providerError(error):
                    statusCode = nil
                    details = apiError.errorDetails ?? error.details
                    attributionBody = error.category == .invalidRequest
                        ? error.details
                        : nil
                default:
                    statusCode = nil
                    details = apiError.errorDetails ?? apiError.localizedDescription
                    attributionBody = nil
                }

                let rejected = attributionBody.map {
                    ParameterErrorParser
                        .rejectedParameters(in: $0, protocolMode: configuration.protocolMode)
                        .intersection(remaining)
                } ?? []

                if !rejected.isEmpty {
                    let snippet = trimmedSnippet(details)
                    for parameter in rejected {
                        unsupported[parameter] = snippet
                        remaining.remove(parameter)
                    }
                    continue
                }

                parameterStatusCode = statusCode
                lastSnippet = trimmedSnippet(details)
                break
            } catch {
                lastSnippet = trimmedSnippet(error.localizedDescription)
                break
            }
        }

        let parameterProbeCompleted = remaining.isEmpty
        if !parameterProbeCompleted,
           (lastSnippet ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lastSnippet = "生成参数探测在确认全部参数前中断，本次不会记为完整探测。"
        }

        if parameters.contains(.reasoningEffort) {
            // `.none` 只是“关闭思考”的独立字段，不代表模型支持任何思考等级。
            // 只有至少一个非 `.none` 的值被确认后，才把 reasoningEffort 记为参数支持。
            if reasoningEffortLevels.contains(where: { effort, state in
                effort != .none && state == .supported
            }) {
                supported.insert(.reasoningEffort)
            } else if !reasoningEffortLevels.isEmpty,
                      reasoningEffortLevels.values.allSatisfy({ $0 == .unsupported }) {
                unsupported[.reasoningEffort] = "当前模型不支持已知的思考强度档位"
            }
        }

        return ParameterProbeResult(
            key: key,
            supported: supported,
            unsupported: unsupported,
            lastErrorSnippet: lastSnippet,
            imageInput: nil,
            reasoningRequestStrategy: reasoningProbe.selectedStrategy,
            reasoningDisabledRequestStrategy: reasoningProbe.selectedDisabledStrategy,
            reasoningStrategyProbeStates: reasoningProbe.strategyStates,
            reasoningEffortLevels: reasoningEffortLevels,
            successfulDashScopeEndpointKind: configuration.protocolMode.isDashScopeNativeChat
                ? (usesDashScopeMultimodalEndpoint ? .multimodal : .text)
                : nil,
            parameterStatusCode: parameterStatusCode,
            parameterProbeCompleted: parameterProbeCompleted,
            reasoningProbeCompleted: shouldProbeReasoning ? true : nil,
            baselineSucceeded: true
        )
    }

    func detectImageInput(
        configuration: APIConfiguration,
        apiKey: String,
        reasoningRequest: ResolvedReasoningRequest?
    ) async -> ModelCapabilityProbeState {
        if let catalog = configuration.imageInputCatalogEntry,
           catalog.state != .unknown {
            return catalog.state.probeState
        }
        do {
            var request = try makeCapabilityRequest(
                configuration: configuration,
                apiKey: apiKey,
                useDashScopeMultimodalEndpoint: configuration.protocolMode == .dashScopeMultimodalChat
            )
            request.httpBody = try JSONSerialization.data(
                withJSONObject: imageProbeBody(
                    configuration: configuration,
                    requestStrategy: configuration.imageInputCatalogEntry?.requestStrategy
                        ?? ImageInputRequestStrategy.strategy(for: configuration.protocolMode),
                    reasoningRequest: reasoningRequest
                )
            )
            _ = try await performProbeRequest(
                request,
                protocolMode: configuration.protocolMode,
                capabilityRejectionKeywords: Self.imageInputRejectionKeywords
            )
            return .supported
        } catch let APIError.httpStatus(code, body) {
            return explicitCapabilityRejection(
                statusCode: code,
                body: body,
                keywords: Self.imageInputRejectionKeywords
            ) ? .unsupported : .failed
        } catch let APIError.providerError(error) {
            return error.category == .invalidRequest
                && containsCapabilityKeyword(error.details, keywords: Self.imageInputRejectionKeywords)
                ? .unsupported
                : .failed
        } catch {
            return .failed
        }
    }

    func detectNativeWebSearch(
        configuration: APIConfiguration,
        apiKey: String,
        scope: NativeWebSearchProbeScope,
        reasoningRequest: ResolvedReasoningRequest?
    ) async -> NativeWebSearchDetectionResult {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty,
              !configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return NativeWebSearchDetectionResult()
        }

        let candidates = orderedNativeWebSearchStrategies(for: configuration)
        let usesDashScopeMultimodalEndpoint = preferredDashScopeMultimodalEndpoint(for: configuration)
        var states: [NativeWebSearchStrategy: ModelCapabilityProbeState] = [:]
        var probeCompleted = true
        for strategy in candidates {
            var attempt = await probeNativeWebSearch(
                configuration: configuration,
                apiKey: trimmedKey,
                strategy: strategy,
                reasoningRequest: reasoningRequest,
                useDashScopeMultimodalEndpoint: usesDashScopeMultimodalEndpoint
            )
            var state = attempt.state

            if attempt.interruption != nil {
                states[strategy] = state
                probeCompleted = false
                break
            }

            // 联网能力探测会复用已经确认的最低思考档位，但中转站升级模型后可能
            // 改变可用档位，旧缓存也可能暂时失真。能力字段本身未被明确拒绝时，
            // 去掉思考字段再试一次，避免把推理档位错误误记成联网探测失败。
            if state == .failed, reasoningRequest != nil {
                attempt = await probeNativeWebSearch(
                    configuration: configuration,
                    apiKey: trimmedKey,
                    strategy: strategy,
                    reasoningRequest: nil,
                    useDashScopeMultimodalEndpoint: usesDashScopeMultimodalEndpoint
                )
                state = attempt.state
                if attempt.interruption != nil {
                    states[strategy] = state
                    probeCompleted = false
                    break
                }
            }
            states[strategy] = state

            if state == .supported, scope == .quick {
                return NativeWebSearchDetectionResult(
                    selectedStrategy: strategy,
                    selectedState: state,
                    states: states,
                    probeCompleted: true
                )
            }
        }

        if let supported = candidates.first(where: { states[$0] == .supported }) {
            return NativeWebSearchDetectionResult(
                selectedStrategy: supported,
                selectedState: .supported,
                states: states,
                probeCompleted: probeCompleted
            )
        }
        return NativeWebSearchDetectionResult(
            states: states,
            probeCompleted: probeCompleted
        )
    }

    private func orderedNativeWebSearchStrategies(
        for configuration: APIConfiguration
    ) -> [NativeWebSearchStrategy] {
        var preferred: [NativeWebSearchStrategy] = []
        if let selected = configuration.nativeWebSearchStrategyOverride,
           selected.isAvailable {
            preferred.append(selected)
        }
        if let catalog = configuration.nativeWebSearchCatalogEntry?.strategy,
           catalog.isAvailable {
            // 第 113 条：Claude 官方表里新版联网工具对应的模型，先试新版。
            if catalog == .anthropicWebSearchTool, configuration.supportsAnthropicWebSearch20260209 {
                preferred.append(.anthropicWebSearchTool20260209)
            }
            preferred.append(catalog)
        }

        // URL、服务商名称和模型名称只能提供线索，不能证明某个兼容网关只支持某一种字段。
        // 因此内置精确匹配仅用于优先排序，随后仍实际探测当前协议下的全部候选格式。
        preferred.append(contentsOf: NativeWebSearchStrategy.applicableStrategies(for: configuration.protocolMode))
        var seen = Set<NativeWebSearchStrategy>()
        return preferred.filter { seen.insert($0).inserted }
    }

    private func probeNativeWebSearch(
        configuration: APIConfiguration,
        apiKey: String,
        strategy: NativeWebSearchStrategy,
        reasoningRequest: ResolvedReasoningRequest? = nil,
        useDashScopeMultimodalEndpoint: Bool = false
    ) async -> CapabilityProbeAttemptResult {
        guard strategy.isAvailable else {
            return CapabilityProbeAttemptResult(state: .unsupported)
        }

        do {
            var request = try makeCapabilityRequest(
                configuration: configuration,
                apiKey: apiKey,
                useDashScopeMultimodalEndpoint: useDashScopeMultimodalEndpoint
            )
            var anthropicBetas: [String] = []
            if strategy == .anthropicWebSearchTool {
                anthropicBetas.append("web-search-2025-03-05")
            }
            if !anthropicBetas.isEmpty {
                request.setValue(anthropicBetas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")
            }
            let body = webSearchProbeBody(
                configuration: configuration,
                strategy: strategy,
                reasoningRequest: reasoningRequest,
                useDashScopeMultimodalEndpoint: useDashScopeMultimodalEndpoint
            )
            guard !body.isEmpty else {
                return CapabilityProbeAttemptResult(state: .unknown)
            }
            request.httpBody = try JSONSerialization.data(
                withJSONObject: body
            )
            let data = try await performProbeRequest(
                request,
                protocolMode: configuration.protocolMode,
                capabilityRejectionKeywords: Self.webSearchRejectionKeywords
            )
            return CapabilityProbeAttemptResult(
                state: containsWebSearchEvidence(data) ? .supported : .accepted
            )
        } catch let APIError.httpStatus(code, body) {
            let rejected = explicitCapabilityRejection(
                statusCode: code,
                body: body,
                keywords: Self.webSearchRejectionKeywords
            )
            if rejected || Self.parameterRejectionStatusCodes.contains(code) {
                return CapabilityProbeAttemptResult(
                    state: rejected ? .unsupported : .failed
                )
            }
            return CapabilityProbeAttemptResult(
                state: .failed,
                interruption: ProbeInterruption(
                    statusCode: code,
                    details: probeFailureDetails(statusCode: code, body: body)
                )
            )
        } catch let APIError.providerError(error) {
            if error.category == .invalidRequest {
                return CapabilityProbeAttemptResult(
                    state: containsCapabilityKeyword(
                        error.details,
                        keywords: Self.webSearchRejectionKeywords
                    ) ? .unsupported : .failed
                )
            }
            return CapabilityProbeAttemptResult(
                state: .failed,
                interruption: ProbeInterruption(
                    statusCode: nil,
                    details: probeFailureDetails(error: APIError.providerError(error))
                )
            )
        } catch {
            return CapabilityProbeAttemptResult(
                state: .failed,
                interruption: ProbeInterruption(
                    statusCode: nil,
                    details: probeFailureDetails(error: error)
                )
            )
        }
    }

    /// 第 225 条"测试模型"：发一次和参数探测第一步一样的基础请求（一句 "hi"、不带可选参数），
    /// 只看通不通。不写探测结果，不重试别的路。
    func testModel(configuration: APIConfiguration, apiKey: String) async -> ModelTestOutcome {
        let baseline = await probeBaseline(
            configuration: configuration,
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            useDashScopeMultimodalEndpoint: preferredDashScopeMultimodalEndpoint(for: configuration)
        )
        return ModelTestOutcome(
            succeeded: baseline.succeeded,
            statusCode: baseline.statusCode,
            details: baseline.errorSnippet
        )
    }

    private func probeBaseline(
        configuration: APIConfiguration,
        apiKey: String,
        useDashScopeMultimodalEndpoint: Bool
    ) async -> BaselineProbeResult {
        do {
            var request = try makeCapabilityRequest(
                configuration: configuration,
                apiKey: apiKey,
                useDashScopeMultimodalEndpoint: useDashScopeMultimodalEndpoint
            )
            request.httpBody = try makeBody(
                configuration: configuration,
                parameters: [],
                reasoningEffort: nil,
                useDashScopeMultimodalEndpoint: useDashScopeMultimodalEndpoint
            )
            _ = try await performProbeRequest(
                request,
                protocolMode: configuration.protocolMode
            )
            return BaselineProbeResult(succeeded: true)
        } catch let APIError.httpStatus(code, body) {
            return BaselineProbeResult(
                succeeded: false,
                statusCode: code,
                errorSnippet: trimmedSnippet(body)
            )
        } catch {
            return BaselineProbeResult(
                succeeded: false,
                errorSnippet: probeFailureDetails(error: error)
            )
        }
    }

    private func probeReasoningEffortLevels(
        configuration: APIConfiguration,
        apiKey: String,
        useDashScopeMultimodalEndpoint: Bool
    ) async -> ReasoningProbeResult {
        guard configuration.protocolMode == .responses
                || configuration.protocolMode == .chatCompletions
                || configuration.protocolMode == .anthropicMessages
                || configuration.protocolMode == .geminiGenerateContent
                || configuration.protocolMode.isDashScopeNativeChat else {
            return ReasoningProbeResult()
        }

        if let catalog = configuration.reasoningRequestCatalogEntry,
           let verifiedEfforts = catalog.verifiedEfforts {
            let states = verifiedEfforts.isEmpty
                ? [.none: ModelCapabilityProbeState.unsupported]
                : Dictionary(uniqueKeysWithValues: verifiedEfforts.map { ($0, ModelCapabilityProbeState.supported) })
            return ReasoningProbeResult(
                selectedStrategy: verifiedEfforts.contains(where: { $0 != .none }) ? catalog.strategy : nil,
                selectedDisabledStrategy: verifiedEfforts.contains(.none) ? catalog.strategy : nil,
                levels: states,
                strategyStates: [catalog.strategy: states]
            )
        }

        var candidates: [(ReasoningRequestStrategy, ReasoningRequestCatalogEntry?)] = []
        if let catalog = configuration.reasoningRequestCatalogEntry {
            candidates.append((catalog.strategy, catalog))
        }
        candidates.append(contentsOf: ReasoningRequestResolver.probeCandidates(for: configuration).map { ($0, nil) })

        var seen = Set<ReasoningRequestStrategy>()
        candidates = candidates.filter { seen.insert($0.0).inserted }
        var strategyStates: [ReasoningRequestStrategy: [ReasoningEffort: ModelCapabilityProbeState]] = [:]
        var selectedStrategy: ReasoningRequestStrategy?

        // 第 285 条（11-29 用户："应该先确定哪一个开关支持 在测试不同的"）：Anthropic Messages 格式的两种开关写法
        // （自适应 / 开）先各发一个 medium 请求看哪种能用（接口收下了就算能用）；下面第一阶段只在能用的那几种上
        // 把各档挨个试，自适应在前。两种都不能用才照旧去试别的写法。
        var switchProbes: [ReasoningRequestStrategy: ReasoningRequestProbeResult] = [:]
        if configuration.protocolMode == .anthropicMessages,
           configuration.reasoningRequestCatalogEntry == nil {
            for strategy in [ReasoningRequestStrategy.anthropicAdaptiveEffort, .anthropicThinkingWithEffort]
            where candidates.contains(where: { $0.0 == strategy }) {
                guard let resolved = ReasoningRequestResolver.resolve(strategy: strategy, effort: .medium) else {
                    continue
                }
                let result = await probeReasoningRequest(
                    configuration: configuration,
                    apiKey: apiKey,
                    useDashScopeMultimodalEndpoint: useDashScopeMultimodalEndpoint,
                    effort: .medium,
                    resolvedRequest: resolved,
                    prompt: "Reply OK.",
                    maxTokens: 16
                )
                switchProbes[strategy] = result
                strategyStates[strategy] = resolvedReasoningProbeStates(
                    strategy: strategy,
                    states: [.medium: result.state],
                    responseEvidence: [.medium: result.evidence]
                )
                if let interruption = result.interruption {
                    return ReasoningProbeResult(
                        strategyStates: strategyStates,
                        interruption: interruption
                    )
                }
            }
            // 能用的开关排到最前（自适应在前）；不能用的这一阶段不再挨个试。
            let working = switchProbes.keys.filter { switchProbes[$0]?.state == .accepted }
            let ordered = [ReasoningRequestStrategy.anthropicAdaptiveEffort, .anthropicThinkingWithEffort]
                .filter { working.contains($0) }
            candidates = ordered.map { ($0, ReasoningRequestCatalogEntry?.none) }
                + candidates.filter { switchProbes[$0.0] == nil }
        }

        // 第一阶段只探测真正的推理档位；关闭思考不参与“有档位被拒绝”的边界推断。
        for (strategy, catalog) in candidates {
            let efforts = (catalog?.verifiedEfforts ?? strategy.defaultProbeEfforts).filter { $0 != .none }
            guard !efforts.isEmpty else {
                continue
            }
            var states: [ReasoningEffort: ModelCapabilityProbeState] = [:]
            var responseEvidence: [ReasoningEffort: ReasoningResponseEvidence] = [:]
            if let switchProbe = switchProbes[strategy] {
                states[.medium] = switchProbe.state
                responseEvidence[.medium] = switchProbe.evidence
            }
            for effort in efforts where states[effort] == nil {
                guard let resolved = catalog?.resolvedRequest(for: effort)
                    ?? ReasoningRequestResolver.resolve(strategy: strategy, effort: effort) else {
                    continue
                }
                let result = await probeReasoningRequest(
                    configuration: configuration,
                    apiKey: apiKey,
                    useDashScopeMultimodalEndpoint: useDashScopeMultimodalEndpoint,
                    effort: effort,
                    resolvedRequest: resolved,
                    prompt: "Reply OK.",
                    maxTokens: 16
                )
                states[effort] = result.state
                responseEvidence[effort] = result.evidence
                if let interruption = result.interruption {
                    strategyStates[strategy] = states
                    return ReasoningProbeResult(
                        selectedStrategy: selectedStrategy,
                        levels: selectedStrategy.flatMap { strategyStates[$0] } ?? [:],
                        strategyStates: strategyStates,
                        interruption: interruption
                    )
                }
            }
            states = resolvedReasoningProbeStates(
                strategy: strategy,
                states: states,
                responseEvidence: responseEvidence
            )
            strategyStates[strategy] = states
            if states.values.contains(.supported) {
                selectedStrategy = strategy
                break
            }
        }

        // 第二阶段逐一验证所有可表达“关闭”的字段。每种字段都用同题的开启请求作对照，
        // 避免把被网关静默忽略但仍返回 2xx 的字段误判成支持。
        var selectedDisabledStrategy: ReasoningRequestStrategy?
        var disabledStates: [ModelCapabilityProbeState] = []
        let comparisonPrompt = "Find the next number in 2, 6, 12, 20, 30. Reply with only the number."
        for (strategy, catalog) in candidates {
            guard let disabledRequest = catalog?.resolvedRequest(for: .none)
                    ?? ReasoningRequestResolver.resolve(strategy: strategy, effort: .none),
                  let comparisonEffort = strategy.disableProbeComparisonEffort,
                  let comparisonRequest = catalog?.resolvedRequest(for: comparisonEffort)
                    ?? ReasoningRequestResolver.resolve(strategy: strategy, effort: comparisonEffort) else {
                continue
            }

            let disabledResult = await probeReasoningRequest(
                configuration: configuration,
                apiKey: apiKey,
                useDashScopeMultimodalEndpoint: useDashScopeMultimodalEndpoint,
                effort: .none,
                resolvedRequest: disabledRequest,
                prompt: comparisonPrompt,
                maxTokens: 64
            )
            if let interruption = disabledResult.interruption {
                var states = strategyStates[strategy] ?? [:]
                states[.none] = .failed
                strategyStates[strategy] = states
                return ReasoningProbeResult(
                    selectedStrategy: selectedStrategy,
                    selectedDisabledStrategy: selectedDisabledStrategy,
                    levels: selectedStrategy.flatMap { strategyStates[$0] } ?? [:],
                    strategyStates: strategyStates,
                    interruption: interruption
                )
            }
            let comparisonResult = await probeReasoningRequest(
                configuration: configuration,
                apiKey: apiKey,
                useDashScopeMultimodalEndpoint: useDashScopeMultimodalEndpoint,
                effort: comparisonEffort,
                resolvedRequest: comparisonRequest,
                prompt: comparisonPrompt,
                maxTokens: 64
            )
            if let interruption = comparisonResult.interruption {
                var states = strategyStates[strategy] ?? [:]
                states[.none] = disabledResult.state
                states[comparisonEffort] = .failed
                strategyStates[strategy] = states
                return ReasoningProbeResult(
                    selectedStrategy: selectedStrategy,
                    selectedDisabledStrategy: selectedDisabledStrategy,
                    levels: selectedStrategy.flatMap { strategyStates[$0] } ?? [:],
                    strategyStates: strategyStates,
                    interruption: interruption
                )
            }

            var disabledState = disabledResult.state
            var comparisonState = comparisonResult.state
            if disabledState == .accepted,
               disabledResult.evidence.echoedRequestedEffort
                || disabledResult.evidence.echoedDisabledState {
                disabledState = .supported
            }
            if comparisonState == .accepted,
               comparisonResult.evidence.echoedRequestedEffort {
                comparisonState = .supported
            }
            if disabledResult.state == .accepted,
               comparisonResult.state == .accepted,
               !disabledResult.evidence.hasReasoningOutput,
               comparisonResult.evidence.hasReasoningOutput {
                disabledState = .supported
                comparisonState = .supported
            }

            var states = strategyStates[strategy] ?? [:]
            states[.none] = disabledState
            if states[comparisonEffort] == nil
                || states[comparisonEffort] == .unknown
                || states[comparisonEffort] == .failed
                || comparisonState == .supported {
                states[comparisonEffort] = comparisonState
            }
            strategyStates[strategy] = states
            disabledStates.append(disabledState)

            if selectedDisabledStrategy == nil, disabledState == .supported {
                selectedDisabledStrategy = strategy
            }
            if selectedStrategy == nil, comparisonState == .supported {
                selectedStrategy = strategy
            }
        }

        var levels = selectedStrategy.flatMap { strategyStates[$0] } ?? [:]
        levels[.none] = aggregateDisabledProbeState(disabledStates)
        return ReasoningProbeResult(
            selectedStrategy: selectedStrategy,
            selectedDisabledStrategy: selectedDisabledStrategy,
            levels: levels,
            strategyStates: strategyStates
        )
    }

    private func probeReasoningRequest(
        configuration: APIConfiguration,
        apiKey: String,
        useDashScopeMultimodalEndpoint: Bool,
        effort: ReasoningEffort,
        resolvedRequest: ResolvedReasoningRequest,
        prompt: String,
        maxTokens: Int
    ) async -> ReasoningRequestProbeResult {
        do {
            var request = try makeCapabilityRequest(
                configuration: configuration,
                apiKey: apiKey,
                useDashScopeMultimodalEndpoint: useDashScopeMultimodalEndpoint
            )
            request.httpBody = try JSONSerialization.data(
                withJSONObject: reasoningEffortProbeBody(
                    configuration: configuration,
                    reasoningRequest: resolvedRequest,
                    useDashScopeMultimodalEndpoint: useDashScopeMultimodalEndpoint,
                    prompt: prompt,
                    maxTokens: maxTokens
                )
            )
            let data = try await performProbeRequest(
                request,
                protocolMode: configuration.protocolMode,
                capabilityRejectionKeywords: Self.reasoningRejectionKeywords
            )
            return ReasoningRequestProbeResult(
                state: .accepted,
                evidence: reasoningResponseEvidence(
                    data,
                    expectedEffort: effort,
                    resolvedRequest: resolvedRequest
                )
            )
        } catch let APIError.httpStatus(code, body) {
            let rejected = explicitCapabilityRejection(
                statusCode: code,
                body: body,
                keywords: Self.reasoningRejectionKeywords
            )
            if rejected || Self.parameterRejectionStatusCodes.contains(code) {
                return ReasoningRequestProbeResult(state: rejected ? .unsupported : .failed)
            }
            return ReasoningRequestProbeResult(
                state: .failed,
                interruption: ProbeInterruption(
                    statusCode: code,
                    details: probeFailureDetails(statusCode: code, body: body)
                )
            )
        } catch let APIError.providerError(error) {
            if error.category == .invalidRequest {
                return ReasoningRequestProbeResult(
                    state: containsCapabilityKeyword(
                        error.details,
                        keywords: Self.reasoningRejectionKeywords
                    ) ? .unsupported : .failed
                )
            }
            return ReasoningRequestProbeResult(
                state: .failed,
                interruption: ProbeInterruption(
                    statusCode: nil,
                    details: probeFailureDetails(error: APIError.providerError(error))
                )
            )
        } catch {
            return ReasoningRequestProbeResult(
                state: .failed,
                interruption: ProbeInterruption(
                    statusCode: nil,
                    details: probeFailureDetails(error: error)
                )
            )
        }
    }

    private func aggregateDisabledProbeState(
        _ states: [ModelCapabilityProbeState]
    ) -> ModelCapabilityProbeState? {
        if states.contains(.supported) { return .supported }
        if states.contains(.accepted) { return .accepted }
        if !states.isEmpty, states.allSatisfy({ $0 == .unsupported }) { return .unsupported }
        if states.contains(.failed) { return .failed }
        return states.first
    }

    /// HTTP 2xx 只证明接口接收了字段，不证明中转站实际执行了对应档位。
    /// 只有出现选择性拒绝、响应回显档位，或开关前后有明确推理证据差异时，
    /// 才把 accepted 提升为 supported。
    private func resolvedReasoningProbeStates(
        strategy: ReasoningRequestStrategy,
        states: [ReasoningEffort: ModelCapabilityProbeState],
        responseEvidence: [ReasoningEffort: ReasoningResponseEvidence]
    ) -> [ReasoningEffort: ModelCapabilityProbeState] {
        var resolved = states
        let acceptedEfforts = states.compactMap { effort, state in
            state == .accepted ? effort : nil
        }

        if states.values.contains(.unsupported) {
            for effort in acceptedEfforts {
                resolved[effort] = .supported
            }
            return resolved
        }

        for effort in acceptedEfforts where responseEvidence[effort]?.echoedRequestedEffort == true {
            resolved[effort] = .supported
        }

        if strategy.isBinaryReasoningToggle {
            let evidenceValues = acceptedEfforts.compactMap {
                responseEvidence[$0]?.hasReasoningOutput
            }
            if evidenceValues.contains(true), evidenceValues.contains(false) {
                for effort in acceptedEfforts {
                    resolved[effort] = .supported
                }
            }
        }

        return resolved
    }

    private func reasoningResponseEvidence(
        _ data: Data,
        expectedEffort: ReasoningEffort,
        resolvedRequest: ResolvedReasoningRequest
    ) -> ReasoningResponseEvidence {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            return ReasoningResponseEvidence()
        }

        let expectedValues = Set([
            expectedEffort.rawValue,
            resolvedRequest.rootReasoningEffort,
            resolvedRequest.reasoningObjectEffort,
            resolvedRequest.outputConfigEffort,
            resolvedRequest.geminiThinkingLevel
        ].compactMap { $0?.lowercased() })
        var evidence = ReasoningResponseEvidence()

        func inspect(_ value: Any) {
            if let dictionary = value as? [String: Any] {
                for (key, child) in dictionary {
                    let normalizedKey = key
                        .lowercased()
                        .replacingOccurrences(of: "_", with: "")
                        .replacingOccurrences(of: "-", with: "")

                    if normalizedKey == "reasoningtokens"
                        || normalizedKey == "thoughtstokencount" {
                        if let number = child as? NSNumber, number.intValue > 0 {
                            evidence.hasReasoningOutput = true
                        }
                    } else if normalizedKey == "reasoningcontent" {
                        if let text = child as? String,
                           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            evidence.hasReasoningOutput = true
                        }
                    } else if normalizedKey == "thought",
                              let flag = child as? Bool,
                              flag {
                        evidence.hasReasoningOutput = true
                    } else if normalizedKey == "type",
                              let type = child as? String,
                              ["thinking", "reasoning"].contains(type.lowercased()) {
                        evidence.hasReasoningOutput = true
                    }

                    if normalizedKey == "reasoningeffort"
                        || normalizedKey == "appliedreasoningeffort"
                        || normalizedKey == "thinkinglevel"
                        || normalizedKey == "appliedthinkinglevel",
                       let value = child as? String,
                       expectedValues.contains(value.lowercased()) {
                        evidence.echoedRequestedEffort = true
                    }

                    if expectedEffort == .none {
                        if normalizedKey == "enablethinking",
                           let flag = child as? Bool,
                           !flag {
                            evidence.echoedDisabledState = true
                        } else if normalizedKey == "type",
                                  let type = child as? String,
                                  type.lowercased() == "disabled" {
                            evidence.echoedDisabledState = true
                        } else if normalizedKey == "thinkingbudget",
                                  let number = child as? NSNumber,
                                  number.intValue == 0 {
                            evidence.echoedDisabledState = true
                        }
                    }

                    inspect(child)
                }
            } else if let array = value as? [Any] {
                for child in array {
                    inspect(child)
                }
            }
        }

        inspect(object)
        return evidence
    }

    private func makeCapabilityRequest(
        configuration: APIConfiguration,
        apiKey: String,
        useDashScopeMultimodalEndpoint: Bool = false
    ) throws -> URLRequest {
        if useDashScopeMultimodalEndpoint {
            return try makeDashScopeMultimodalRequest(configuration: configuration, apiKey: apiKey)
        }
        return try makeRequest(configuration: configuration, apiKey: apiKey)
    }

    private func preferredDashScopeMultimodalEndpoint(for configuration: APIConfiguration) -> Bool {
        configuration.resolvedDashScopeEndpointKind().usesMultimodalEndpoint
    }

    private func makeDashScopeMultimodalRequest(
        configuration: APIConfiguration,
        apiKey: String
    ) throws -> URLRequest {
        var base = configuration.baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else {
            throw APIError.invalidBaseURL
        }
        if let range = base.range(of: "/compatible-mode/v1", options: [.caseInsensitive, .backwards]) {
            base = String(base[..<range.lowerBound])
        }
        if base.lowercased().hasSuffix("/api/v1") {
            base.removeLast("/api/v1".count)
        }
        if let range = base.range(of: "/api/v1/services/aigc/", options: [.caseInsensitive, .backwards]) {
            base = String(base[..<range.lowerBound])
        }
        guard let url = URL(string: base + "/api/v1/services/aigc/multimodal-generation/generation") else {
            throw APIError.invalidBaseURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func imageProbeBody(
        configuration: APIConfiguration,
        requestStrategy: ImageInputRequestStrategy?,
        reasoningRequest: ResolvedReasoningRequest?
    ) -> [String: Any] {
        // 32×32 纯白 PNG。部分多模态服务会在进入模型前拒绝 1×1 图片，导致把“尺寸不合规”误判成“不支持图片”。
        let base64 = "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAAAXNSR0IArs4c6QAAADhlWElmTU0AKgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAAqACAAQAAAABAAAAIKADAAQAAAABAAAAIAAAAACPTkDJAAAAMklEQVRYCe3QQQ0AAAgDMcC/ZyCY4NMZuKXZu3hcPbYv7QABAgQIECBAgAABAgQIECAwTYgEPPLfXt8AAAAASUVORK5CYII="
        let dataURL = "data:image/png;base64,\(base64)"
        switch requestStrategy {
        case .openAIResponsesInputImage:
            var body: [String: Any] = [
                "model": configuration.model,
                "input": [[
                    "role": "user",
                    "content": [
                        ["type": "input_text", "text": "Reply OK."],
                        ["type": "input_image", "image_url": dataURL]
                    ]
                ]],
                "max_output_tokens": 16,
                "stream": false,
                "store": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .openAIChatImageURL:
            var body: [String: Any] = [
                "model": configuration.model,
                "messages": [[
                    "role": "user",
                    "content": [
                        ["type": "text", "text": "Reply OK."],
                        ["type": "image_url", "image_url": ["url": dataURL]]
                    ]
                ]],
                "max_tokens": 16,
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .anthropicImageSource:
            var body: [String: Any] = [
                "model": configuration.model,
                "max_tokens": 16,
                "messages": [[
                    "role": "user",
                    "content": [
                        ["type": "text", "text": "Reply OK."],
                        [
                            "type": "image",
                            "source": ["type": "base64", "media_type": "image/png", "data": base64]
                        ]
                    ]
                ]],
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .geminiInlineData:
            var body: [String: Any] = [
                "contents": [[
                    "role": "user",
                    "parts": [
                        ["text": "Reply OK."],
                        ["inline_data": ["mime_type": "image/png", "data": base64]]
                    ]
                ]],
                "generationConfig": ["maxOutputTokens": 16]
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .dashScopeNativeImage:
            var body: [String: Any] = [
                "model": configuration.model,
                "input": ["messages": [[
                    "role": "user",
                    "content": [["image": dataURL], ["text": "Reply OK."]]
                ]]],
                "parameters": [
                    "result_format": "message",
                    "max_tokens": 16
                ]
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .none:
            return [:]
        }
    }

    /// 普通参数探测当前不会传入思考档位；保留这个入口仅用于旧调用路径，且只在精确表命中时发送。
    private func applyReasoningEffort(
        _ effort: ReasoningEffort?,
        to body: inout [String: Any],
        configuration: APIConfiguration
    ) {
        guard let effort,
              let request = configuration.reasoningRequestCatalogEntry?.resolvedRequest(for: effort) else {
            return
        }
        request.applying(to: &body, protocolMode: configuration.protocolMode)
    }

    private func applyGeminiReasoningEffort(
        _ effort: ReasoningEffort?,
        to generationConfig: inout [String: Any]
    ) {
        guard let effort else {
            return
        }
        if effort == .none || effort == .auto {
            generationConfig["thinkingConfig"] = ["thinkingBudget": effort == .none ? 0 : -1]
        }
    }

    private func webSearchProbeBody(
        configuration: APIConfiguration,
        strategy: NativeWebSearchStrategy,
        reasoningRequest: ResolvedReasoningRequest?,
        useDashScopeMultimodalEndpoint: Bool
    ) -> [String: Any] {
        switch strategy {
        case .responsesWebSearch:
            var body: [String: Any] = [
                "model": configuration.model,
                "input": "Use web search to find the latest headline on OpenAI News and include the source URL.",
                "tools": [["type": "web_search"]],
                "tool_choice": "required",
                "max_output_tokens": 64,
                "stream": false,
                "store": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .responsesWebSearchPreview:
            var body: [String: Any] = [
                "model": configuration.model,
                "input": "Use web search to find the latest headline on OpenAI News and include the source URL.",
                "tools": [["type": "web_search_preview"]],
                "tool_choice": "required",
                "max_output_tokens": 64,
                "stream": false,
                "store": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .responsesWebSearchPreview20250311:
            var body: [String: Any] = [
                "model": configuration.model,
                "input": "Use web search to find the latest headline on OpenAI News and include the source URL.",
                "tools": [["type": "web_search_preview_2025_03_11"]],
                "tool_choice": "required",
                "max_output_tokens": 64,
                "stream": false,
                "store": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .chatCompletionsWebSearchOptions:
            var body: [String: Any] = [
                "model": configuration.model,
                "messages": [["role": "user", "content": "Find the latest headline on OpenAI News and include the source URL."]],
                "web_search_options": [:],
                "max_tokens": 64,
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .chatCompletionsEnableSearch:
            var body: [String: Any] = [
                "model": configuration.model,
                "messages": [["role": "user", "content": "Find the latest headline on OpenAI News and include the source URL."]],
                "enable_search": true,
                "max_tokens": 64,
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .chatCompletionsEnableWebSearch:
            var body: [String: Any] = [
                "model": configuration.model,
                "messages": [["role": "user", "content": "Find the latest headline on OpenAI News and include the source URL."]],
                "enable_web_search": true,
                "max_tokens": 64,
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .chatCompletionsWebSearchBoolean:
            var body: [String: Any] = [
                "model": configuration.model,
                "messages": [["role": "user", "content": "Find the latest headline on OpenAI News and include the source URL."]],
                "web_search": true,
                "max_tokens": 64,
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .chatCompletionsWebSearchTool:
            var body: [String: Any] = [
                "model": configuration.model,
                "messages": [["role": "user", "content": "Find the latest headline on OpenAI News and include the source URL."]],
                "tools": [["type": "web_search"]],
                "tool_choice": "auto",
                "max_tokens": 64,
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .chatCompletionsBaichuanWebSearchTool:
            var body: [String: Any] = [
                "model": configuration.model,
                "messages": [["role": "user", "content": "Find the latest headline on OpenAI News and include the source URL."]],
                "tools": [[
                    "type": "web_search",
                    "web_search": [
                        "enable": true,
                        "search_mode": "performance_first"
                    ]
                ]],
                "tool_choice": "auto",
                "max_tokens": 64,
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .chatCompletionsHunyuanEnhancement, .chatCompletionsWebSearchOptionsEnable,
             .chatCompletionsWebSearchObject, .chatCompletionsOpenRouterWebPlugin:
            var body: [String: Any] = [
                "model": configuration.model,
                "messages": [["role": "user", "content": "Find the latest headline on OpenAI News and include the source URL."]],
                "max_tokens": 64,
                "stream": false
            ]
            switch strategy {
            case .chatCompletionsHunyuanEnhancement:
                body["enable_enhancement"] = true
            case .chatCompletionsWebSearchOptionsEnable:
                body["web_search_options"] = ["enable": true]
            case .chatCompletionsWebSearchObject:
                body["web_search"] = ["enable": true]
            default:
                body["plugins"] = [["id": "web"]]
            }
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .chatCompletionsOpenRouterWebSearchTool:
            var body: [String: Any] = [
                "model": configuration.model,
                "messages": [["role": "user", "content": "Find the latest headline on OpenAI News and include the source URL."]],
                "tools": [["type": "openrouter:web_search"]],
                "tool_choice": "auto",
                "max_tokens": 64,
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .chatCompletionsGLMWebSearchTool:
            var body: [String: Any] = [
                "model": configuration.model,
                "messages": [["role": "user", "content": "Find the latest headline on OpenAI News and include the source URL."]],
                "tools": [[
                    "type": "web_search",
                    "web_search": [
                        "enable": true,
                        "search_engine": "search_pro",
                        "search_result": true
                    ]
                ]],
                "tool_choice": "auto",
                "max_tokens": 64,
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .anthropicWebSearchTool, .anthropicWebSearchTool20260209:
            var body: [String: Any] = [
                "model": configuration.model,
                "max_tokens": 64,
                "messages": [["role": "user", "content": "Find the latest headline on OpenAI News and include the source URL."]],
                "tools": [[
                    "type": strategy == .anthropicWebSearchTool20260209 ? "web_search_20260209" : "web_search_20250305",
                    "name": "web_search",
                    "max_uses": 2
                ]],
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .anthropicCompatibleWebSearchTool:
            var body: [String: Any] = [
                "model": configuration.model,
                "max_tokens": 64,
                "messages": [["role": "user", "content": "Find the latest headline on OpenAI News and include the source URL."]],
                "tools": [[
                    "type": "web_search_20250305",
                    "name": "web_search"
                ]],
                "stream": false
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .geminiGoogleSearch:
            var body: [String: Any] = [
                "contents": [["role": "user", "parts": [["text": "Find the latest headline on OpenAI News and include the source URL."]]]],
                "tools": [["google_search": [:]]],
                "generationConfig": ["maxOutputTokens": 64]
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .geminiGoogleSearchCamelCase:
            var body: [String: Any] = [
                "contents": [["role": "user", "parts": [["text": "Find the latest headline on OpenAI News and include the source URL."]]]],
                "tools": [["googleSearch": [:]]],
                "generationConfig": ["maxOutputTokens": 64]
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .geminiGoogleSearchRetrieval:
            var body: [String: Any] = [
                "contents": [["role": "user", "parts": [["text": "Find the latest headline on OpenAI News and include the source URL."]]]],
                "tools": [["google_search_retrieval": [:]]],
                "generationConfig": ["maxOutputTokens": 64]
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .geminiGoogleSearchRetrievalCamelCase:
            var body: [String: Any] = [
                "contents": [["role": "user", "parts": [["text": "Find the latest headline on OpenAI News and include the source URL."]]]],
                "tools": [["googleSearchRetrieval": [:]]],
                "generationConfig": ["maxOutputTokens": 64]
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .dashScopeEnableSearch:
            var body: [String: Any] = [
                "model": configuration.model,
                "input": ["messages": [[
                    "role": "user",
                    "content": dashScopeProbeContent(
                        "Find the latest headline on OpenAI News and include the source URL.",
                        multimodal: useDashScopeMultimodalEndpoint
                    )
                ]]],
                "parameters": [
                    "result_format": "message",
                    "enable_search": true,
                    "max_tokens": 64
                ]
            ]
            reasoningRequest?.applying(to: &body, protocolMode: configuration.protocolMode)
            return body
        case .unavailable:
            return [:]
        }
    }

    private func reasoningEffortProbeBody(
        configuration: APIConfiguration,
        reasoningRequest: ResolvedReasoningRequest,
        useDashScopeMultimodalEndpoint: Bool,
        prompt: String,
        maxTokens: Int
    ) -> [String: Any] {
        // 百川要求 thinking.budget_tokens >= 1024 且严格小于 max_tokens。
        // 探测提示词通常只需很小的输出上限，因此在携带预算字段时单独抬高探测上限。
        let effectiveMaxTokens = max(
            maxTokens,
            reasoningRequest.thinkingBudgetTokens.map { $0 + 1 } ?? maxTokens
        )
        var body: [String: Any]
        switch configuration.protocolMode {
        case .responses:
            body = [
                "model": configuration.model,
                "input": prompt,
                "max_output_tokens": effectiveMaxTokens,
                "stream": false,
                "store": false
            ]
        case .chatCompletions:
            body = [
                "model": configuration.model,
                "messages": [["role": "user", "content": prompt]],
                "max_tokens": effectiveMaxTokens,
                "stream": false
            ]
        case .anthropicMessages:
            body = [
                "model": configuration.model,
                "max_tokens": effectiveMaxTokens,
                "messages": [["role": "user", "content": prompt]],
                "stream": false
            ]
        case .geminiGenerateContent:
            body = [
                "contents": [[
                    "role": "user",
                    "parts": [["text": prompt]]
                ]],
                "generationConfig": ["maxOutputTokens": effectiveMaxTokens]
            ]
        case .dashScopeChat, .dashScopeMultimodalChat:
            body = [
                "model": configuration.model,
                "input": ["messages": [[
                    "role": "user",
                    "content": dashScopeProbeContent(
                        prompt,
                        multimodal: useDashScopeMultimodalEndpoint
                    )
                ]]],
                "parameters": ["result_format": "message", "max_tokens": effectiveMaxTokens]
            ]
        case .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            body = [:]
        }
        reasoningRequest.applying(to: &body, protocolMode: configuration.protocolMode)
        return body
    }

    private func explicitCapabilityRejection(
        statusCode: Int,
        body: String,
        keywords: [String]
    ) -> Bool {
        guard Self.parameterAttributionStatusCodes.contains(statusCode),
              containsCapabilityKeyword(body, keywords: keywords) else {
            return false
        }
        let normalized = body.lowercased()
        guard statusCode == 500 else {
            return true
        }

        // 500 默认仍按瞬态服务故障处理。只有正文同时点名能力字段并明确表达
        // “未知/非法/不支持”时，才把兼容网关的 500 当成字段拒绝。
        return [
            "unsupported", "not support", "does not support", "unknown parameter",
            "unknown field", "unrecognized", "invalid parameter", "invalid argument",
            "invalid_argument", "不支持", "未知参数", "未知字段", "参数无效", "参数错误"
        ].contains { normalized.contains($0) }
    }

    private func containsCapabilityKeyword(
        _ body: String,
        keywords: [String]
    ) -> Bool {
        let normalized = body.lowercased()
        return keywords.contains { normalized.contains($0.lowercased()) }
    }

    private func probeFailureDetails(statusCode: Int, body: String) -> String {
        let snippet = trimmedSnippet(body)
        guard snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return snippet
        }
        return APIError.httpStatus(statusCode, "").errorDescription
            ?? "HTTP \(statusCode)"
    }

    private func probeFailureDetails(error: Error) -> String {
        if let apiError = error as? APIError {
            return trimmedSnippet(
                apiError.errorDetails
                    ?? apiError.errorDescription
                    ?? apiError.localizedDescription
            )
        }
        return trimmedSnippet(error.localizedDescription)
    }

    /// 探测请求的统一瞬态重试层。每次探测最多额外重试五次，
    /// 每次固定等待 0.51 秒，整轮最长额外等待约 2.55 秒。
    private func performProbeRequest(
        _ request: URLRequest,
        protocolMode: APIProtocolMode? = nil,
        parameterCandidates: Set<ModelParameter> = [],
        capabilityRejectionKeywords: [String] = []
    ) async throws -> Data {
        var retryCount = 0

        while true {
            try Task.checkCancellation()

            do {
                let (data, response) = try await ProviderNetwork.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw APIError.invalidResponse
                }

                if (200..<300).contains(httpResponse.statusCode) {
                    // DashScope 可能用 HTTP 200 承载真实的业务错误；不能把限流、
                    // 参数错误或服务异常误记成探测成功。
                    if protocolMode?.isDashScopeNativeChat == true,
                       let embeddedError = DashScopeEmbeddedErrorParser.error(from: data) {
                        guard Self.isTransientProbeAPIError(embeddedError),
                              retryCount < Self.maxTransientRequestRetries else {
                            throw embeddedError
                        }

                        retryCount += 1
                        try await Self.sleepForRetry(Self.transientRetryDelay)
                        continue
                    }
                    return data
                }

                let body = String(data: data, encoding: .utf8) ?? ""

                // 某些兼容网关会把明确的参数拒绝包装成 HTTP 500。
                // 能归因到具体字段时直接交给上层剔除，不能先把它当瞬态错误重放。
                if let protocolMode,
                   Self.parameterAttributionStatusCodes.contains(httpResponse.statusCode),
                   !ParameterErrorParser.rejectedParameters(
                       in: body,
                       protocolMode: protocolMode
                   ).intersection(parameterCandidates).isEmpty {
                    throw APIError.httpStatus(httpResponse.statusCode, body)
                }

                if !capabilityRejectionKeywords.isEmpty,
                   explicitCapabilityRejection(
                       statusCode: httpResponse.statusCode,
                       body: body,
                       keywords: capabilityRejectionKeywords
                   ) {
                    throw APIError.httpStatus(httpResponse.statusCode, body)
                }

                guard Self.isTransientProbeStatus(httpResponse.statusCode),
                      retryCount < Self.maxTransientRequestRetries else {
                    throw APIError.httpStatus(httpResponse.statusCode, body)
                }

                retryCount += 1
                try await Self.sleepForRetry(Self.transientRetryDelay)
            } catch {
                try Task.checkCancellation()

                if error is APIError {
                    throw error
                }
                guard Self.isRetryableTransportError(error),
                      retryCount < Self.maxTransientRequestRetries else {
                    throw error
                }

                retryCount += 1
                try await Self.sleepForRetry(Self.transientRetryDelay)
            }
        }
    }

    private static func isTransientProbeStatus(_ statusCode: Int) -> Bool {
        switch statusCode {
        case 408, 409, 423, 424, 425, 429,
             500, 502, 503, 504,
             520...530,
             598, 599:
            return true
        default:
            return false
        }
    }

    private static func isTransientProbeAPIError(_ error: APIError) -> Bool {
        guard case let .providerError(providerError) = error else {
            return false
        }
        switch providerError.category {
        case .requestTimeout, .rateLimited, .serviceUnavailable:
            return true
        case .invalidRequest, .authentication, .permissionDenied, .notFound,
             .quotaOrBilling, .contentRejected, .unknown:
            let numericCode = providerError.code
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Int(numericCode).map(isTransientProbeStatus) ?? false
        }
    }

    private static func isRetryableTransportError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else {
            return false
        }

        switch URLError.Code(rawValue: nsError.code) {
        case .timedOut,
             .cannotFindHost,
             .cannotConnectToHost,
             .networkConnectionLost,
             .dnsLookupFailed,
             .resourceUnavailable,
             .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    private static func sleepForRetry(_ delay: TimeInterval) async throws {
        let nanoseconds = UInt64(max(0, delay) * 1_000_000_000)
        try await Task.sleep(nanoseconds: nanoseconds)
    }

    private func containsWebSearchEvidence(_ data: Data) -> Bool {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let usage = root["usage"] as? [String: Any],
           let plugins = usage["plugins"] as? [String: Any],
           let search = plugins["search"] as? [String: Any] {
            if let count = search["count"] as? NSNumber, count.intValue > 0 {
                return true
            }
            if let strategy = search["strategy"] as? String,
               !strategy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
        }
        guard let text = String(data: data, encoding: .utf8)?.lowercased() else {
            return false
        }
        return [
            "web_search_call", "url_citation", "groundingmetadata", "grounding_metadata",
            "groundingchunks", "grounding_chunks", "groundingsupports", "grounding_supports",
            "searchentrypoint", "search_entry_point", "websearchqueries", "web_search_queries",
            "search_info", "search_results", "search_result", "server_tool_use",
            "web_search_tool_result", "citations"
        ].contains { text.contains($0) }
    }

    private func makeRequest(configuration: APIConfiguration, apiKey: String) throws -> URLRequest {
        switch configuration.protocolMode {
        case .responses:
            return try transport.makeOpenAIRequest(
                configuration: configuration,
                apiKey: apiKey,
                path: APIProtocolMode.responses.path
            )
        case .chatCompletions:
            return try transport.makeOpenAIRequest(
                configuration: configuration,
                apiKey: apiKey,
                path: APIProtocolMode.chatCompletions.path
            )
        case .anthropicMessages:
            return try makeAnthropicRequest(configuration: configuration, apiKey: apiKey)
        case .geminiGenerateContent:
            return try makeGeminiRequest(configuration: configuration, apiKey: apiKey)
        case .dashScopeChat, .dashScopeMultimodalChat:
            return try makeDashScopeRequest(configuration: configuration, apiKey: apiKey)
        case .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            throw APIError.unsupportedFeature("生图接口不探测文本生成参数。")
        }
    }

    private func makeAnthropicRequest(configuration: APIConfiguration, apiKey: String) throws -> URLRequest {
        let base = configuration.baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else {
            throw APIError.invalidBaseURL
        }
        let url: URL?
        if base.hasSuffix("/v1/messages") || base.hasSuffix("/messages") {
            url = URL(string: base)
        } else if base.hasSuffix("/v1") {
            url = URL(string: base + "/messages")
        } else {
            url = URL(string: base + "/v1/messages")
        }
        guard let url else {
            throw APIError.invalidBaseURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        if url.host?.lowercased().hasSuffix("anthropic.com") != true {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func makeDashScopeRequest(configuration: APIConfiguration, apiKey: String) throws -> URLRequest {
        var base = configuration.baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else {
            throw APIError.invalidBaseURL
        }
        if let range = base.range(of: "/compatible-mode/v1", options: [.caseInsensitive, .backwards]) {
            base = String(base[..<range.lowerBound])
        }
        if base.lowercased().hasSuffix("/api/v1") {
            base.removeLast("/api/v1".count)
        }
        if let range = base.range(of: "/api/v1/services/aigc/", options: [.caseInsensitive, .backwards]) {
            base = String(base[..<range.lowerBound])
        }
        guard let url = URL(string: base + configuration.protocolMode.path) else {
            throw APIError.invalidBaseURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func makeGeminiRequest(configuration: APIConfiguration, apiKey: String) throws -> URLRequest {
        guard let url = geminiEndpointURL(configuration: configuration) else {
            throw APIError.invalidBaseURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private func geminiEndpointURL(configuration: APIConfiguration) -> URL? {
        guard let prefix = GeminiEndpointURLPolicy.versionedBaseURL(for: configuration) else {
            return nil
        }

        let modelID = normalizedGeminiModelID(configuration.model)
        let model = modelID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? modelID
        return URL(string: "\(prefix)/models/\(model):generateContent")
    }

    private func normalizedGeminiModelID(_ model: String) -> String {
        var trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.lowercased().hasPrefix("models/") {
            trimmed = String(trimmed.dropFirst("models/".count))
        }
        return trimmed
    }

    private func makeBody(
        configuration: APIConfiguration,
        parameters: Set<ModelParameter>,
        reasoningEffort: ReasoningEffort?,
        useDashScopeMultimodalEndpoint: Bool
    ) throws -> Data {
        switch configuration.protocolMode {
        case .responses:
            return try JSONSerialization.data(withJSONObject: responsesBody(
                configuration: configuration,
                parameters: parameters,
                reasoningEffort: reasoningEffort
            ))
        case .chatCompletions:
            return try JSONSerialization.data(withJSONObject: chatCompletionsBody(
                configuration: configuration,
                parameters: parameters,
                reasoningEffort: reasoningEffort
            ))
        case .anthropicMessages:
            return try JSONSerialization.data(withJSONObject: anthropicBody(configuration: configuration, parameters: parameters))
        case .geminiGenerateContent:
            return try JSONSerialization.data(withJSONObject: geminiBody(
                configuration: configuration,
                parameters: parameters,
                reasoningEffort: reasoningEffort
            ))
        case .dashScopeChat, .dashScopeMultimodalChat:
            return try JSONSerialization.data(withJSONObject: dashScopeBody(
                configuration: configuration,
                parameters: parameters,
                useMultimodalEndpoint: useDashScopeMultimodalEndpoint
            ))
        case .imageGenerations, .geminiImageGeneration, .dashScopeQwenImage, .dashScopeImage:
            throw APIError.unsupportedFeature("生图接口不探测文本生成参数。")
        }
    }

    private func responsesBody(
        configuration: APIConfiguration,
        parameters: Set<ModelParameter>,
        reasoningEffort: ReasoningEffort?
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": configuration.model,
            "input": "hi",
            "stream": false,
            "store": false
        ]
        addOpenAIParameters(parameters, to: &body, maxTokensKey: "max_output_tokens")
        applyReasoningEffort(reasoningEffort, to: &body, configuration: configuration)
        return body
    }

    private func chatCompletionsBody(
        configuration: APIConfiguration,
        parameters: Set<ModelParameter>,
        reasoningEffort: ReasoningEffort?
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": configuration.model,
            "messages": [
                ["role": "user", "content": "hi"]
            ],
            "stream": false
        ]

        addOpenAIParameters(
            parameters,
            to: &body,
            maxTokensKey: configuration.chatCompletionsOutputTokenField.rawValue
        )
        applyReasoningEffort(reasoningEffort, to: &body, configuration: configuration)
        return body
    }

    private func geminiBody(
        configuration: APIConfiguration,
        parameters: Set<ModelParameter>,
        reasoningEffort: ReasoningEffort?
    ) -> [String: Any] {
        var generationConfig: [String: Any] = [:]
        if parameters.contains(.temperature) {
            generationConfig["temperature"] = 0.7
        }
        if parameters.contains(.topP) {
            generationConfig["topP"] = 0.9
        }
        if parameters.contains(.topK) {
            generationConfig["topK"] = 40
        }
        if parameters.contains(.maxTokens) {
            generationConfig["maxOutputTokens"] = 16
        }
        applyGeminiReasoningEffort(reasoningEffort, to: &generationConfig)

        var body: [String: Any] = [
            "contents": [
                [
                    "role": "user",
                    "parts": [
                        ["text": "hi"]
                    ]
                ]
            ]
        ]
        if !generationConfig.isEmpty {
            body["generationConfig"] = generationConfig
        }
        return body
    }

    private func anthropicBody(configuration: APIConfiguration, parameters: Set<ModelParameter>) -> [String: Any] {
        var body: [String: Any] = [
            "model": configuration.model,
            "max_tokens": 16,
            "messages": [["role": "user", "content": "hi"]],
            "stream": false
        ]
        if parameters.contains(.temperature) { body["temperature"] = 0.7 }
        if parameters.contains(.topP) { body["top_p"] = 0.9 }
        if parameters.contains(.topK) { body["top_k"] = 40 }
        return body
    }

    private func dashScopeBody(
        configuration: APIConfiguration,
        parameters: Set<ModelParameter>,
        useMultimodalEndpoint: Bool
    ) -> [String: Any] {
        var dashScopeParameters: [String: Any] = ["result_format": "message"]
        if parameters.contains(.temperature) { dashScopeParameters["temperature"] = 0.7 }
        if parameters.contains(.topP) { dashScopeParameters["top_p"] = 0.9 }
        if parameters.contains(.topK) { dashScopeParameters["top_k"] = 40 }
        if parameters.contains(.maxTokens) { dashScopeParameters["max_tokens"] = 16 }
        return [
            "model": configuration.model,
            "input": ["messages": [[
                "role": "user",
                "content": dashScopeProbeContent("hi", multimodal: useMultimodalEndpoint)
            ]]],
            "parameters": dashScopeParameters
        ]
    }

    private func dashScopeProbeContent(_ text: String, multimodal: Bool) -> Any {
        multimodal ? [["text": text]] : text
    }

    private func addOpenAIParameters(
        _ parameters: Set<ModelParameter>,
        to body: inout [String: Any],
        maxTokensKey: String
    ) {
        if parameters.contains(.temperature) {
            body["temperature"] = 0.7
        }
        if parameters.contains(.topP) {
            body["top_p"] = 0.9
        }
        if parameters.contains(.topK) {
            body["top_k"] = 40
        }
        if parameters.contains(.minP) {
            body["min_p"] = 0.05
        }
        if parameters.contains(.maxTokens) {
            body[maxTokensKey] = 16
        }
        if parameters.contains(.frequencyPenalty) {
            body["frequency_penalty"] = 1
        }
        if parameters.contains(.presencePenalty) {
            body["presence_penalty"] = 1
        }
    }

    private func trimmedSnippet(_ body: String) -> String {
        let snippet = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard snippet.count > 2_000 else {
            return snippet
        }
        return String(snippet.prefix(2_000))
    }
}

/// 第 225 条"测试模型"的结果：成功，或失败加 HTTP 状态码（有的话）和服务商返回的原文。
struct ModelTestOutcome: Equatable, Sendable {
    var succeeded: Bool
    var statusCode: Int?
    var details: String?
}

private struct BaselineProbeResult: Sendable {
    var succeeded: Bool
    var statusCode: Int?
    var errorSnippet: String?

    init(succeeded: Bool, statusCode: Int? = nil, errorSnippet: String? = nil) {
        self.succeeded = succeeded
        self.statusCode = statusCode
        self.errorSnippet = errorSnippet
    }
}

private struct ReasoningResponseEvidence: Sendable {
    var hasReasoningOutput = false
    var echoedRequestedEffort = false
    var echoedDisabledState = false
}

private struct ReasoningRequestProbeResult: Sendable {
    var state: ModelCapabilityProbeState
    var evidence: ReasoningResponseEvidence
    var interruption: ProbeInterruption?

    init(
        state: ModelCapabilityProbeState,
        evidence: ReasoningResponseEvidence = ReasoningResponseEvidence(),
        interruption: ProbeInterruption? = nil
    ) {
        self.state = state
        self.evidence = evidence
        self.interruption = interruption
    }
}

private extension ReasoningRequestStrategy {
    var disableProbeComparisonEffort: ReasoningEffort? {
        switch self {
        case .openAIResponsesEffort,
             .openAIChatEffort,
             .openRouterChatReasoning,
             .thinkingTypeWithEffort,
             .anthropicOutputConfigEffort,
             .anthropicThinkingWithEffort:
            return .low
        case .qwenEnableThinking,
             .reasoningObjectEnabledToggle,
             .thinkingTypeToggle,
             .thinkingBudgetTokens,
             .dashScopeEnableThinking:
            return .on
        case .adaptiveThinking,
             .anthropicAdaptiveEffort,
             .geminiThinkingBudget:
            return .auto
        case .geminiThinkingLevel,
             .alwaysOnNoField:
            return nil
        }
    }

    var isBinaryReasoningToggle: Bool {
        switch self {
        case .qwenEnableThinking,
             .reasoningObjectEnabledToggle,
             .thinkingTypeToggle,
             .thinkingBudgetTokens,
             .adaptiveThinking,
             .geminiThinkingBudget,
             .dashScopeEnableThinking:
            return true
        case .openAIResponsesEffort,
             .openAIChatEffort,
             .openRouterChatReasoning,
             .thinkingTypeWithEffort,
             .anthropicOutputConfigEffort,
             .anthropicAdaptiveEffort,
             .anthropicThinkingWithEffort,
             .geminiThinkingLevel,
             .alwaysOnNoField:
            return false
        }
    }
}

struct ParameterProbeResult: Sendable {
    var key: ModelKey
    var supported: Set<ModelParameter>
    var unsupported: [ModelParameter: String]
    var lastErrorSnippet: String?
    var imageInput: ModelCapabilityProbeState?
    var reasoningRequestStrategy: ReasoningRequestStrategy?
    var reasoningDisabledRequestStrategy: ReasoningRequestStrategy?
    var reasoningStrategyProbeStates: [ReasoningRequestStrategy: [ReasoningEffort: ModelCapabilityProbeState]]
    var reasoningEffortLevels: [ReasoningEffort: ModelCapabilityProbeState]
    var successfulDashScopeEndpointKind: DashScopeGenerationEndpointKind?
    var baselineStatusCode: Int?
    var parameterStatusCode: Int?
    var parameterProbeCompleted: Bool
    var reasoningProbeCompleted: Bool?
    var baselineSucceeded: Bool

    init(
        key: ModelKey,
        supported: Set<ModelParameter> = [],
        unsupported: [ModelParameter: String] = [:],
        lastErrorSnippet: String? = nil,
        imageInput: ModelCapabilityProbeState? = nil,
        reasoningRequestStrategy: ReasoningRequestStrategy? = nil,
        reasoningDisabledRequestStrategy: ReasoningRequestStrategy? = nil,
        reasoningStrategyProbeStates: [ReasoningRequestStrategy: [ReasoningEffort: ModelCapabilityProbeState]] = [:],
        reasoningEffortLevels: [ReasoningEffort: ModelCapabilityProbeState] = [:],
        successfulDashScopeEndpointKind: DashScopeGenerationEndpointKind? = nil,
        baselineStatusCode: Int? = nil,
        parameterStatusCode: Int? = nil,
        parameterProbeCompleted: Bool = false,
        reasoningProbeCompleted: Bool? = nil,
        baselineSucceeded: Bool = false
    ) {
        self.key = key
        self.supported = supported
        self.unsupported = unsupported
        self.lastErrorSnippet = lastErrorSnippet
        self.imageInput = imageInput
        self.reasoningRequestStrategy = reasoningRequestStrategy
        self.reasoningDisabledRequestStrategy = reasoningDisabledRequestStrategy
        self.reasoningStrategyProbeStates = reasoningStrategyProbeStates
        self.reasoningEffortLevels = reasoningEffortLevels
        self.successfulDashScopeEndpointKind = successfulDashScopeEndpointKind
        self.baselineStatusCode = baselineStatusCode
        self.parameterStatusCode = parameterStatusCode
        self.parameterProbeCompleted = parameterProbeCompleted
        self.reasoningProbeCompleted = reasoningProbeCompleted
        self.baselineSucceeded = baselineSucceeded
    }
}

private struct ReasoningProbeResult: Sendable {
    var selectedStrategy: ReasoningRequestStrategy?
    var selectedDisabledStrategy: ReasoningRequestStrategy?
    var levels: [ReasoningEffort: ModelCapabilityProbeState]
    var strategyStates: [ReasoningRequestStrategy: [ReasoningEffort: ModelCapabilityProbeState]]
    var interruption: ProbeInterruption?

    init(
        selectedStrategy: ReasoningRequestStrategy? = nil,
        selectedDisabledStrategy: ReasoningRequestStrategy? = nil,
        levels: [ReasoningEffort: ModelCapabilityProbeState] = [:],
        strategyStates: [ReasoningRequestStrategy: [ReasoningEffort: ModelCapabilityProbeState]] = [:],
        interruption: ProbeInterruption? = nil
    ) {
        self.selectedStrategy = selectedStrategy
        self.selectedDisabledStrategy = selectedDisabledStrategy
        self.levels = levels
        self.strategyStates = strategyStates
        self.interruption = interruption
    }
}

private struct ProbeInterruption: Sendable {
    var statusCode: Int?
    var details: String
}

private struct CapabilityProbeAttemptResult: Sendable {
    var state: ModelCapabilityProbeState
    var interruption: ProbeInterruption?

    init(
        state: ModelCapabilityProbeState,
        interruption: ProbeInterruption? = nil
    ) {
        self.state = state
        self.interruption = interruption
    }
}

enum NativeWebSearchProbeScope: Sendable {
    case quick
    case all
}

struct NativeWebSearchDetectionResult: Sendable {
    var selectedStrategy: NativeWebSearchStrategy?
    var selectedState: ModelCapabilityProbeState
    var states: [NativeWebSearchStrategy: ModelCapabilityProbeState]
    var probeCompleted: Bool

    init(
        selectedStrategy: NativeWebSearchStrategy? = nil,
        selectedState: ModelCapabilityProbeState = .unsupported,
        states: [NativeWebSearchStrategy: ModelCapabilityProbeState] = [:],
        probeCompleted: Bool = false
    ) {
        self.selectedStrategy = selectedStrategy
        self.selectedState = selectedState
        self.states = states
        self.probeCompleted = probeCompleted
    }
}
