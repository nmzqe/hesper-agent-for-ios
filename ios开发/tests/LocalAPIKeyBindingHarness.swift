import Foundation

@main
struct LocalAPIKeyBindingHarness {
    private static var passed = 0
    private static var failed = 0

    static func main() throws {
        let configurationID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let otherConfigurationID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let unboundConfigurationID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let bindingName = LocalAPIKeyBindingStore.bindingName(for: configurationID)
        let otherBindingName = LocalAPIKeyBindingStore.bindingName(for: otherConfigurationID)

        expect(
            bindingName == "WENXIA_API_KEY_11111111_1111_1111_1111_111111111111",
            "binding name is derived from the canonical configuration UUID"
        )

        let store = LocalAPIKeyBindingStore.from(
            environment: [
                bindingName: "  unit-test-key-alpha  ",
                "QWEN_API_KEY": "unit-test-generic-qwen-key",
                "WENXIA_OPENAI_API_KEY": "unit-test-generic-openai-key",
                "WENXIA_API_KEY_NOT_A_UUID": "unit-test-malformed-key"
            ],
            fileContents: [
                "/synthetic/.qwen/settings.json": """
                {"env":{"\(bindingName)":"unit-test-key-alpha","QWEN_API_KEY":"unit-test-generic-qwen-key"}}
                """,
                "/synthetic/.codex/config.toml": """
                [env]
                \(otherBindingName) = 'unit-test-key-beta'
                QWEN_API_KEY = "unit-test-generic-qwen-key"
                """
            ]
        )

        expect(
            store.apiKey(for: configurationID) == "unit-test-key-alpha",
            "matching UUID binding is imported and whitespace is trimmed"
        )
        expect(
            store.apiKey(for: otherConfigurationID) == "unit-test-key-beta",
            "matching UUID binding in a CLI file is imported"
        )
        expect(
            store.apiKey(for: unboundConfigurationID) == nil,
            "an unbound configuration receives no key"
        )
        expect(
            store.apiKey(for: unboundConfigurationID) == nil,
            "generic provider variables cannot be assigned by guessing"
        )
        expect(
            store.apiKey(for: configurationID) != "unit-test-generic-qwen-key",
            "a provider-wide variable cannot replace an explicit UUID value"
        )
        expect(
            store.apiKey(for: configurationID) != "unit-test-malformed-key",
            "malformed UUID bindings are ignored"
        )
        expect(
            store.apiKeyToImport(
                for: configurationID,
                existingAPIKey: "already-entered-key"
            ) == nil,
            "an existing Keychain value is never overwritten"
        )
        expect(
            store.apiKeyToImport(
                for: configurationID,
                existingAPIKey: "   "
            ) == "unit-test-key-alpha",
            "an empty Keychain slot can receive its explicit binding"
        )

        let conflictingStore = LocalAPIKeyBindingStore.from(
            environment: [bindingName: "unit-test-key-one"],
            fileContents: [
                "/synthetic/.claude.json": "{\"\(bindingName)\":\"unit-test-key-two\"}"
            ]
        )
        expect(
            conflictingStore.apiKey(for: configurationID) == nil,
            "different values for one UUID fail closed"
        )
        expect(
            conflictingStore.conflictedIDs.contains(configurationID),
            "conflicting UUID is explicitly marked as conflicted"
        )

        let ignoredValuesStore = LocalAPIKeyBindingStore.from(
            environment: [
                bindingName: "[REDACTED]",
                otherBindingName: "   "
            ],
            fileContents: [:]
        )
        expect(
            ignoredValuesStore.apiKey(for: configurationID) == nil
                && ignoredValuesStore.apiKey(for: otherConfigurationID) == nil,
            "empty and redacted values are ignored"
        )

        try testFixedSimulatorSourcesAndNoRootCredentialFile(
            configurationID: configurationID,
            otherConfigurationID: otherConfigurationID
        )
        try auditImportImplementation()

        print("LocalAPIKeyBindingHarness: \(passed)/\(passed + failed) passed")
        if failed > 0 {
            Foundation.exit(1)
        }
    }

    private static func testFixedSimulatorSourcesAndNoRootCredentialFile(
        configurationID: UUID,
        otherConfigurationID: UUID
    ) throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("wenxia-key-binding-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let simulatorBinding = LocalAPIKeyBindingStore.bindingName(for: configurationID)
        let rootOnlyBinding = LocalAPIKeyBindingStore.bindingName(for: otherConfigurationID)
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".qwen", isDirectory: true),
            withIntermediateDirectories: true
        )
        try "{\"env\":{\"\(simulatorBinding)\":\"unit-test-simulator-key\"}}"
            .write(
                to: home.appendingPathComponent(".qwen/settings.json"),
                atomically: true,
                encoding: .utf8
            )
        try "unit-test-root-file-must-not-be-read\n"
            .appending("\(rootOnlyBinding)=unit-test-root-key\n")
            .write(
                to: home.appendingPathComponent("url apikey.md"),
                atomically: true,
                encoding: .utf8
            )

        let loaded = LocalAPIKeyBindingStore.load(
            environment: ["SIMULATOR_HOST_HOME": home.path]
        )
        expect(
            loaded.apiKey(for: configurationID) == "unit-test-simulator-key",
            "only the fixed simulator CLI locations are considered"
        )
        expect(
            loaded.apiKey(for: otherConfigurationID) == nil,
            "a root url apikey.md file is not part of the import path"
        )
    }

    private static func auditImportImplementation() throws {
        let importSource = try String(
            contentsOfFile: "Wenxia/Services/ChatStore+LocalAPIKeyImport.swift",
            encoding: .utf8
        )
        let bindingSource = try String(
            contentsOfFile: "Wenxia/Services/DebugAPIKeyBinding.swift",
            encoding: .utf8
        )

        expect(
            importSource.contains("#if DEBUG")
                && importSource.contains("LocalAPIKeyBindingStore.load")
                && importSource.contains("apiKeyToImport"),
            "automatic import remains confined to the Debug UUID-binding path"
        )
        expect(
            !importSource.contains("name.lowercased()")
                && !importSource.contains("baseURL.lowercased()")
                && !importSource.contains("model.lowercased()")
                && !bindingSource.contains("contains(\"qwen\")")
                && !bindingSource.contains("contains(\"claude\")"),
            "provider names, model names and URLs are not used for key assignment"
        )
        expect(
            !bindingSource.contains("url apikey.md")
                && !importSource.contains("print(")
                && !bindingSource.contains("print("),
            "no root credential file or raw key logging is introduced"
        )
        expect(
            importSource.contains("keychain.readAPIKey(for: configuration.id)"),
            "the importer checks the existing Keychain slot before writing"
        )
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ label: String) {
        if condition() {
            passed += 1
            print("PASS: \(label)")
        } else {
            failed += 1
            print("FAIL: \(label)")
        }
    }
}
