import Foundation

// 上下文长度、输出上限的内置表和按名字推断（第 207 条第二轮从 AppSettings.swift 原样搬来）。
extension APIConfiguration {
    static func dashScopeEndpointCatalogMetadata(
        for model: String,
        endpointKind: DashScopeGenerationEndpointKind
    ) -> DiscoveredModelMetadata {
        let catalog: [String: ContextCatalogEntry]
        switch endpointKind {
        case .text:
            catalog = dashScopeTextEndpointContextCatalog
        case .multimodal:
            catalog = dashScopeMultimodalEndpointContextCatalog
        case .unknown:
            return DiscoveredModelMetadata()
        }

        let key = normalizedCatalogModelID(model)
        if let entry = catalog[key] {
            return entry.metadata(source: .endpointCatalog)
        }
        return DiscoveredModelMetadata()
    }

    private static let dashScopeTextEndpointContextCatalog: [String: ContextCatalogEntry] = {
        var catalog: [String: ContextCatalogEntry] = [:]
        func add(_ keys: [String], context: Int, output: Int? = nil) {
            let entry = ContextCatalogEntry(
                contextWindowTokens: context,
                outputTokenLimit: output
            )
            for key in keys {
                catalog[normalizedCatalogModelID(key)] = entry
            }
        }

        add(
            [
                "qwen3.8-max", "qwen3.8-max-preview",
                "qwen3.7-max", "qwen3.7-max-preview",
                "qwen3.7-max-2026-06-08", "qwen3.7-max-2026-05-20",
                "qwen3.7-max-2026-05-17",
                "qwen3.7-plus", "qwen3.7-plus-2026-05-26",
                "qwen3.7-flash", "qwen3.7-flash-2026-07-15",
                "qwen3.6-plus", "qwen3.6-plus-2026-04-02",
                "qwen3.6-flash", "qwen3.6-flash-2026-04-16",
                "qwen3.5-plus", "qwen3.5-plus-2026-02-15",
                "qwen3.5-flash", "qwen3.5-flash-2026-02-23",
                "qwen3-coder-plus", "qwen3-coder-plus-2025-09-23",
                "qwen3-coder-plus-2025-07-22",
                "qwen3-coder-flash", "qwen3-coder-flash-2025-07-28",
                "qwen-plus", "qwen-flash"
            ],
            context: 1_000_000
        )
        add(
            ["qwen3.7-flash", "qwen3.7-flash-2026-07-15"],
            context: 1_000_000,
            output: 131_072
        )
        // 第 261 条（11-24 按阿里云百炼官方 qwen4-max 页）：上下文 1,000,000，输出 131,072（思考模式 262,144，取小的）。
        add(
            ["qwen4-max", "qwen3.8-max"],
            context: 1_000_000,
            output: 131_072
        )
        add(
            [
                "qwen3.6-max-preview",
                "qwen3.5-397b-a17b", "qwen3.5-122b-a10b",
                "qwen3.5-35b-a3b", "qwen3.5-27b",
                "qwen3-max", "qwen3-max-preview",
                "qwen3-max-2026-01-23", "qwen3-max-2025-09-23",
                "qwen3-coder-next", "qwen3-coder-480b-a35b-instruct",
                "qwen3-coder-30b-a3b-instruct"
            ],
            context: 262_144
        )
        add(
            [
                "qwen3-235b-a22b", "qwen3-235b-a22b-thinking-2507",
                "qwen3-235b-a22b-instruct-2507",
                "qwen3-next-80b-a3b-thinking", "qwen3-next-80b-a3b-instruct",
                "qwen3-32b", "qwen3-30b-a3b", "qwen3-30b-a3b-instruct-2507",
                "qwen3-14b", "qwen3-8b", "qwen-turbo"
            ],
            context: 131_072
        )
        add(["qwen3-30b-a3b-thinking-2507"], context: 81_920)
        add(["qwen-max"], context: 32_768)
        add(
            ["qwen-long", "qwen-long-2025-01-25", "qwen-long-latest"],
            context: 10_000_000
        )
        return catalog
    }()

    private static let dashScopeMultimodalEndpointContextCatalog: [String: ContextCatalogEntry] = {
        var catalog: [String: ContextCatalogEntry] = [:]
        func add(_ keys: [String], context: Int, output: Int? = nil) {
            let entry = ContextCatalogEntry(
                contextWindowTokens: context,
                outputTokenLimit: output
            )
            for key in keys {
                catalog[normalizedCatalogModelID(key)] = entry
            }
        }

        add(
            ["qwen4-max", "qwen3.8-max"],
            context: 1_000_000,
            output: 131_072
        )
        add(["qwen3.8-max-preview"], context: 1_000_000)
        add(
            [
                "qwen3.7-max-2026-06-08",
                "qwen3.7-plus", "qwen3.7-plus-2026-05-26",
                "qwen3.7-flash", "qwen3.7-flash-2026-07-15",
                "qwen3.6-plus", "qwen3.6-plus-2026-04-02",
                "qwen3.6-flash", "qwen3.6-flash-2026-04-16",
                "qwen3.5-plus", "qwen3.5-plus-2026-02-15",
                "qwen3.5-flash", "qwen3.5-flash-2026-02-23"
            ],
            context: 1_000_000,
            output: 131_072
        )
        add(
            ["qwen3.6-35b-a3b"],
            context: 262_144,
            output: 65_536
        )
        add(
            [
                "qwen3.5-397b-a17b", "qwen3.5-122b-a10b",
                "qwen3.5-35b-a3b", "qwen3.5-27b"
            ],
            context: 32_768,
            output: 8_192
        )
        add(["qwen-omni-turbo"], context: 32_768)
        return catalog
    }()

    private static func contextCatalog(
        keys: [String],
        context: Int,
        output: Int?
    ) -> [String: ContextCatalogEntry] {
        let entry = ContextCatalogEntry(
            contextWindowTokens: context,
            outputTokenLimit: output
        )
        var catalog: [String: ContextCatalogEntry] = [:]
        for key in keys {
            catalog[normalizedCatalogModelID(key)] = entry
        }
        return catalog
    }

    static func catalogMetadata(for model: String) -> DiscoveredModelMetadata {
        let keys = catalogLookupKeys(for: model)

        if let key = keys.first,
           let entry = officialContextCatalog[key] {
            return entry.metadata(source: .catalog)
        }

        for key in keys {
            if let entry = thirdPartyContextCatalog[key] {
                return entry.metadata(source: .thirdPartyCatalog)
            }
        }

        for key in keys.dropFirst() {
            if let entry = officialContextCatalog[key] {
                return entry.metadata(source: .thirdPartyCatalog)
            }
        }

        return DiscoveredModelMetadata()
    }

