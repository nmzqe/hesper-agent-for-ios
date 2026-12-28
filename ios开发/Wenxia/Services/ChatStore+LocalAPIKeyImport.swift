import Foundation

// MARK: - Local API key import

#if DEBUG
extension ChatStore {
    func importLocalAPIKeysIfAvailable(for settings: AppSettings) {
        let environment = ProcessInfo.processInfo.environment
        let localKeys = LocalAPIKeyBindingStore.load(environment: environment)

        for configuration in settings.configurations {
            let existingAPIKey = keychain.readAPIKey(for: configuration.id)
            guard let apiKey = localKeys.apiKeyToImport(
                for: configuration.id,
                existingAPIKey: existingAPIKey
            ) else {
                continue
            }
            keychain.saveAPIKey(apiKey, for: configuration.id)
        }
    }
}
#endif
