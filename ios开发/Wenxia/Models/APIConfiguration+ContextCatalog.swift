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
        add(
            ["qwen3.8-max"],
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
            ["qwen3.8-max"],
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
        add(
            ["gpt-6-astra", "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-luna"],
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
        add(
            [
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

        add(
            [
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
            ["deepseek-flash", "deepseek-v4-pro", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp"],
            context: 1_048_576,
            output: 393_216
        )

        add(["qwen-plus", "qwen-flash"], context: 1_000_000)
        add(["qwen-turbo"], context: 131_072)
        add(["qwen-max"], context: 32_768)
        add(["qwen3-max"], context: 262_144)
        add(["qwen3.8-max", "qwen3.8-max-0902"], context: 1_000_000, output: 131_072)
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

        add(["minimax-m3"], context: 1_000_000)
        add(
            [
                "minimax-m2", "minimax-m2-1", "minimax-m2-1-highspeed",
                "minimax-m2-5", "minimax-m2-5-highspeed",
                "minimax-m2-7", "minimax-m2-7-highspeed"
            ],
            context: 204_800
        )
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

        add(
            [
                "amazon-nova-premier", "amazon-nova-premier-v1",
                "amazon.nova-premier-v1:0", "us.amazon.nova-premier-v1:0"
            ],
            context: 1_000_000,
            output: 25_000
        )
        add(
            [
                "amazon-nova-2-lite-v1", "amazon.nova-2-lite-v1:0",
                "us.amazon.nova-2-lite-v1:0", "eu.amazon.nova-2-lite-v1:0",
                "jp.amazon.nova-2-lite-v1:0", "global.amazon.nova-2-lite-v1:0"
            ],
            context: 1_000_000,
            output: 65_000
        )
        add(
            [
                "amazon-nova-pro", "amazon-nova-pro-v1", "amazon.nova-pro-v1:0",
                "us.amazon.nova-pro-v1:0", "eu.amazon.nova-pro-v1:0",
                "amazon-nova-lite", "amazon-nova-lite-v1", "amazon.nova-lite-v1:0",
                "us.amazon.nova-lite-v1:0", "eu.amazon.nova-lite-v1:0"
            ],
            context: 300_000,
            output: 5_000
        )
        add(
            [
                "amazon-nova-micro", "amazon-nova-micro-v1", "amazon.nova-micro-v1:0",
                "us.amazon.nova-micro-v1:0", "eu.amazon.nova-micro-v1:0"
            ],
            context: 128_000,
            output: 5_000
        )

        add(["doubao-seed-evolving"], context: 1_024_000, output: 256_000)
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
        add(["doubao-seed-character-260628"], context: 128_000, output: 32_000)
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
        ContextCatalogPattern(prefix: "mistral-large", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "mistral-medium", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "mistral-small", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "codestral", contextWindowTokens: 256_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "magistral", contextWindowTokens: 128_000, outputTokenLimit: 16_384),
        ContextCatalogPattern(prefix: "mixtral-", contextWindowTokens: 32_768, outputTokenLimit: 8_192),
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
        ContextCatalogPattern(prefix: "hunyuan-", contextWindowTokens: 128_000, outputTokenLimit: 8_192)
    ]

    static func explicitContextWindow(from model: String) -> Int? {
        let unitPatterns: [(pattern: String, multiplier: Double)] = [
            (#"(?i)\b(\d+(?:\.\d+)?)\s*m(?:illion)?(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000_000),
            (#"(?i)\b(\d+(?:\.\d+)?)\s*k(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000),
            (#"(?i)\b(\d+(?:\.\d+)?)[-_ ]?m(?:illion)?(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000_000),
            (#"(?i)\b(\d+(?:\.\d+)?)[-_ ]?k(?:[-_ ]?(?:tokens?|context|ctx|window))?\b"#, 1_000)
        ]

        for entry in unitPatterns {
            guard let value = firstNumberMatching(entry.pattern, in: model) else {
                continue
            }
            return Int(value * entry.multiplier)
        }

        let integerPatterns = [
            #"(?i)\b(?:context|ctx|window|tokens?)[-_ ]*(\d{4,7})\b"#,
            #"(?i)\b(\d{4,7})[-_ ]*(?:context|ctx|window|tokens?)\b"#
        ]

        for pattern in integerPatterns {
            guard let value = firstNumberMatching(pattern, in: model) else {
                continue
            }
            let integer = Int(value)
            if integer >= minimumManualContextWindowTokens {
                return integer
            }
        }

        return nil
    }

    private static func firstNumberMatching(_ pattern: String, in text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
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