    /// 第 261 条（11-24 用户："应该加一个预测的东西 比如某某模型新一代的模型 我们可以检测出来比当前已有的新 哪我们应该假设上下文不会比当前的小"）：
    /// 名字拆成"系列 + 版本号 + 后缀"（`claude-opus-6` → `claude-opus`、[6]、""；`gpt-7-mini` → `gpt`、[7]、"mini"），
    /// 官方表里有这个系列、且版本号比表里这个系列最新的还新，就按表里最新那代算：同后缀的优先，没有就用不带后缀的，再没有取上下文最小的。
    /// 只在官方表、第三方表、名字里写明的长度都没有时用；排在按前缀的家族估算前面（家族前缀是给已知那几代写的，新一代会落到更宽的前缀上，偏小）。
    static func newerGenerationMetadata(for model: String) -> DiscoveredModelMetadata {
        for key in catalogLookupKeys(for: model) {
            guard let name = ModelGenerationName(strippingDateSuffix(from: key)),
                  let newest = newestOfficialGeneration(forStem: name.stem),
                  ModelGenerationName.compare(name.version, newest.version) == .orderedDescending else {
                continue
            }
            // 同一代同后缀可能有好几个（豆包 2.1 Pro 有 260628 的 256K 和 260915 的 1024K），`entries` 排好了大的在前，取大的；
            // 后缀对不上、也没有不带后缀的，取最小的。
            let entry = newest.entries.first { $0.variant == name.variant }?.entry
                ?? newest.entries.first { $0.variant.isEmpty }?.entry
                ?? newest.entries.min { ($0.entry.contextWindowTokens, $0.entry.outputTokenLimit ?? 0) < ($1.entry.contextWindowTokens, $1.entry.outputTokenLimit ?? 0) }?.entry
            if let entry {
                return entry.metadata(source: .familyEstimate)
            }
        }
        return DiscoveredModelMetadata()
    }

    /// 系列名对上表里的系列：一样的，或者前面多了服务商前缀（`us-anthropic-claude-opus` 对 `claude-opus`）。
    /// 带前缀对上只认两段以上的系列名，免得"某某-gpt-7"这类自己起的名字被当成 GPT。
    private static func newestOfficialGeneration(forStem stem: String) -> OfficialGeneration? {
        if let exact = newestOfficialGenerations[stem] {
            return exact
        }
        return newestOfficialGenerations
            .filter { $0.key.contains("-") && stem.hasSuffix("-" + $0.key) }
            .max { $0.key.count < $1.key.count }?
            .value
    }

    private struct OfficialGeneration {
        var version: [Int]
        var entries: [(variant: String, entry: ContextCatalogEntry)]
    }

    /// 官方表里每个系列最新的那一代（版本号最大的那些条目）。
    private static let newestOfficialGenerations: [String: OfficialGeneration] = {
        var result: [String: OfficialGeneration] = [:]
        for (key, entry) in officialContextCatalog {
            guard let name = ModelGenerationName(strippingDateSuffix(from: key)) else { continue }
            if var current = result[name.stem] {
                switch ModelGenerationName.compare(name.version, current.version) {
                case .orderedDescending:
                    result[name.stem] = OfficialGeneration(version: name.version, entries: [(variant: name.variant, entry: entry)])
                case .orderedSame:
                    current.entries.append((variant: name.variant, entry: entry))
                    result[name.stem] = current
                case .orderedAscending:
                    break
                }
            } else {
                result[name.stem] = OfficialGeneration(version: name.version, entries: [(variant: name.variant, entry: entry)])
            }
        }
        // 字典顺序不固定：同一代里按后缀、再按上下文和输出从大到小排好，每次取到的一样。
        for stem in result.keys {
            result[stem]?.entries.sort {
                if $0.variant != $1.variant { return $0.variant < $1.variant }
                if $0.entry.contextWindowTokens != $1.entry.contextWindowTokens {
                    return $0.entry.contextWindowTokens > $1.entry.contextWindowTokens
                }
                return ($0.entry.outputTokenLimit ?? 0) > ($1.entry.outputTokenLimit ?? 0)
            }
        }
        return result
    }()

    static func familyEstimateMetadata(for model: String) -> DiscoveredModelMetadata {
        for key in catalogLookupKeys(for: model) {
            if let entry = familyEstimateContextCatalog.first(where: { $0.matches(key) }) {
                return entry.metadata
            }
        }
        return DiscoveredModelMetadata()
    }

