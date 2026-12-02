import Foundation

#if DEBUG

/// The only supported bridge between a local development credential and an
/// app configuration.  The configuration UUID is the identity; provider
/// names, model names and URLs are deliberately not part of the lookup.
struct LocalAPIKeyBindingStore: Sendable {
    static let environmentPrefix = "WENXIA_API_KEY_"

    private var values: [UUID: String] = [:]
    private var conflictedConfigurationIDs = Set<UUID>()

    static func bindingName(for configurationID: UUID) -> String {
        let normalizedUUID = configurationID.uuidString.replacingOccurrences(of: "-", with: "_")
        return environmentPrefix + normalizedUUID
    }

    /// Loads explicitly bound values from the process environment and the
    /// three supported local CLI files.  No provider-wide variable is read.
    static func load(environment: [String: String]) -> Self {
        var store = Self()
        store.merge(environment)

        for home in hostHomeCandidates(environment: environment) {
            let paths = [
                home + "/.qwen/settings.json",
                home + "/.codex/config.toml",
                home + "/.claude.json"
            ]
            for path in paths {
                guard let data = FileManager.default.contents(atPath: path),
                      let text = String(data: data, encoding: .utf8) else {
                    continue
                }
                store.merge(text: text)
            }
        }

        return store
    }

    /// Test-only construction path.  Keeping file contents injectable makes
    /// the parser testable without touching a user's home directory or any
    /// real credential file.
    static func from(
        environment: [String: String],
        fileContents: [String: String]
    ) -> Self {
        var store = Self()
        store.merge(environment)
        for path in fileContents.keys.sorted() {
            if let text = fileContents[path] {
                store.merge(text: text)
            }
        }
        return store
    }

    func apiKey(for configurationID: UUID) -> String? {
        guard !conflictedConfigurationIDs.contains(configurationID) else {
            return nil
        }
        return values[configurationID]
    }

    /// A manually stored Keychain value always wins.  Automatic import is
    /// allowed only for an empty slot and a non-conflicted UUID binding.
    func apiKeyToImport(
        for configurationID: UUID,
        existingAPIKey: String
    ) -> String? {
        guard existingAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return apiKey(for: configurationID)
    }

    var conflictedIDs: Set<UUID> {
        conflictedConfigurationIDs
    }

    private mutating func merge(_ environment: [String: String]) {
        for key in environment.keys.sorted() {
            // Do not even inspect values for provider-wide variables.  The
            // process environment can contain credentials for unrelated
            // tools; only the explicit UUID-shaped name is in scope.
            guard Self.configurationID(forBindingName: key) != nil else {
                continue
            }
            guard let value = environment[key] else {
                continue
            }
            add(value: value, forBindingName: key)
        }
    }

    private mutating func merge(text: String) {
        // JSON is used by Qwen and Claude.  Walk nested objects so an explicit
        // binding remains valid wherever the CLI stores its env dictionary.
        if let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) {
            merge(jsonObject: object)
        }

        // Codex's TOML (and simple TOML-like env blocks) use key = value.
        // Only the explicit WENXIA_API_KEY_<UUID> key shape is considered.
        let pattern = #"(?m)^\s*(WENXIA_API_KEY_[A-Za-z0-9_]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s#]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in regex.matches(in: text, range: range) {
            guard let keyRange = Range(match.range(at: 1), in: text) else {
                continue
            }
            let key = String(text[keyRange])

            for valueIndex in 2...4 {
                guard let valueRange = Range(match.range(at: valueIndex), in: text) else {
                    continue
                }
                self.add(value: String(text[valueRange]), forBindingName: key)
                break
            }
        }
    }

    private mutating func merge(jsonObject: Any) {
        if let dictionary = jsonObject as? [String: Any] {
            for key in dictionary.keys.sorted() {
                guard let value = dictionary[key] else {
                    continue
                }
                if Self.configurationID(forBindingName: key) != nil,
                   let stringValue = value as? String {
                    add(value: stringValue, forBindingName: key)
                }
                merge(jsonObject: value)
            }
            return
        }

        if let array = jsonObject as? [Any] {
            for value in array {
                merge(jsonObject: value)
            }
        }
    }

    private mutating func add(value: String, forBindingName bindingName: String) {
        guard let configurationID = Self.configurationID(forBindingName: bindingName),
              let normalizedValue = Self.normalizedValue(value),
              !conflictedConfigurationIDs.contains(configurationID) else {
            return
        }

        if let existingValue = values[configurationID], existingValue != normalizedValue {
            // Different sources disagree.  Do not choose one and do not write
            // either value to Keychain: ambiguity must fail closed.
            values.removeValue(forKey: configurationID)
            conflictedConfigurationIDs.insert(configurationID)
            return
        }

        values[configurationID] = normalizedValue
    }

    private static func configurationID(forBindingName bindingName: String) -> UUID? {
        guard bindingName.hasPrefix(environmentPrefix) else {
            return nil
        }

        let suffix = String(bindingName.dropFirst(environmentPrefix.count))
        let uuidText = suffix.replacingOccurrences(of: "_", with: "-")
        guard let configurationID = UUID(uuidString: uuidText),
              bindingName == Self.bindingName(for: configurationID) else {
            // The canonical uppercase UUID spelling is intentional.  It
            // prevents multiple spellings from becoming separate bindings.
            return nil
        }
        return configurationID
    }

    private static func normalizedValue(_ value: String) -> String? {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized != "[REDACTED]" else {
            return nil
        }
        return normalized
    }

    private static func hostHomeCandidates(environment: [String: String]) -> [String] {
        // The simulator launcher explicitly supplies SIMULATOR_HOST_HOME.
        // Restricting local-file access to that marker prevents a real iPhone
        // from probing arbitrary /Users paths and keeps the bridge clearly
        // simulator-only.  Explicit environment bindings still work in a
        // Debug device launch if a developer intentionally injects them.
        guard let hostHome = environment["SIMULATOR_HOST_HOME"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !hostHome.isEmpty else {
            return []
        }
        return [hostHome]
    }
}

#endif