    private static let officialContextCatalog: [String: ContextCatalogEntry] = {
        var catalog: [String: ContextCatalogEntry] = [:]

        func add(
            _ keys: [String],
            context: Int,
            output: Int? = nil
        ) {
            let entry = ContextCatalogEntry(contextWindowTokens: context, outputTokenLimit: output)
            for key in keys {
                catalog[normalizedCatalogModelID(key)] = entry
            }
        }

        // 第 113 条（10-30 按 OpenAI 官方模型页）：GPT-6 这几个上下文 1,050,000、输出 128,000。
        // 第 261 条（11-24 同一页）：加 gpt-6.2-astra、gpt-6.2-sol，长度一样。
        add(
            ["gpt-6.2-astra", "gpt-6.2-sol", "gpt-6-astra", "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-luna"],
            context: 1_050_000,
            output: 128_000
        )
        add(
            ["gpt-5.6", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna"],
            context: 1_050_000,
            output: 128_000
        )
        add(
            ["gpt-5.5", "gpt-5.5-2026-04-23", "gpt-5.5-pro", "gpt-5.5-pro-2026-04-23"],
            context: 1_050_000,
            output: 128_000
        )
        add(
            ["gpt-5.4", "gpt-5.4-2026-03-05", "gpt-5.4-pro", "gpt-5.4-pro-2026-03-05"],
            context: 1_050_000,
            output: 128_000
        )
        add(
            [
                "gpt-5.4-mini", "gpt-5.4-mini-2026-03-17",
                "gpt-5.4-nano", "gpt-5.4-nano-2026-03-17",
                "gpt-5.3-codex"
            ],
            context: 400_000,
            output: 128_000
        )
        add(["gpt-5"], context: 400_000, output: 128_000)
        add(["gpt-5-mini", "gpt-5-nano", "gpt-5-1", "gpt-5-2"], context: 400_000, output: 128_000)
        add(["gpt-5-chat-latest", "gpt-5.1-chat-latest"], context: 128_000, output: 16_384)
        add(["gpt-4-1", "gpt-4.1", "gpt-4-1-mini", "gpt-4.1-mini", "gpt-4-1-nano", "gpt-4.1-nano"], context: 1_047_576, output: 32_768)
        add(["gpt-4o", "gpt-4o-mini"], context: 128_000, output: 16_384)
        add(["o1", "o1-mini", "o1-preview"], context: 128_000, output: 65_536)
        add(["o3", "o3-mini", "o4-mini"], context: 200_000, output: 100_000)

        // 第 113 条（10-30 按 Anthropic 官方模型表）：5.x 和 Haiku 5.5 都是 1M / 128K。
        // 第 261 条（11-24 同一张表）：加 Fable 5.2、Mythos 5.2，也是 1M / 128K。
        add(
            [
                "claude-fable-5-2", "claude-mythos-5-2",
                "claude-fable-5-1", "claude-mythos-5-1",
                "claude-fable-5", "claude-mythos-5", "claude-mythos-preview",
                "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5",
                "claude-opus-5", "claude-sonnet-5"
            ],
            context: 1_000_000,
            output: 128_000
        )
        add(["claude-opus-4-6", "claude-opus-4-7", "claude-opus-4-8"], context: 1_000_000, output: 128_000)
        add(["claude-sonnet-4-6"], context: 1_000_000, output: 128_000)
        add(["claude-opus-4", "claude-opus-4-1"], context: 200_000, output: 32_000)
        add(["claude-opus-4-5"], context: 200_000, output: 64_000)
        add(["claude-sonnet-4", "claude-sonnet-4-5"], context: 200_000, output: 64_000)
        add(["claude-haiku-3-5"], context: 200_000, output: 8_192)
        add(["claude-haiku-4-5", "claude-haiku-4-5-20251001"], context: 200_000, output: 64_000)
        add(["claude-3-7-sonnet", "claude-3-5-sonnet", "claude-3-5-haiku", "claude-3-opus"], context: 200_000, output: 8_192)
        add(["claude-3-haiku", "claude-3-haiku-20240307", "claude-3-sonnet", "claude-3-sonnet-20240229"], context: 200_000, output: 4_096)
        add(["claude-3-opus-20240229", "claude-3-5-sonnet-20240620", "claude-3-5-sonnet-20241022"], context: 200_000, output: 8_192)
        add(["claude-3-5-haiku-20241022", "claude-3-7-sonnet-20250219"], context: 200_000, output: 64_000)
        add(["claude-sonnet-4-20250514", "claude-sonnet-4-5-20250929"], context: 200_000, output: 64_000)
        add(["claude-opus-4-20250514", "claude-opus-4-1-20250805"], context: 200_000, output: 32_000)
        add(["claude-opus-4-5-20251101"], context: 200_000, output: 64_000)

        // 第 261 条（11-24 按 Gemini 官方模型页）：加 Gemini 4 Carbon、Neon、Hydrogen（输入 1M，输出 64K）。
        add(
            [
                "gemini-4-carbon", "gemini-4-neon", "gemini-4-hydrogen",
                "gemini-4-argon", "gemini-3.8-flash",
                "gemini-3.7-flash", "gemini-3.6-flash",
                "gemini-3.5-flash", "gemini-3.5-flash-lite",
                "gemini-3.1-flash-lite",
                "gemini-3.1-pro-preview", "gemini-3.1-pro-preview-customtools",
                "gemini-3-flash-preview"
            ],
            context: 1_048_576,
            output: 65_536
        )
        add(["gemini-2-5-pro", "gemini-2.5-pro", "gemini-2-5-flash", "gemini-2.5-flash"], context: 1_048_576, output: 65_536)
        add(["gemini-2-5-flash-lite", "gemini-2.5-flash-lite"], context: 1_048_576, output: 65_536)
        add(["gemini-2-0-flash", "gemini-2.0-flash", "gemini-1-5-pro", "gemini-1.5-pro"], context: 1_048_576, output: 8_192)
        add(["gemini-1-5-flash", "gemini-1.5-flash"], context: 1_048_576, output: 8_192)

        // 第 113 条（10-30 按 DeepSeek 官方）：deepseek-flash（别名 deepseek-v4-flash 等）、deepseek-v4-pro 1,048,576 / 393,216。
        add(
            // 第 261 条（11-24 按 DeepSeek 官方价格页）：deepseek-flash 现在是 V4.1-Flash-1017，长度没变；百炼上叫 deepseek-v4.1-flash、deepseek-v4-pro-0813。
            ["deepseek-flash", "deepseek-v4-pro", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp",
             "deepseek-v4.1-flash", "deepseek-v4-pro-0813", "deepseek-v4.1-flash-1017", "deepseek-v4-flash-0731"],
            context: 1_048_576,
            output: 393_216
        )

        add(["qwen-plus", "qwen-flash"], context: 1_000_000)
        add(["qwen-turbo"], context: 131_072)
        add(["qwen-max"], context: 32_768)
        add(["qwen3-max"], context: 262_144)
        add(["qwen4-max", "qwen3.8-max", "qwen3.8-max-0902"], context: 1_000_000, output: 131_072)
        add(["qwen3.8-flash"], context: 1_000_000)
        add(["qwen3.8-max-preview"], context: 1_000_000)
        add(["qwen3.7-max", "qwen3.7-max-preview", "qwen3.7-max-2026-06-08", "qwen3.7-max-2026-05-20", "qwen3.7-max-2026-05-17"], context: 1_000_000)
        add(["qwen3.6-max-preview"], context: 262_144)
        add(["qwen-long", "qwen-long-2025-01-25", "qwen-long-latest"], context: 10_000_000)
        add(["qwen3.7-plus", "qwen3.7-plus-2026-05-26", "qwen3.6-plus", "qwen3.6-plus-2026-04-02", "qwen3.5-plus", "qwen3.5-plus-2026-02-15"], context: 1_000_000)
        add(
            ["qwen3.7-flash", "qwen3.7-flash-2026-07-15"],
            context: 1_000_000,
            output: 131_072
        )
        add(
            [
                "qwen3.6-flash", "qwen3.6-flash-2026-04-16",
                "qwen3.5-flash", "qwen3.5-flash-2026-02-23"
            ],
            context: 1_000_000
        )
        add(["qwen3.6-35b-a3b"], context: 262_144)
        add(["qwen3.5-397b-a17b", "qwen3.5-122b-a10b", "qwen3.5-35b-a3b", "qwen3.5-27b"], context: 262_144)
        add(["qwen3.5-omni-plus"], context: 65_536)
        add(["qwen3-coder-plus", "qwen3-coder-flash"], context: 1_048_576, output: 65_536)
        add(["qwen3-coder-next"], context: 262_144)
        add(["qwen3-coder-480b-a35b-instruct", "qwen3-coder-30b-a3b-instruct"], context: 262_144, output: 65_536)
        add(["qwen3-next-80b-a3b-thinking", "qwen3-next-80b-a3b-instruct"], context: 131_072, output: 32_768)
        add(["qwen3-235b-a22b", "qwen3-32b", "qwen3-30b-a3b", "qwen3-14b", "qwen3-8b", "qwen3-4b", "qwen3-1-7b", "qwen3-0-6b"], context: 131_072, output: 16_384)
        add(["qvq-max", "qwq-plus"], context: 131_072, output: 8_192)

        add(["kimi-k3", "kimi-k3.1-pro", "kimi-k3.1-pro-highspeed"], context: 1_048_576, output: 1_048_576)
        add(
            [
                "kimi-k2.5", "kimi-k2.6",
                "kimi-k2.7-code", "kimi-k2.7-code-highspeed"
            ],
            context: 262_144
        )
        add(["moonshot-v1-8k", "moonshot-v1-8k-vision-preview"], context: 8_192)
        add(["moonshot-v1-32k", "moonshot-v1-32k-vision-preview"], context: 32_768)
        add(["moonshot-v1-128k", "moonshot-v1-128k-vision-preview"], context: 131_072)

        // 第 261 条（11-24 按 MiniMax 官方模型页）：加 M3.1-Flash，1M。
        add(["minimax-m3", "minimax-m3.1-flash"], context: 1_000_000)
        add(
            [
                "minimax-m2", "minimax-m2-1", "minimax-m2-1-highspeed",
                "minimax-m2-5", "minimax-m2-5-highspeed",
                "minimax-m2-7", "minimax-m2-7-highspeed"
            ],
            context: 204_800
        )
        // 第 261 条（11-24 按智谱官方模型总览）：加 GLM-5.4，1M / 128K（官方说 API 安全评估后才开放）。
        add(["glm-5-4", "glm-5.4"], context: 1_000_000, output: 128_000)
        add(["glm-5-3", "glm-5.3", "glm-5.3[1m]", "glm-5.3-flash", "glm-5.3-flashx", "glm-5.3-flashx-legal"], context: 1_000_000, output: 128_000)
        add(["glm-5-2", "glm-5.2"], context: 1_000_000, output: 128_000)
        add(["glm-5", "glm-5-turbo", "glm-5.1", "glm-4.7", "glm-4.7-flashx", "glm-4.7-flash", "glm-4.6"], context: 200_000, output: 128_000)
        add(["glm-4.5", "glm-4.5-air", "glm-4.5-airx", "glm-4.5-flash"], context: 128_000, output: 96_000)
        add(["glm-4-flashx-250414", "glm-4-flash-250414"], context: 128_000, output: 16_000)
        add(["glm-4-long"], context: 1_000_000, output: 4_096)
        add(["glm-5v-turbo"], context: 200_000, output: 128_000)
        add(["glm-4.6v", "glm-4.6v-flash"], context: 128_000, output: 32_000)
        add(["glm-4.1v-thinking-flashx", "glm-4.1v-thinking-flash"], context: 64_000, output: 16_000)
        add(["glm-4v-flash"], context: 16_000, output: 1_000)
        add(
            [
                "mimo-v2-5", "mimo-v2.5",
                "mimo-v2-5-pro", "mimo-v2.5-pro",
                "mimo-v2-5-pro-ultraspeed", "mimo-v2.5-pro-ultraspeed"
            ],
            context: 1_000_000,
            output: 131_072
        )

        add(
            [
                // 第 261 条（11-24 按 xAI 官方模型页）：加 grok-4.7，500k。
                "grok-4-7", "grok-4.7", "grok-4.7-latest",
                "grok-4-6", "grok-4.6",
                "grok-4-5", "grok-4.5", "grok-4-5-latest", "grok-4.5-latest",
                "grok-build-latest"
            ],
            context: 500_000
        )
        add(
            [
                "grok-4.20-0309-reasoning", "grok-4.20", "grok-4.20-reasoning",
                "grok-4.20-reasoning-latest", "grok-4.20-0309",
                "grok-4.20-0309-non-reasoning", "grok-4.20-non-reasoning",
                "grok-4.20-non-reasoning-latest",
                "grok-4.20-multi-agent-0309", "grok-4.20-multi-agent",
                "grok-4.20-multi-agent-latest"
            ],
            context: 1_000_000
        )
        add(["grok-4.3", "grok-4.3-latest", "grok-latest"], context: 1_000_000)
        add(["grok-build-0.1", "grok-code-fast-1", "grok-code-fast", "grok-code-fast-1-0825"], context: 256_000)
        add(["grok-4", "grok-4-1", "grok-4.1", "grok-3", "grok-3-mini"], context: 256_000, output: 64_000)

        // 第 261 条（11-25 按 Amazon Nova 官方用户指南规格表）：Nova 1 的四个输出上限都是 10K（原来写 25K / 5K）；
        // Nova 2 官方写"上下文最多 1M、一次最多输出 65,536"（原来写 65,000）。
        add(
            [
                "amazon-nova-premier", "amazon-nova-premier-v1",
                "amazon.nova-premier-v1:0", "us.amazon.nova-premier-v1:0"
            ],
            context: 1_000_000,
            output: 10_000
        )
        add(
            [
                "amazon-nova-2-lite-v1", "amazon.nova-2-lite-v1:0",
                "us.amazon.nova-2-lite-v1:0", "eu.amazon.nova-2-lite-v1:0",
                "jp.amazon.nova-2-lite-v1:0", "global.amazon.nova-2-lite-v1:0"
            ],
            context: 1_000_000,
            output: 65_536
        )
        add(
            [
                "amazon-nova-pro", "amazon-nova-pro-v1", "amazon.nova-pro-v1:0",
                "us.amazon.nova-pro-v1:0", "eu.amazon.nova-pro-v1:0",
                "amazon-nova-lite", "amazon-nova-lite-v1", "amazon.nova-lite-v1:0",
                "us.amazon.nova-lite-v1:0", "eu.amazon.nova-lite-v1:0"
            ],
            context: 300_000,
            output: 10_000
        )
        add(
            [
                "amazon-nova-micro", "amazon-nova-micro-v1", "amazon.nova-micro-v1:0",
                "us.amazon.nova-micro-v1:0", "eu.amazon.nova-micro-v1:0"
            ],
            context: 128_000,
            output: 10_000
        )

        // 第 261 条（11-25 按火山方舟模型列表）：加 2.1 Pro / Lite 的 260915 版，1024K / 256K。
        add(["doubao-seed-evolving", "doubao-seed-2-1-pro-260915", "doubao-seed-2-1-lite-260915"], context: 1_024_000, output: 256_000)
        add(["doubao-seed-2-1-pro-260628", "doubao-seed-2-1-turbo-260628"], context: 256_000, output: 256_000)
        add(
            [
                "doubao-seed-2-0-pro-260215", "doubao-seed-2-0-code-preview-260215",
                "doubao-seed-2-0-lite-260215", "doubao-seed-2-0-lite-260428",
                "doubao-seed-2-0-mini-260215", "doubao-seed-2-0-mini-260428"
            ],
            context: 256_000,
            output: 128_000
        )
        add(["doubao-seed-character-260628", "doubao-seed-character-251128"], context: 128_000, output: 32_000)
        add(["doubao-seed-1-8-251228", "doubao-seed-1.6", "doubao-seed-1.6-flash"], context: 256_000, output: 32_000)

        add(["ernie-5.1", "ernie-5.0", "ernie-5.0-thinking-preview", "ernie-5.0-thinking-latest", "ernie-5.0-thinking-exp"], context: 128_000, output: 65_536)
        add(["ernie-4.5-turbo-128k", "ernie-4.5-turbo-20260402"], context: 128_000, output: 12_288)
        add(["ernie-4.5-turbo-32k"], context: 32_000, output: 12_288)
        add(["ernie-4.5-turbo-vl"], context: 128_000, output: 16_384)
        add(["ernie-4.5-turbo-vl-32k"], context: 32_000, output: 12_288)
        add(["ernie-x1.1-preview", "ernie-x1.1"], context: 64_000, output: 65_536)
        add(
            ["baichuan-m3-plus", "baichuan-m3", "baichuan-m2-plus", "baichuan-m2"],
            context: 32_000,
            output: 32_000
        )
        add(
            [
                "baichuan4-turbo", "baichuan-4-turbo",
                "baichuan4-air", "baichuan-4-air",
                "baichuan4", "baichuan-4"
            ],
            context: 32_000,
            output: 2_048
        )

        add(["hunyuan-turbos", "hunyuan-turbos-latest", "hunyuan-large", "hunyuan-standard"], context: 128_000, output: 8_192)

        // 第 261 条（11-25 用户："是不是少了点 比如kimi 比如部分meta的 还有开源的 还有阶跃星辰啥的"）：按各家官方页补的。
        // 阶跃星辰（platform.stepfun.com 各模型说明页）
        add(["step-5-preview"], context: 1_000_000, output: 64_000)
        add(["step-3.7-flash", "step-3.5-flash", "step-3.5-flash-2603"], context: 262_144)
        // Meta（dev.meta.ai 模型表）：Muse 系列 1,048,576。Llama 已不在 Meta 自己的接口里，仍按第三方表。
        add(["muse-spark-1.3", "muse-spark-1.2", "muse-spark-1.1", "muse-wonder-1.0"], context: 1_048_576)
        // OpenAI 开源（developers.openai.com 模型页）
        add(["gpt-oss-120b", "gpt-oss-20b", "openai.gpt-oss-120b", "openai.gpt-oss-20b"], context: 131_072, output: 131_072)
        // Mistral（docs.mistral.ai 模型页）：Large 4 的接口名官方页没写清，只放在家族估算里。
        add(["ministral-14b-2512"], context: 256_000)
        add(["codestral-2508"], context: 128_000)
        // 美团 LongCat（longcat.chat 平台文档）
        add(["longcat-2.5"], context: 1_048_576, output: 262_144)
        // 腾讯混元（腾讯云产品概述，11-24 更新；老接口 12-21 下线、迁 TokenHub）：官方只写最大输入 / 输出，上下文按最大输入算（偏小、安全）。
        add(["hunyuan-a13b"], context: 224_000, output: 32_000)
        // Cohere（docs.cohere.com 模型表）
        add(["command-a-plus-05-2026"], context: 128_000, output: 64_000)
        add(["command-a-03-2025"], context: 256_000, output: 8_000)
        add(["command-a-reasoning-08-2025"], context: 256_000, output: 32_000)
        add(["command-a-vision-07-2025"], context: 128_000, output: 8_000)
        add(["command-a-translate-08-2025"], context: 8_000, output: 8_000)
        add(["command-r7b-12-2024", "command-r-08-2024", "command-r-plus-08-2024"], context: 128_000, output: 4_000)
        add(["north-mini-code-1.0"], context: 256_000, output: 64_000)
        // 讯飞星火（xfyun.cn Web API 文档）：上下文按"历史累计不超过"算。Max 那几个官方说已下线，不写。
        add(["4.0ultra"], context: 32_768, output: 32_768)
        // 文心（千帆模型列表，11-11 更新）：最大输出含思维链。
        add(["ernie-5.5-flash-preview"], context: 1_000_000, output: 1_000_000)
        add(["ernie-light-dt-1.0"], context: 1_000_000, output: 128_000)

        return catalog
    }()

    private static let thirdPartyContextCatalog: [String: ContextCatalogEntry] = {
        var catalog: [String: ContextCatalogEntry] = [:]

        func add(
            _ keys: [String],
            context: Int,
            output: Int? = nil
        ) {
            let entry = ContextCatalogEntry(contextWindowTokens: context, outputTokenLimit: output)
            for key in keys {
                catalog[normalizedCatalogModelID(key)] = entry
            }
        }

        add(["claude-4-8", "claude4-8", "claude4.8", "claude-4-8-thinking"], context: 1_000_000, output: 128_000)
        add(["claude-4-6", "claude4-6", "claude4.6", "claude-4-7", "claude4-7", "claude4.7"], context: 1_000_000, output: 128_000)
        add(["claude-4-5", "claude4-5", "claude4.5", "claude-4-5-thinking"], context: 200_000, output: 64_000)
        add(["anthropic/claude-opus-4-8"], context: 1_000_000, output: 128_000)
        add(["anthropic/claude-sonnet-4-5", "anthropic/claude-haiku-4-5"], context: 200_000, output: 64_000)
        add(
            ["openai/gpt-5.6", "openai/gpt-5.6-sol", "openai/gpt-5.6-terra", "openai/gpt-5.6-luna"],
            context: 1_050_000,
            output: 128_000
        )
        add(["x-ai/grok-4.5", "x-ai/grok-4.5-latest"], context: 500_000)
        add(
            [
                "x-ai/grok-4.20", "x-ai/grok-4.20-reasoning",
                "x-ai/grok-4.20-non-reasoning", "x-ai/grok-4.20-multi-agent"
            ],
            context: 1_000_000
        )
        add(["openai/gpt-5", "openai/gpt-5-mini"], context: 400_000, output: 128_000)
        add(["openai/gpt-4.1"], context: 1_047_576, output: 32_768)
        add(["openai/gpt-4o"], context: 128_000, output: 16_384)
        add(["gemini-3-pro", "gemini-3.1-pro"], context: 1_048_576, output: 65_536)
        add(["google/gemini-3.5-flash", "google/gemini-3.5-flash-lite", "google/gemini-3.1-pro-preview", "google/gemini-2.5-pro", "google/gemini-2.5-flash"], context: 1_048_576, output: 65_536)
        add(["qwen/qwen3.7-max", "qwen/qwen3.7-plus", "qwen/qwen3.6-flash"], context: 1_000_000, output: 65_536)
        add(["qwen/qwen2.5-72b-instruct", "qwen/qwen2.5-32b-instruct", "qwen2-5-72b-instruct", "qwen2.5-72b-instruct", "qwen2-5-32b-instruct", "qwen2.5-32b-instruct"], context: 131_072, output: 8_192)
        add(["qwen/qwen2.5-14b-instruct", "qwen/qwen2.5-7b-instruct", "qwen2-5-14b-instruct", "qwen2.5-14b-instruct", "qwen2-5-7b-instruct", "qwen2.5-7b-instruct"], context: 131_072, output: 8_192)
        add(["qwen/qwen2.5-coder-32b-instruct", "qwen/qwen2.5-coder-14b-instruct", "qwen2-5-coder-32b-instruct", "qwen2.5-coder-32b-instruct", "qwen2-5-coder-14b-instruct", "qwen2.5-coder-14b-instruct"], context: 131_072, output: 8_192)
        add(["qwen/qwen2.5-vl-72b-instruct", "qwen/qwen2.5-vl-32b-instruct", "qwen/qwen2.5-vl-7b-instruct", "qwen2-5-vl-72b-instruct", "qwen2.5-vl-72b-instruct", "qwen2-5-vl-32b-instruct", "qwen2.5-vl-32b-instruct", "qwen2-5-vl-7b-instruct", "qwen2.5-vl-7b-instruct"], context: 131_072, output: 8_192)
        add(["deepseek-ai/deepseek-v4-pro", "deepseek-ai/deepseek-v4-flash"], context: 1_000_000, output: 384_000)
        add(["deepseek-v3", "deepseek-v3.1", "deepseek-v3.2", "deepseek-r1", "deepseek-ai/deepseek-v3", "deepseek-ai/deepseek-v3.1", "deepseek-ai/deepseek-r1"], context: 128_000, output: 65_536)

        add(["minimax-m1"], context: 1_000_000, output: 131_072)
        add(["glm-4", "glm-4-plus", "glm-4-air", "glm-4-flash", "glm-4v", "glm-4v-plus"], context: 128_000, output: 4_096)
        add(["glm-z1-air", "glm-z1-airx"], context: 32_000, output: 16_384)
        add(["doubao-seed-2.1-pro", "doubao-seed-2.1-turbo"], context: 256_000, output: 256_000)
        add(["doubao-seed-2.0-pro", "doubao-seed-2.0-code", "doubao-seed-2.0-lite", "doubao-seed-2.0-mini"], context: 256_000, output: 128_000)
        add(["doubao-seed-1.6-thinking"], context: 256_000, output: 32_000)
        add(["doubao-1.5-pro-256k", "doubao-1.5-thinking-pro"], context: 256_000, output: 16_384)
        add(["ernie-x1-32k", "ernie-x1-turbo-32k", "ernie-4.5-8k-preview"], context: 32_000, output: 16_384)

        add(["llama-4-scout", "meta-llama-4-scout", "meta-llama/llama-4-scout"], context: 10_000_000, output: 32_768)
        add(["llama-4-maverick", "meta-llama-4-maverick", "meta-llama/llama-4-maverick"], context: 1_000_000, output: 32_768)
        add(["llama-3-3-70b-instruct", "llama-3.3-70b-instruct", "meta-llama-3-3-70b-instruct"], context: 131_072, output: 32_768)
        add(["llama-3-2-90b-vision-instruct", "llama-3.2-90b-vision-instruct", "llama-3-2-11b-vision-instruct", "llama-3.2-11b-vision-instruct"], context: 131_072, output: 16_384)
        add(["llama-3-1-405b-instruct", "llama-3.1-405b-instruct", "llama-3-1-70b-instruct", "llama-3.1-70b-instruct", "llama-3-1-8b-instruct", "llama-3.1-8b-instruct"], context: 131_072, output: 16_384)
        add(["llama-3-70b-instruct", "llama-3-8b-instruct", "llama-2-70b-chat", "llama-2-13b-chat", "llama-2-7b-chat"], context: 8_192, output: 4_096)

        add(["mistral-large", "mistral-large-latest", "mistral-large-2407", "mistral-large-2411"], context: 128_000, output: 16_384)
        add(["mistral-medium", "mistral-medium-latest", "mistral-small", "mistral-small-latest", "mistral-small-2503"], context: 128_000, output: 16_384)
        add(["magistral-medium", "magistral-small", "ministral-8b", "ministral-3b"], context: 128_000, output: 16_384)
        add(["codestral", "codestral-latest", "codestral-2501"], context: 256_000, output: 16_384)
        add(["devstral-small", "devstral-small-latest", "mixtral-8x7b-instruct", "mixtral-8x22b-instruct"], context: 32_768, output: 8_192)

        add(["gemma-4", "gemma-4-31b", "gemma-4-31b-it", "gemma-4-26b-a4b-it"], context: 262_144, output: 131_072)
        add(["gemma-3-27b-it", "gemma-3-12b-it", "gemma-3-4b-it", "gemma-3-1b-it"], context: 131_072, output: 32_768)
        add(["gemma-3n-e4b-it", "gemma-3n-e2b-it"], context: 128_000, output: 16_384)
        add(["gemma-2-27b-it", "gemma-2-9b-it", "gemma-2-2b-it"], context: 8_192, output: 4_096)

        add(["phi-4", "phi-4-mini", "phi-4-multimodal", "phi-4-reasoning", "phi-4-mini-reasoning"], context: 128_000, output: 16_384)
        add(["phi-3-5-mini", "phi-3.5-mini", "phi-3-mini", "phi-3-medium"], context: 128_000, output: 4_096)
        add(["command-a", "cohere-command-a"], context: 256_000, output: 8_192)
        add(["command-r", "command-r-plus", "command-r7b", "cohere-command-r", "cohere-command-r-plus"], context: 128_000, output: 4_096)
        add(["jamba-large", "jamba-large-1-6", "jamba-large-1-7", "jamba-mini", "jamba-mini-1-6", "jamba-mini-1-7"], context: 256_000, output: 4_096)
        add(["granite-4", "granite-4-1", "granite-4.1", "granite-3-3", "granite-3.3"], context: 131_072, output: 32_768)
        add(["nemotron-4", "nemotron-70b", "nemotron-nano", "nemotron-super"], context: 128_000, output: 16_384)
        add(["internlm3", "internlm3-8b-instruct", "internlm2-5", "internlm2.5"], context: 32_768, output: 8_192)
        add(["yi-large", "yi-large-preview", "yi-lightning", "yi-medium", "yi-34b-chat"], context: 32_768, output: 8_192)

        return catalog
    }()

    private static let familyEstimateContextCatalog: [ContextCatalogPattern] = [
        ContextCatalogPattern(prefix: "gpt-6-", contextWindowTokens: 1_050_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-6", contextWindowTokens: 1_050_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-5", contextWindowTokens: 1_050_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-4-pro", contextWindowTokens: 1_050_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-4-mini", contextWindowTokens: 400_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-4-nano", contextWindowTokens: 400_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-4", contextWindowTokens: 1_050_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-3-codex", contextWindowTokens: 400_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "gpt-5-", contextWindowTokens: 400_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-fable-5", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-mythos-5", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-mythos-preview", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-opus-5", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-sonnet-5", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-haiku-5", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-opus-4-8", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-opus-4-7", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-opus-4-6", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-sonnet-4-6", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-4-8", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-4-7", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-4-6", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "claude-4-5", contextWindowTokens: 200_000, outputTokenLimit: 64_000),
        ContextCatalogPattern(prefix: "claude-", contextWindowTokens: 200_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "gemini-4-", contextWindowTokens: 1_048_576, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "gemini-3-", contextWindowTokens: 1_048_576, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "gemini-2-5-", contextWindowTokens: 1_048_576, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-long", contextWindowTokens: 10_000_000, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "qwen-4-", contextWindowTokens: 1_000_000, outputTokenLimit: 131_072),
        ContextCatalogPattern(prefix: "qwen-3-8-", contextWindowTokens: 1_000_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "qwen-3-7-", contextWindowTokens: 1_000_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-3-6-", contextWindowTokens: 1_000_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-3-5-plus", contextWindowTokens: 1_000_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-3-5-flash", contextWindowTokens: 1_000_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-3-coder-", contextWindowTokens: 262_144, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "qwen-3-vl-", contextWindowTokens: 262_144, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "qwen-2-5-", contextWindowTokens: 131_072, outputTokenLimit: 8_192),
        ContextCatalogPattern(prefix: "kimi-k-3", contextWindowTokens: 1_048_576, outputTokenLimit: 1_048_576),
        ContextCatalogPattern(prefix: "kimi-k-2-7-code", contextWindowTokens: 262_144, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "kimi-k-2-6", contextWindowTokens: 262_144, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "kimi-k-2-5", contextWindowTokens: 262_144, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "minimax-m-3", contextWindowTokens: 1_000_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "minimax-m", contextWindowTokens: 204_800, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "glm-5-4", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-5-3", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-5-2", contextWindowTokens: 1_000_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-5v-", contextWindowTokens: 200_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-5-", contextWindowTokens: 200_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-4-7", contextWindowTokens: 200_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-4-6v", contextWindowTokens: 128_000, outputTokenLimit: 32_000),
        ContextCatalogPattern(prefix: "glm-4-6", contextWindowTokens: 200_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "glm-4-5", contextWindowTokens: 128_000, outputTokenLimit: 96_000),
        ContextCatalogPattern(prefix: "glm-4-1v", contextWindowTokens: 64_000, outputTokenLimit: 16_000),
        ContextCatalogPattern(prefix: "mimo-v-2-5", contextWindowTokens: 1_000_000, outputTokenLimit: 131_072),
        ContextCatalogPattern(prefix: "grok-4-7", contextWindowTokens: 500_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "grok-4-6", contextWindowTokens: 500_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "grok-4-5", contextWindowTokens: 500_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "grok-4-20", contextWindowTokens: 1_000_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "grok-4-3", contextWindowTokens: 1_000_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "grok-build-0-1", contextWindowTokens: 256_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "grok-code-fast", contextWindowTokens: 256_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "deepseek-v-4-", contextWindowTokens: 1_048_576, outputTokenLimit: 393_216),
        ContextCatalogPattern(prefix: "deepseek-flash", contextWindowTokens: 1_048_576, outputTokenLimit: 393_216),
        ContextCatalogPattern(prefix: "deepseek-v-3-", contextWindowTokens: 128_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "deepseek-r-1-", contextWindowTokens: 128_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "llama-4-scout", contextWindowTokens: 10_000_000, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "llama-4-maverick", contextWindowTokens: 1_000_000, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "llama-3-3-", contextWindowTokens: 131_072, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "llama-3-2-", contextWindowTokens: 131_072, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "llama-3-1-", contextWindowTokens: 131_072, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "meta-llama-", contextWindowTokens: 131_072, outputTokenLimit: 16_384),
        // 第 261 条（11-25 按 Mistral 官方模型页）：Large 4 是 1M（接口名官方页没写清，按名字前缀）、Medium 3.5 和 Small 4（2603）是 256k。
        ContextCatalogPattern(prefix: "mistral-large-4", contextWindowTokens: 1_000_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "mistral-large", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "mistral-medium-3-5", contextWindowTokens: 256_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "mistral-medium", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "mistral-small-2603", contextWindowTokens: 256_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "mistral-small", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "codestral", contextWindowTokens: 256_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "magistral", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "mixtral-", contextWindowTokens: 32_768, outputTokenLimit: 8_192),
        // 第 261 条（11-25 按 Gemma 4 官方模型卡）：E2B、E4B 是 128K，12B、26B A4B、31B 是 256K。
        ContextCatalogPattern(prefix: "gemma-4-e-2b", contextWindowTokens: 131_072, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "gemma-4-e-4b", contextWindowTokens: 131_072, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "gemma-4-", contextWindowTokens: 262_144, outputTokenLimit: 131_072),
        ContextCatalogPattern(prefix: "gemma-3-", contextWindowTokens: 131_072, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "gemma-2-", contextWindowTokens: 8_192, outputTokenLimit: 4_096),
        ContextCatalogPattern(prefix: "phi-4", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "phi-3", contextWindowTokens: 128_000, outputTokenLimit: 4_096),
        ContextCatalogPattern(prefix: "command-", contextWindowTokens: 128_000, outputTokenLimit: 8_192),
        ContextCatalogPattern(prefix: "jamba-", contextWindowTokens: 256_000, outputTokenLimit: 4_096),
        ContextCatalogPattern(prefix: "doubao-seed-evolving", contextWindowTokens: 1_024_000, outputTokenLimit: 256_000),
        ContextCatalogPattern(prefix: "doubao-seed-2-1-", contextWindowTokens: 256_000, outputTokenLimit: 256_000),
        ContextCatalogPattern(prefix: "doubao-seed-2-0-", contextWindowTokens: 256_000, outputTokenLimit: 128_000),
        ContextCatalogPattern(prefix: "doubao-seed-character", contextWindowTokens: 128_000, outputTokenLimit: 32_000),
        ContextCatalogPattern(prefix: "doubao-seed-translation", contextWindowTokens: 4_000, outputTokenLimit: 3_000),
        ContextCatalogPattern(prefix: "doubao-seed-", contextWindowTokens: 256_000, outputTokenLimit: 32_000),
        ContextCatalogPattern(prefix: "ernie-5-5", contextWindowTokens: 1_000_000, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "ernie-5-", contextWindowTokens: 128_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "ernie-4-5-turbo-vl", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "ernie-4-5-turbo", contextWindowTokens: 128_000, outputTokenLimit: 12_288),
        ContextCatalogPattern(prefix: "ernie-4-5-", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "ernie-x-1-1", contextWindowTokens: 64_000, outputTokenLimit: 65_536),
        ContextCatalogPattern(prefix: "baichuan-m-3", contextWindowTokens: 32_000, outputTokenLimit: 32_000),
        ContextCatalogPattern(prefix: "baichuan-m-2", contextWindowTokens: 32_000, outputTokenLimit: 32_000),
        ContextCatalogPattern(prefix: "baichuan-4", contextWindowTokens: 32_000, outputTokenLimit: 2_048),
        ContextCatalogPattern(prefix: "granite-", contextWindowTokens: 131_072, outputTokenLimit: 32_768),
        ContextCatalogPattern(prefix: "nemotron-", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "internlm", contextWindowTokens: 32_768, outputTokenLimit: 8_192),
        ContextCatalogPattern(prefix: "hunyuan-", contextWindowTokens: 128_000, outputTokenLimit: 8_192),
        // 第 261 条（11-25 按各家官方页）补的几家。
        ContextCatalogPattern(prefix: "step-5", contextWindowTokens: 1_000_000, outputTokenLimit: 64_000),
        ContextCatalogPattern(prefix: "step-3-7", contextWindowTokens: 262_144, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "step-3-5", contextWindowTokens: 262_144, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "muse-spark", contextWindowTokens: 1_048_576, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "muse-wonder", contextWindowTokens: 1_048_576, outputTokenLimit: nil),
        ContextCatalogPattern(prefix: "gpt-oss-", contextWindowTokens: 131_072, outputTokenLimit: 131_072),
        ContextCatalogPattern(prefix: "longcat-2-5", contextWindowTokens: 1_048_576, outputTokenLimit: 262_144)
    ]

    // 第 310 条：这几条正则固定不变，只建一次重复用（原来每算一次上下文长度就新建一遍，选模型弹窗每次画都要算）。
    nonisolated(unsafe) private static let explicitContextUnitRegexes: [(regex: NSRegularExpression, multiplier: Double)] = {
        let patterns: [(pattern: String, multiplier: Double)] = [
            (#"(?i)\b(\d+(?:\.\d+)?)\s*m(?:illion)?(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000_000),
            (#"(?i)\b(\d+(?:\.\d+)?)\s*k(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000),
            (#"(?i)\b(\d+(?:\.\d+)?)[-_ ]?m(?:illion)?(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000_000),
            (#"(?i)\b(\d+(?:\.\d+)?)[-_ ]?k(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000)
        ]
        return patterns.compactMap { entry in
            (try? NSRegularExpression(pattern: entry.pattern)).map { (regex: $0, multiplier: entry.multiplier) }
        }
    }()

    nonisolated(unsafe) private static let explicitContextIntegerRegexes: [NSRegularExpression] = [
        #"(?i)\b(?:context|ctx|window|tokens?)[-_ ]*(\d{4,7})\b"#,
        #"(?i)\b(\d{4,7})[-_ ]*(?:context|ctx|window|tokens?)\b"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    static func explicitContextWindow(from model: String) -> Int? {
        for entry in explicitContextUnitRegexes {
            guard let value = firstNumberMatching(entry.regex, in: model) else {
                continue
            }
            return Int(value * entry.multiplier)
        }

        for regex in explicitContextIntegerRegexes {
            guard let value = firstNumberMatching(regex, in: model) else {
                continue
            }
            let integer = Int(value)
            if integer >= minimumManualContextWindowTokens {
                return integer
            }
        }

        return nil
    }

    private static func firstNumberMatching(_ regex: NSRegularExpression, in text: String) -> Double? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Double(text[valueRange])
    }

    static func normalizedModelIdentifier(_ value: String) -> String {
        normalizedCatalogModelID(value)
    }

    private static func catalogLookupKeys(for model: String) -> [String] {
        let normalized = normalizedCatalogModelID(model)
        guard !normalized.isEmpty else {
            return []
        }

        var keys: [String] = []
        func append(_ key: String) {
            let normalizedKey = normalizedCatalogModelID(key)
            guard !normalizedKey.isEmpty, !keys.contains(normalizedKey) else {
                return
            }
            keys.append(normalizedKey)
        }

        append(normalized)

        let slashParts = normalized.split(separator: "/").map(String.init)
        if let last = slashParts.last, last != normalized {
            append(last)
        }

        for key in Array(keys) {
            append(strippingVariantSuffixes(from: key))
            append(strippingDateSuffix(from: key))
            append(strippingVariantSuffixes(from: strippingDateSuffix(from: key)))
        }

        return keys
    }

    private static func normalizedCatalogModelID(_ value: String) -> String {
        var text = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        while text.hasPrefix("models/") {
            text = String(text.dropFirst("models/".count))
        }

        text = text.replacingOccurrences(of: #"([a-z])(\d)"#, with: "$1-$2", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[\s_.,]+"#, with: "-", options: .regularExpression)
        text = text.replacingOccurrences(of: #"-+"#, with: "-", options: .regularExpression)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return text
    }

    private static func strippingVariantSuffixes(from model: String) -> String {
        var result = model
        let colonSuffixes = [
            ":thinking",
            ":think",
            ":reasoning",
            ":free",
            ":beta",
            ":preview",
            ":latest"
        ]
        let hyphenSuffixes = [
            "-thinking",
            "-think",
            "-reasoning",
            "-no-think",
            "-nothink",
            "-search",
            "-online",
            "-free"
        ]
        let parenSuffixes = [
            "(thinking)",
            "(think)",
            "(reasoning)",
            "(free)",
            "(beta)",
            "(preview)"
        ]

        var changed = true
        while changed {
            changed = false
            for suffix in colonSuffixes where result.hasSuffix(suffix) {
                result = String(result.dropLast(suffix.count))
                changed = true
            }
            for suffix in hyphenSuffixes where result.hasSuffix(suffix) {
                result = String(result.dropLast(suffix.count))
                changed = true
            }
            for suffix in parenSuffixes where result.hasSuffix(suffix) {
                result = String(result.dropLast(suffix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }

        return normalizedCatalogModelID(result)
    }

    private static func strippingDateSuffix(from model: String) -> String {
        model.replacingOccurrences(
            of: #"-(?:\d{6}|\d{8}|\d{4}-\d{2}-\d{2})$"#,
            with: "",
            options: .regularExpression
        )
    }

}

/// 第 261 条：规范化后的模型名拆成系列、版本号、后缀。版本号是系列后面连着的纯数字段（每段最多 3 位、最多 3 段，
/// 这样 `-0902`、`-2026` 这类日期不算版本）；系列是版本号前面的部分，里面不能有纯数字段；没有版本号的名字不拆。
struct ModelGenerationName: Equatable {
    let stem: String
    let version: [Int]
    let variant: String

    init?(_ normalizedKey: String) {
        let parts = normalizedKey.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        func isVersionPart(_ part: String) -> Bool {
            !part.isEmpty && part.count <= 3 && part.allSatisfy(\.isASCII) && part.allSatisfy(\.isNumber)
        }
        guard let first = parts.firstIndex(where: isVersionPart), first > 0,
              !parts[..<first].contains(where: { $0.isEmpty || $0.allSatisfy(\.isNumber) }) else {
            return nil
        }
        var end = first
        while end < parts.count, end - first < 3, isVersionPart(parts[end]) {
            end += 1
        }
        stem = parts[..<first].joined(separator: "-")
        version = parts[first..<end].compactMap { Int($0) }
        variant = parts[end...].joined(separator: "-")
    }

    /// 逐段比，短的后面补 0（5 和 5.0 一样）。
    static func compare(_ lhs: [Int], _ rhs: [Int]) -> ComparisonResult {
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right {
                return left < right ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }
}

private struct ContextCatalogEntry: Sendable {
    let contextWindowTokens: Int
    let outputTokenLimit: Int?

    var metadata: DiscoveredModelMetadata {
        metadata(source: .catalog)
    }

    func metadata(source: ContextWindowMetadataSource) -> DiscoveredModelMetadata {
        DiscoveredModelMetadata(
            contextWindowTokens: contextWindowTokens,
            outputTokenLimit: outputTokenLimit,
            contextWindowSource: source
        )
    }
}

private struct ContextCatalogPattern: Sendable {
    let prefix: String
    let contextWindowTokens: Int
    let outputTokenLimit: Int?

    var metadata: DiscoveredModelMetadata {
        DiscoveredModelMetadata(
            contextWindowTokens: contextWindowTokens,
            outputTokenLimit: outputTokenLimit,
            contextWindowSource: .familyEstimate
        )
    }

    func matches(_ key: String) -> Bool {
        key.hasPrefix(prefix)
    }
}
