import Foundation
import OSLog

struct ProviderSettingsRepositorySnapshot {
    var settings: AppSettings
    var favoriteFolders: [FavoriteFolder]
    var parameterSupport: ModelParameterSupport
    var warningMessage: String?
}

enum ProviderSettingsRepositoryLoadResult {
    case success(ProviderSettingsRepositorySnapshot)
    case temporarilyUnavailable
}

struct ProviderSettingsRepositorySaveResult {
    var succeeded: Bool
    var warningMessage: String?
}

enum ProviderSettingsRepositoryProbeResult: Equatable {
    case containsData
    case empty
    case temporarilyUnavailable
    case structurallyDamaged
}

final class ProviderSettingsFileRepository {
    private static let schemaVersion = 1

    private struct GeneralSettings: Codable, Equatable {
        var theme: AppTheme
        /// 可选：第 62 条以前的 settings.json 没有这一项，读出来为空时用默认配色（`AppPalette.defaultPalette`）。
        var palette: AppPalette?
        var accentColor: AppAccentColor
        var fontSize: AppFontSize
        var showMessageStats: Bool
        var messageStatItems: [MessageStatItem]
        /// 可选：第 141 条以前没有，读出来为空时显示。
        var showsComposerNote: Bool?
        /// 可选：第 138 条两个提醒以前没有，读出来为空时关（11-11 第 173 条拿掉了定位保活，旧文件里的那项读的时候忽略）。
        var stepDoneSound: Bool?
        var finishAlert: Bool?
        /// 可选：第 173 条常亮以前没有，读出来为空时开。
        var keepScreenAwake: Bool?
        var contextCompactionMode: ContextCompactionMode
        var persistentMemoryMode: PersistentMemoryMode
        var textEncodingSettings: TextEncodingSettings?
        var systemPromptTemplates: [PromptTemplate]
        var promptTemplates: [PromptTemplate]
        /// 可选：旧的 settings.json 没有这一项，读出来为空时按"要提示"处理。
        var asksBeforeUndoingMemory: Bool?
        /// 可选：第 67 条以前的 settings.json 没有这一项，读出来为空时按"要撤销"处理。
        var undoesMemoryOnRetry: Bool?
        /// 可选：第 104、103 条以前没有，读出来为空时用默认（开、Safari）。
        var explicitPromptCacheEnabled: Bool?
        var linkOpenMode: LinkOpenMode?
        /// 可选：第 111 条以前没有，读出来为空时用默认（参数不传入，图片、联网自动探测）。
        var parameterProbeMode: CapabilityProbeMode?
        var imageInputProbeMode: CapabilityProbeMode?
        var webSearchProbeMode: CapabilityProbeMode?
        /// 可选：自动重试次数、三个工具权限、浏览器"这一类以后不再问"原来没写进来，重开 App 回默认（第 67 条⑤补上）；
        /// 旧的 settings.json 没有，读出来为空时用默认。
        var autoRetryCount: Int?
        var browserPermission: ToolPermissionLevel?
        var javaScriptPermission: ToolPermissionLevel?
        var conversationSearchPermission: ToolPermissionLevel?
        /// 可选：第 81 条以前没有，读出来为空时用默认（询问、只用自己这个对话的文件夹）。
        var fileReadPermission: ToolPermissionLevel?
        var fileWritePermission: ToolPermissionLevel?
        var allConversationFilesAccessible: Bool?
        /// 可选：第 83 条以前没有，读出来为空时用默认（询问，每个对话问一次）。
        var userFilesPermission: ToolPermissionLevel?
        /// 可选：第 116、117 条以前没有，读出来为空时用默认（询问）。
        var remindersPermission: ToolPermissionLevel?
        var alarmsPermission: ToolPermissionLevel?
        /// 可选：第 256 条（11-27 修）：网页下载、网页上传两项权限和浏览器搜索引擎（第 184、186 条加的）原来没写进来，
        /// 重开 App 回到默认；旧的 settings.json 没有，读出来为空时用默认（询问、询问、必应）。
        /// 搜索引擎存原始字符串：以后加了新的搜索引擎、旧版本读到认不出的名字时按必应，不让整份设置读不出来。
        var webDownloadPermission: ToolPermissionLevel?
        var webUploadPermission: ToolPermissionLevel?
        var browserSearchEngine: String?
        var browserSkippedAskCategories: [BrowserActionCategory]?
        /// 可选：确认过"始终"的工具组（第 68 条）；旧的 settings.json 没有，读出来为空（设成"始终"的第一次用先问）。
        var confirmedAlwaysToolGroups: [AdvancedTools.PermissionGroup]?
        /// 可选：Agent 模式"完全权限"（第 255 条）；旧的 settings.json 没有，读出来为空时是关。
        var fullAgentPermission: Bool?
        /// 可选：首页显示什么（第 64 条）；旧的 settings.json 没有，用默认（两个小组件都开）。
        var homeScreen: HomeScreenSettings?
        /// 可选：2.0 的子代理模型范围、SSH 服务器 / 权限 / 须知已接受（第 330 条 12-14 补：2.0 加设置时漏了，
        /// 重开 App 回默认、服务器列表变空）。旧的 settings.json 没有，读出来为空时用默认（只用主模型、没有服务器、询问、没接受）。
        /// 模型范围存原始字符串：以后加了新选项、旧版本读到认不出的按"只用主模型"，不让整份设置读不出来（同搜索引擎）。
        var subagentModelPolicy: String?
        var sshServers: [SSHServer]?
        var sshServerDrafts: [SSHServer]?
        var sshPermission: ToolPermissionLevel?
        var sshNoticeAccepted: Bool?
        /// 可选：第 344 条 SSH 高危命令"一直允许"；旧的 settings.json 没有，读出来为空时是关（每次问）。
        var sshHighRiskAlwaysAllowed: Bool?

        init(settings: AppSettings) {
            theme = settings.theme
            palette = settings.palette
            accentColor = settings.accentColor
            fontSize = settings.fontSize
            showMessageStats = settings.showMessageStats
            messageStatItems = settings.messageStatItems.sorted { $0.rawValue < $1.rawValue }
            showsComposerNote = settings.showsComposerNote
            stepDoneSound = settings.stepDoneSound
            finishAlert = settings.finishAlert
            keepScreenAwake = settings.keepScreenAwake
            contextCompactionMode = settings.contextCompactionMode
            persistentMemoryMode = settings.persistentMemoryMode
            textEncodingSettings = settings.textEncodingSettings
            systemPromptTemplates = settings.systemPromptTemplates
            promptTemplates = settings.promptTemplates
            asksBeforeUndoingMemory = settings.asksBeforeUndoingMemory
            undoesMemoryOnRetry = settings.undoesMemoryOnRetry
            explicitPromptCacheEnabled = settings.explicitPromptCacheEnabled
            linkOpenMode = settings.linkOpenMode
            parameterProbeMode = settings.parameterProbeMode
            imageInputProbeMode = settings.imageInputProbeMode
            webSearchProbeMode = settings.webSearchProbeMode
            autoRetryCount = settings.autoRetryCount
            browserPermission = settings.browserPermission
            javaScriptPermission = settings.javaScriptPermission
            conversationSearchPermission = settings.conversationSearchPermission
            fileReadPermission = settings.fileReadPermission
            fileWritePermission = settings.fileWritePermission
            userFilesPermission = settings.userFilesPermission
            remindersPermission = settings.remindersPermission
            alarmsPermission = settings.alarmsPermission
            webDownloadPermission = settings.webDownloadPermission
            webUploadPermission = settings.webUploadPermission
            browserSearchEngine = settings.browserSearchEngine.rawValue
            allConversationFilesAccessible = settings.allConversationFilesAccessible
            browserSkippedAskCategories = settings.browserSkippedAskCategories.sorted { $0.rawValue < $1.rawValue }
            confirmedAlwaysToolGroups = settings.confirmedAlwaysToolGroups.sorted { $0.rawValue < $1.rawValue }
            fullAgentPermission = settings.fullAgentPermission
            homeScreen = settings.homeScreen
            subagentModelPolicy = settings.subagentModelPolicy.rawValue
            sshServers = settings.sshServers
            sshServerDrafts = settings.sshServerDrafts
            sshPermission = settings.sshPermission
            sshNoticeAccepted = settings.sshNoticeAccepted
            sshHighRiskAlwaysAllowed = settings.sshHighRiskAlwaysAllowed
        }

        func makeSettings(
            configurations: [APIConfiguration],
            activeConfigurationID: UUID?
        ) -> AppSettings {
            var settings = AppSettings(
                configurations: configurations,
                activeConfigurationID: activeConfigurationID,
                theme: theme,
                palette: palette ?? .defaultPalette,
                accentColor: accentColor,
                fontSize: fontSize,
                showMessageStats: showMessageStats,
                messageStatItems: Set(messageStatItems),
                showsComposerNote: showsComposerNote ?? true,
                stepDoneSound: stepDoneSound ?? false,
                finishAlert: finishAlert ?? false,
                keepScreenAwake: keepScreenAwake ?? true,
                contextCompactionMode: contextCompactionMode,
                persistentMemoryMode: persistentMemoryMode,
                textEncodingSettings: textEncodingSettings ?? .defaults,
                systemPromptTemplates: systemPromptTemplates,
                promptTemplates: promptTemplates,
                autoRetryCount: autoRetryCount.map { min(max($0, 0), 5) } ?? 5,
                asksBeforeUndoingMemory: asksBeforeUndoingMemory ?? true,
                undoesMemoryOnRetry: undoesMemoryOnRetry ?? true,
                explicitPromptCacheEnabled: explicitPromptCacheEnabled ?? true,
                linkOpenMode: linkOpenMode ?? .safari,
                parameterProbeMode: parameterProbeMode ?? .omitted,
                imageInputProbeMode: imageInputProbeMode ?? .automatic,
                webSearchProbeMode: webSearchProbeMode ?? .automatic,
                browserPermission: browserPermission ?? .ask,
                browserSkippedAskCategories: Set(browserSkippedAskCategories ?? []),
                browserSearchEngine: browserSearchEngine.flatMap(BrowserSearchEngine.init(rawValue:)) ?? .bing,
                javaScriptPermission: javaScriptPermission ?? .always,
                conversationSearchPermission: conversationSearchPermission ?? .always,
                userFilesPermission: userFilesPermission ?? .ask,
                fileReadPermission: fileReadPermission ?? .ask,
                fileWritePermission: fileWritePermission ?? .ask,
                remindersPermission: remindersPermission ?? .ask,
                alarmsPermission: alarmsPermission ?? .ask,
                webDownloadPermission: webDownloadPermission ?? .ask,
                webUploadPermission: webUploadPermission ?? .ask,
                allConversationFilesAccessible: allConversationFilesAccessible ?? false,
                confirmedAlwaysToolGroups: Set(confirmedAlwaysToolGroups ?? []),
                fullAgentPermission: fullAgentPermission ?? false,
                homeScreen: homeScreen ?? .defaults
            )
            settings.subagentModelPolicy = subagentModelPolicy.flatMap(SubagentModelPolicy.init(rawValue:)) ?? .mainModelOnly
            settings.sshServers = sshServers ?? []
            settings.sshServerDrafts = sshServerDrafts ?? []
            settings.sshPermission = sshPermission ?? .ask
            settings.sshNoticeAccepted = sshNoticeAccepted ?? false
            settings.sshHighRiskAlwaysAllowed = sshHighRiskAlwaysAllowed ?? false
            return settings
        }

        static let defaults = GeneralSettings(settings: .defaults)
    }

    private struct SettingsEnvelope: Codable, Equatable {
        var schemaVersion: Int
        var orderedProviderIDs: [UUID]
        var activeProviderID: UUID?
        var general: GeneralSettings
        var committedAt: Date
    }

    private struct SupplierEnvelope: Codable, Equatable {
        var schemaVersion: Int
        var providerID: UUID
        var name: String
        var baseURL: String
        var orderedModelIDs: [UUID]
        var selectedModelID: UUID?
        var committedAt: Date
    }

    private struct ModelEnvelope: Codable, Equatable {
        var schemaVersion: Int
        var providerID: UUID
        var modelID: UUID
        var modelName: String
        var configuration: APIConfiguration
        var modifiedAt: Date
    }

    private struct CapabilityEnvelope: Codable, Equatable {
        var schemaVersion: Int
        var providerID: UUID
        var modelID: UUID
        var modelName: String
        var support: ModelParameterSupportSlice
    }

    private struct FavoriteManifest: Codable, Equatable {
        var schemaVersion: Int
        var orderedFolderIDs: [UUID]
        var committedAt: Date
    }

    private struct FavoriteEnvelope: Codable, Equatable {
        var schemaVersion: Int
        var folderID: UUID
        var folder: FavoriteFolder
    }

    private struct StoredProvider: Equatable {
        var supplier: SupplierEnvelope
        var models: [UUID: ModelEnvelope]
    }

    private struct Directories {
        var root: URL
        var providers: URL
        var favorites: URL
        var favoriteFolders: URL
        var quarantine: URL
        var settings: URL
        var favoriteManifest: URL
    }

    private struct ReadOutcome<Value> {
        var value: Value?
        var recoveredFromBackup = false
        var isolatedUnreadable = false
        var protectedUnreadable = false
        var incompatibleSchemaVersion: Int? = nil
    }

    private struct SchemaVersionProbe: Decodable {
        let schemaVersion: Int
    }

    private enum DecodedStoredFile<Value> {
        case missing
        case valid(value: Value, data: Data)
        case invalid(Error)
    }

    private struct RepositoryAccessError: LocalizedError {
        let underlying: Error

        var errorDescription: String? {
            underlying.localizedDescription
        }
    }

    private enum RepositoryError: LocalizedError {
        case incompatibleSchema(Int)
        case duplicateID
        case identityMismatch
        case protectedFile
        case noStoredProvider
        case unexpectedFileType
        case commitVerificationFailed

        var errorDescription: String? {
            switch self {
            case let .incompatibleSchema(version):
                return "不兼容的设置存储版本：\(version)"
            case .duplicateID:
                return "存储清单包含重复 ID"
            case .identityMismatch:
                return "目录、文件名和文件内容的 ID 不一致"
            case .protectedFile:
                return "原文件无法安全隔离，本次不会覆盖"
            case .noStoredProvider:
                return "供应商没有可恢复的模型配置"
            case .unexpectedFileType:
                return "预期的设置文件不是普通文件"
            case .commitVerificationFailed:
                return "设置清单写入后校验失败"
            }
        }
    }

    private let fileManager: FileManager
    private let rootDirectoryOverride: URL?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let logger = Logger(subsystem: "local.wenxia.app", category: "ProviderSettingsStorage")
    private var committedSettingsEnvelope: SettingsEnvelope?
    private var committedProviders: [UUID: StoredProvider] = [:]
    private var committedFavorites: [UUID: FavoriteFolder] = [:]
    private var committedFavoriteManifest: FavoriteManifest?
    private var settingsWriteIsBlocked = false
    private var favoritesManifestWriteIsBlocked = false
    private var protectedProviderIDs = Set<UUID>()
    private var protectedModelPaths = Set<String>()
    private var protectedCapabilityPaths = Set<String>()
    private var protectedFavoritePaths = Set<String>()

    init(fileManager: FileManager = .default, rootDirectory: URL? = nil) {
        self.fileManager = fileManager
        rootDirectoryOverride = rootDirectory
        encoder = JSONEncoder()
        decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let bitPattern = String(date.timeIntervalSinceReferenceDate.bitPattern, radix: 16)
            try container.encode("reference-date-bits:\(bitPattern)")
        }
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let encoded = try container.decode(String.self)
            let prefix = "reference-date-bits:"
            guard encoded.hasPrefix(prefix),
                  let bitPattern = UInt64(encoded.dropFirst(prefix.count), radix: 16) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unsupported settings date encoding"
                )
            }
            return Date(timeIntervalSinceReferenceDate: Double(bitPattern: bitPattern))
        }
        encoder.outputFormatting = [.sortedKeys]
    }

    func probeStoredData() -> ProviderSettingsRepositoryProbeResult {
        do {
            let directories = try storageDirectories()
            let rootItems = try itemNames(in: directories.root)
            let providerItems = try itemNames(in: directories.providers)
            let favoriteItems = try itemNames(in: directories.favorites)
            let favoriteFolderItems = try itemNames(in: directories.favoriteFolders)
            let quarantineItems = try itemNames(in: directories.quarantine)

            let rootHasStoredData = rootItems.contains {
                !["Providers", "Favorites", "Quarantine"].contains($0)
            }
            let favoritesHaveStoredData = favoriteItems.contains { $0 != "Folders" }
            if rootHasStoredData
                || !providerItems.isEmpty
                || favoritesHaveStoredData
                || !favoriteFolderItems.isEmpty
                || !quarantineItems.isEmpty {
                return .containsData
            }
            return .empty
        } catch {
            let result: ProviderSettingsRepositoryProbeResult =
                hasNonDirectoryAtExpectedStorageDirectoryPath()
                    ? .structurallyDamaged
                    : .temporarilyUnavailable
            logger.error(
                "Unable to inspect provider settings repository: \(error.localizedDescription, privacy: .public)"
            )
            return result
        }
    }

    func archiveStructurallyDamagedRepository() -> Bool {
        guard markRepositoryEstablished() else {
            return false
        }
        guard let root = try? storageRootURL(createApplicationSupportDirectory: false),
              fileManager.fileExists(atPath: root.path) else {
            return false
        }
        let timestamp = Int(Date().timeIntervalSince1970 * 1_000)
        let archive = root.deletingLastPathComponent().appendingPathComponent(
            "Settings-v1-damaged-\(timestamp)-\(UUID().uuidString.lowercased())"
        )
        do {
            try fileManager.moveItem(at: root, to: archive)
            return true
        } catch {
            logger.error(
                "Unable to archive structurally damaged provider settings repository: \(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    func emptyRepositoryCanClearLegacyAPIKeys() -> Bool {
        do {
            let root = try storageRootURL(createApplicationSupportDirectory: false)
            let parent = root.deletingLastPathComponent()
            if try itemExists(at: repositoryEstablishedMarkerURL()) {
                return false
            }
            let siblingNames = try itemNames(in: parent)
            return !siblingNames.contains { $0.hasPrefix("Settings-v1-damaged-") }
        } catch {
            logger.error(
                "Unable to confirm fresh provider settings installation: \(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    @discardableResult
    func markRepositoryEstablished() -> Bool {
        do {
            let marker = try repositoryEstablishedMarkerURL()
            if try itemExists(at: marker) {
                return true
            }
            try Data("established\n".utf8).write(to: marker, options: .atomic)
            return true
        } catch {
            logger.error(
                "Unable to mark provider settings repository as established: \(error.localizedDescription, privacy: .public)"
            )
            return false
        }
    }

    func loadSnapshot() -> ProviderSettingsRepositoryLoadResult {
        resetLoadState()
        var warnings: [String] = []

        do {
            let directories = try storageDirectories()
            let settingsOutcome = try readRecoverable(
                from: directories.settings,
                quarantineDirectory: directories.quarantine,
                decode: decodeSettingsEnvelope
            )
            if settingsOutcome.recoveredFromBackup {
                appendUnique("普通设置已从上次成功版本恢复。", to: &warnings)
            }
            if settingsOutcome.isolatedUnreadable {
                appendUnique("普通设置文件无法读取，原文件已移入隔离区。", to: &warnings)
            }
            if settingsOutcome.protectedUnreadable,
               settingsOutcome.incompatibleSchemaVersion == nil {
                settingsWriteIsBlocked = true
                appendUnique("普通设置文件无法读取且不能安全隔离，本次运行不会覆盖它。", to: &warnings)
            }
            if let version = settingsOutcome.incompatibleSchemaVersion {
                settingsWriteIsBlocked = true
                appendUnique(incompatibleSchemaWarning(for: "普通设置", version: version), to: &warnings)
            }

            let authoritativeProviderIDs = settingsOutcome.value?.orderedProviderIDs
            let providers = try loadProviders(
                from: directories,
                authoritativeProviderIDs: authoritativeProviderIDs,
                warnings: &warnings
            )
            committedProviders = providers
            var configurations: [APIConfiguration]
            if let authoritativeProviderIDs {
                configurations = authoritativeProviderIDs.map { providerID in
                    if let provider = providers[providerID],
                       let configuration = makeRuntimeConfiguration(provider) {
                        return configuration
                    }
                    return missingRuntimeConfiguration(id: providerID)
                }
            } else {
                let orderedProviders = orderedStoredProviders(providers, preferredOrder: [])
                configurations = orderedProviders.compactMap(makeRuntimeConfiguration)
            }
            // 一个配置都没有就是空的（11-02 起新装的 App 不再放一个空白配置）；存着的供应商一个都读不出来时照旧放一个空白的占位、不许写。
            if configurations.isEmpty, !providers.isEmpty || !protectedProviderIDs.isEmpty {
                configurations = [.blankProvider]
                settingsWriteIsBlocked = true
            }

            let availableProviderIDs = Set(configurations.map(\.id))
            let requestedActiveID = settingsOutcome.value?.activeProviderID
            let activeProviderID = requestedActiveID.flatMap {
                availableProviderIDs.contains($0) ? $0 : nil
            } ?? configurations.first?.id
            let general = settingsOutcome.value?.general ?? .defaults
            let settings = general.makeSettings(
                configurations: configurations,
                activeConfigurationID: activeProviderID
            )
            committedSettingsEnvelope = settingsOutcome.value

            let favoriteFolders = try loadFavoriteFolders(from: directories, warnings: &warnings)
            let parameterSupport = try loadCapabilities(
                providers: providers,
                directories: directories,
                warnings: &warnings
            )

            return .success(
                ProviderSettingsRepositorySnapshot(
                    settings: settings,
                    favoriteFolders: FavoriteFolder.withDefaultFavorite(favoriteFolders),
                    parameterSupport: parameterSupport,
                    warningMessage: warnings.isEmpty ? nil : warnings.joined(separator: "\n\n")
                )
            )
        } catch {
            resetLoadState()
            settingsWriteIsBlocked = true
            favoritesManifestWriteIsBlocked = true
            logger.error("Unable to load provider settings repository: \(error.localizedDescription, privacy: .public)")
            return .temporarilyUnavailable
        }
    }

    func saveSettings(_ settings: AppSettings) -> ProviderSettingsRepositorySaveResult {
        guard !settingsWriteIsBlocked else {
            return saveFailure("本地设置仓库当前处于保护状态，最新设置未写入；原文件没有被覆盖。")
        }

        var warnings: [String] = []
        var saveSucceeded = true

        do {
            let directories = try storageDirectories()
            var desiredProviderIDs = Set<UUID>()
            var effectiveProviders: [UUID: StoredProvider] = [:]
            var effectiveOrder: [UUID] = []

            for configuration in settings.configurations {
                guard desiredProviderIDs.insert(configuration.id).inserted else {
                    saveSucceeded = false
                    appendUnique("发现重复的供应商 ID，重复项没有保存。", to: &warnings)
                    continue
                }

                // 丢失占位项只负责保留 settings.json 中的原 ID。普通后台保存不能
                // 把它悄悄写成一个新的空白供应商；用户真正开始重新填写时，
                // ChatStore 会先把该运行时状态切回 `.available`。
                if configuration.localStorageState == .missing {
                    effectiveOrder.append(configuration.id)
                    continue
                }

                let result = saveProvider(
                    configuration,
                    existing: committedProviders[configuration.id],
                    directories: directories
                )
                if let provider = result.provider {
                    effectiveProviders[configuration.id] = provider
                    effectiveOrder.append(configuration.id)
                }
                if !result.succeeded {
                    saveSucceeded = false
                }
                appendUnique(result.warningMessage, to: &warnings)
            }

            // 先记住待清理对象，但在 settings.json 完整提交并复读确认前，
            // 绝不删除供应商目录。
            let providerIDsPendingCleanup = committedProviders.keys.filter {
                !desiredProviderIDs.contains($0)
            }
            let previouslyListedProviderIDs = Set(
                committedSettingsEnvelope?.orderedProviderIDs ?? Array(committedProviders.keys)
            )
            let removedProviderIDs = previouslyListedProviderIDs.subtracting(desiredProviderIDs)
            let allDesiredProvidersAreRepresented = effectiveOrder.count == settings.configurations.count
                && Set(effectiveOrder) == desiredProviderIDs

            // 新配置或“受保护的丢失占位”如果连一个可提交的供应商表示都没有，
            // 不能继续写一个把该 ID 悄悄删掉的清单。界面和旧清单都保持原样。
            if !allDesiredProvidersAreRepresented {
                appendUnique("有一个供应商配置未能保存，供应商清单保持原样。", to: &warnings)
                return saveResult(succeeded: false, warnings: warnings)
            }

            // 删除必须是一次明确成功的清单提交。若保存仍保留的供应商时已经
            // 出现异常，就停在旧清单，不进入“清单已删、界面却仍保留”的半提交状态。
            if !saveSucceeded, !removedProviderIDs.isEmpty {
                appendUnique("删除未完成，原供应商配置仍然保留，请稍后重试。", to: &warnings)
                return saveResult(succeeded: false, warnings: warnings)
            }

            let availableIDs = Set(effectiveOrder)
            let activeProviderID = settings.activeConfigurationID.flatMap {
                availableIDs.contains($0) ? $0 : nil
            } ?? effectiveOrder.first
            let general = GeneralSettings(settings: settings)
            let previous = committedSettingsEnvelope
            var envelope = SettingsEnvelope(
                schemaVersion: Self.schemaVersion,
                orderedProviderIDs: effectiveOrder,
                activeProviderID: activeProviderID,
                general: general,
                committedAt: Date()
            )
            if let previous,
               previous.schemaVersion == envelope.schemaVersion,
               previous.orderedProviderIDs == envelope.orderedProviderIDs,
               previous.activeProviderID == envelope.activeProviderID,
               previous.general == envelope.general {
                envelope.committedAt = previous.committedAt
            }
            try writeRecoverable(
                envelope,
                to: directories.settings,
                quarantineDirectory: directories.quarantine,
                protectedPaths: [],
                decode: decodeSettingsEnvelope
            )
            do {
                let committedData = try Data(contentsOf: directories.settings)
                guard try decodeSettingsEnvelope(committedData) == envelope else {
                    throw RepositoryError.commitVerificationFailed
                }
            } catch {
                if !rollbackSettingsCommit(
                    to: previous,
                    at: directories.settings,
                    quarantineDirectory: directories.quarantine
                ) {
                    settingsWriteIsBlocked = true
                }
                throw RepositoryError.commitVerificationFailed
            }
            committedSettingsEnvelope = envelope
            committedProviders = effectiveProviders

            // 从这里开始，清单已经是权威状态。目录清理失败只会留下一个
            // 不可见的本地残留，不能把已经成功提交的删除重新判成失败。
            for providerID in providerIDsPendingCleanup {
                guard !protectedProviderIDs.contains(providerID) else {
                    appendUnique("供应商已从清单移除，但受保护的本地残留未能清理。", to: &warnings)
                    continue
                }
                let directory = providerDirectory(for: providerID, in: directories.providers)
                do {
                    guard try itemExists(at: directory) else {
                        continue
                    }
                    try fileManager.removeItem(at: directory)
                } catch {
                    appendUnique("供应商已从清单移除，但本地残留暂未清理。", to: &warnings)
                    logger.error("Unable to remove provider directory after manifest commit: \(error.localizedDescription, privacy: .public)")
                }
            }
        } catch {
            saveSucceeded = false
            appendUnique("普通设置保存失败；已保留上次成功版本。", to: &warnings)
            if settingsWriteIsBlocked {
                appendUnique("设置清单状态无法确认，本次运行已停止继续写入。", to: &warnings)
            }
            logger.error("Unable to save provider settings: \(error.localizedDescription, privacy: .public)")
        }

        return saveResult(succeeded: saveSucceeded, warnings: warnings)
    }

    func saveFavoriteFolders(_ folders: [FavoriteFolder]) -> ProviderSettingsRepositorySaveResult {
        guard !favoritesManifestWriteIsBlocked else {
            return saveFailure("收藏夹仓库当前处于保护状态，最新修改未写入；原文件没有被覆盖。")
        }

        var warnings: [String] = []
        var saveSucceeded = true

        do {
            let directories = try storageDirectories()
            var desiredIDs = Set<UUID>()
            var storedIDs: [UUID] = []
            var effectiveFolders: [UUID: FavoriteFolder] = [:]

            for folder in folders {
                guard desiredIDs.insert(folder.id).inserted else {
                    saveSucceeded = false
                    appendUnique("发现重复的收藏夹 ID，重复项没有保存。", to: &warnings)
                    continue
                }
                let envelope = FavoriteEnvelope(
                    schemaVersion: Self.schemaVersion,
                    folderID: folder.id,
                    folder: folder
                )
                let destination = favoriteFileURL(for: folder.id, in: directories.favoriteFolders)
                do {
                    try writeRecoverable(
                        envelope,
                        to: destination,
                        quarantineDirectory: directories.quarantine,
                        protectedPaths: protectedFavoritePaths,
                        decode: { data in
                            try self.decodeFavoriteEnvelope(data, expectedID: folder.id)
                        }
                    )
                    storedIDs.append(folder.id)
                    effectiveFolders[folder.id] = folder
                } catch {
                    saveSucceeded = false
                    if let previous = committedFavorites[folder.id],
                       fileManager.fileExists(atPath: destination.path)
                        || fileManager.fileExists(atPath: backupURL(for: destination).path) {
                        storedIDs.append(folder.id)
                        effectiveFolders[folder.id] = previous
                    }
                    appendUnique("有一个收藏夹的最新修改未能保存，已保留上次成功版本。", to: &warnings)
                    logger.error("Unable to save favorite folder: \(error.localizedDescription, privacy: .public)")
                }
            }

            let storedFiles = try jsonFiles(in: directories.favoriteFolders)
            for fileURL in storedFiles {
                guard let folderID = UUID(uuidString: fileURL.deletingPathExtension().lastPathComponent),
                      !desiredIDs.contains(folderID),
                      !protectedFavoritePaths.contains(fileURL.path) else {
                    continue
                }
                do {
                    try removePrimaryAndBackup(fileURL)
                } catch {
                    saveSucceeded = false
                    appendUnique("删除收藏夹文件失败，原文件继续保留。", to: &warnings)
                }
            }

            let previous = committedFavoriteManifest
            var manifest = FavoriteManifest(
                schemaVersion: Self.schemaVersion,
                orderedFolderIDs: storedIDs,
                committedAt: Date()
            )
            if let previous,
               previous.schemaVersion == manifest.schemaVersion,
               previous.orderedFolderIDs == manifest.orderedFolderIDs {
                manifest.committedAt = previous.committedAt
            }
            try writeRecoverable(
                manifest,
                to: directories.favoriteManifest,
                quarantineDirectory: directories.quarantine,
                protectedPaths: [],
                decode: decodeFavoriteManifest
            )
            committedFavoriteManifest = manifest
            committedFavorites = effectiveFolders
        } catch {
            saveSucceeded = false
            appendUnique("收藏夹保存失败；已保留上次成功版本。", to: &warnings)
            logger.error("Unable to save favorite folders: \(error.localizedDescription, privacy: .public)")
        }

        return saveResult(succeeded: saveSucceeded, warnings: warnings)
    }

    /// 第 284 条（11-29 用户："claude格式的开/自适应 那个按钮动画有问题 还卡顿"）：`onlyModel` 给了就只存这一个模型的能力文件
    /// （点"开 / 自适应"、点强度只改了它），不再把所有模型的文件都编码、校验、读出来比一遍；也不清理已删模型的旧文件，那个留给全存。
    func saveParameterSupport(
        _ support: ModelParameterSupport,
        onlyModel: ModelKey? = nil
    ) -> ProviderSettingsRepositorySaveResult {
        var warnings: [String] = []
        var saveSucceeded = true

        do {
            let directories = try storageDirectories()
            for provider in committedProviders.values {
                if let onlyModel, provider.supplier.providerID != onlyModel.configID {
                    continue
                }
                // 供应商目录中只要存在需要保护的未来/不可读公共结构，就不再
                // 向该目录写入派生能力文件；读取到的原文件全部保持原样。
                guard !protectedProviderIDs.contains(provider.supplier.providerID) else {
                    continue
                }
                let providerDirectories = try storageDirectories(
                    for: provider.supplier.providerID,
                    in: directories.providers
                )
                let validModelIDs = Set(provider.models.keys)

                for modelID in provider.supplier.orderedModelIDs {
                    guard let model = provider.models[modelID] else {
                        continue
                    }
                    if let onlyModel,
                       model.modelName.trimmingCharacters(in: .whitespacesAndNewlines) != onlyModel.model {
                        continue
                    }
                    let slice = support.storageSlice(
                        configID: provider.supplier.providerID,
                        model: model.modelName
                    )
                    let destination = capabilityFileURL(for: modelID, in: providerDirectories.capabilities)
                    if slice.isEmpty {
                        guard fileManager.fileExists(atPath: destination.path)
                                || fileManager.fileExists(atPath: backupURL(for: destination).path),
                              !protectedCapabilityPaths.contains(destination.path) else {
                            continue
                        }
                        do {
                            try removePrimaryAndBackup(destination)
                        } catch {
                            saveSucceeded = false
                            appendUnique("清理一条模型能力缓存失败，原文件继续保留。", to: &warnings)
                        }
                        continue
                    }

                    let envelope = CapabilityEnvelope(
                        schemaVersion: Self.schemaVersion,
                        providerID: provider.supplier.providerID,
                        modelID: modelID,
                        modelName: model.modelName,
                        support: slice
                    )
                    do {
                        try writeRecoverable(
                            envelope,
                            to: destination,
                            quarantineDirectory: directories.quarantine,
                            protectedPaths: protectedCapabilityPaths,
                            decode: { data in
                                try self.decodeCapabilityEnvelope(
                                    data,
                                    providerID: provider.supplier.providerID,
                                    modelID: modelID,
                                    modelName: model.modelName
                                )
                            }
                        )
                    } catch {
                        saveSucceeded = false
                        appendUnique("有一个模型的能力结果未能保存，已保留上次成功版本。", to: &warnings)
                        logger.error("Unable to save model capability: \(error.localizedDescription, privacy: .public)")
                    }
                }

                guard onlyModel == nil else {
                    continue
                }
                for fileURL in try jsonFiles(in: providerDirectories.capabilities) {
                    guard let modelID = UUID(uuidString: fileURL.deletingPathExtension().lastPathComponent),
                          !validModelIDs.contains(modelID),
                          !protectedCapabilityPaths.contains(fileURL.path) else {
                        continue
                    }
                    do {
                        try removePrimaryAndBackup(fileURL)
                    } catch {
                        saveSucceeded = false
                        appendUnique("清理已删除模型的能力缓存失败，原文件继续保留。", to: &warnings)
                    }
                }
            }
        } catch {
            saveSucceeded = false
            appendUnique("模型能力表保存失败；其他设置文件没有被覆盖。", to: &warnings)
            logger.error("Unable to save parameter support: \(error.localizedDescription, privacy: .public)")
        }

        return saveResult(succeeded: saveSucceeded, warnings: warnings)
    }

    func configuration(providerID: UUID, model: String) -> APIConfiguration? {
        guard let provider = committedProviders[providerID],
              let modelEnvelope = provider.models.values.first(where: {
                  normalizedModelName($0.modelName) == normalizedModelName(model)
              }) else {
            return nil
        }
        return makeRuntimeConfiguration(provider, selectedModelID: modelEnvelope.modelID)
    }

    func saveModelConfiguration(
        _ configuration: APIConfiguration
    ) -> ProviderSettingsRepositorySaveResult {
        guard !settingsWriteIsBlocked else {
            return saveFailure("本地设置仓库当前处于保护状态，当前模型配置未写入；原文件没有被覆盖。")
        }
        guard !protectedProviderIDs.contains(configuration.id),
              var provider = committedProviders[configuration.id],
              let modelID = provider.models.values.first(where: {
                  normalizedModelName($0.modelName) == normalizedModelName(configuration.model)
              })?.modelID,
              let previous = provider.models[modelID] else {
            return saveFailure("找不到当前模型的独立配置文件，本次修改未生效。")
        }

        do {
            let directories = try storageDirectories()
            let providerDirectories = try storageDirectories(
                for: configuration.id,
                in: directories.providers
            )
            let destination = modelFileURL(for: modelID, in: providerDirectories.models)
            guard !protectedModelPaths.contains(destination.path) else {
                return saveFailure("当前模型配置处于保护状态，本次修改未生效；原文件没有被覆盖。")
            }

            var storedConfiguration = configuration
            storedConfiguration.id = provider.supplier.providerID
            storedConfiguration.name = provider.supplier.name
            storedConfiguration.baseURL = provider.supplier.baseURL
            storedConfiguration.model = previous.modelName
            storedConfiguration.nativeWebSearchStrategyOverride = nil
            storedConfiguration.discoveredModels = previous.modelName.isEmpty ? [] : [previous.modelName]
            if let metadata = configuration.discoveredMetadata(for: previous.modelName) {
                storedConfiguration.discoveredModelMetadata = [previous.modelName: metadata]
            } else {
                storedConfiguration.discoveredModelMetadata = [:]
            }
            storedConfiguration = storedConfiguration
                .providerCompatibleConfiguration
                .normalizedContextWindowConfiguration()

            let updated = ModelEnvelope(
                schemaVersion: Self.schemaVersion,
                providerID: provider.supplier.providerID,
                modelID: modelID,
                modelName: previous.modelName,
                configuration: storedConfiguration,
                modifiedAt: previous.configuration == storedConfiguration ? previous.modifiedAt : Date()
            )
            try writeRecoverable(
                updated,
                to: destination,
                quarantineDirectory: directories.quarantine,
                protectedPaths: protectedModelPaths,
                decode: { data in
                    try self.decodeModelEnvelope(
                        data,
                        providerID: configuration.id,
                        modelID: modelID
                    )
                }
            )
            provider.models[modelID] = updated
            committedProviders[configuration.id] = provider
            return saveResult(succeeded: true, warnings: [])
        } catch {
            logger.error("Unable to save selected model configuration: \(error.localizedDescription, privacy: .public)")
            return saveFailure("当前模型配置保存失败，本次修改未生效；已保留上次成功版本。")
        }
    }

    private func loadProviders(
        from directories: Directories,
        authoritativeProviderIDs: [UUID]?,
        warnings: inout [String]
    ) throws -> [UUID: StoredProvider] {
        var providers: [UUID: StoredProvider] = [:]
        let storedProviderDirectories: [URL]
        do {
            storedProviderDirectories = try fileManager.contentsOfDirectory(
                at: directories.providers,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw RepositoryAccessError(underlying: error)
        }

        let directoriesByID = Dictionary(
            storedProviderDirectories.compactMap { directory -> (UUID, URL)? in
                guard let providerID = UUID(uuidString: directory.lastPathComponent) else {
                    return nil
                }
                return (providerID, directory)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let providerDirectories: [URL]
        if let authoritativeProviderIDs {
            // settings.json 正常时，它是唯一权威清单。清单外目录可能只是
            // 已删除供应商尚未清理的残留，不能重新追加到界面造成“复活”。
            providerDirectories = authoritativeProviderIDs.compactMap { directoriesByID[$0] }
        } else {
            // 只有清单缺失或已损坏时，才扫描所有 UUID 目录进行恢复。
            providerDirectories = directoriesByID.values.sorted { $0.path < $1.path }
        }

        for providerDirectory in providerDirectories {
            guard let providerID = UUID(uuidString: providerDirectory.lastPathComponent) else {
                continue
            }
            do {
                if let provider = try loadProvider(
                    providerID: providerID,
                    providerDirectory: providerDirectory,
                    quarantineDirectory: directories.quarantine,
                    warnings: &warnings
                ) {
                    providers[providerID] = provider
                }
            } catch let error as RepositoryAccessError {
                throw error
            } catch {
                // `loadProvider` 已确认原文件需要保护时（尤其是来自更新版本的
                // schema），不能再由目录级兜底把整目录当损坏数据移入隔离区。
                if protectedProviderIDs.contains(providerID) {
                    logger.error("Protected provider directory was left untouched: \(error.localizedDescription, privacy: .public)")
                    continue
                }
                if quarantine(providerDirectory, in: directories.quarantine) {
                    if authoritativeProviderIDs == nil {
                        appendUnique("供应商配置已丢失。本地配置无法读取，请重新设置。", to: &warnings)
                    }
                } else {
                    settingsWriteIsBlocked = true
                    protectedProviderIDs.insert(providerID)
                    appendUnique("有一个供应商的本地设置文件结构已损坏，相关配置无法恢复，且不能安全隔离。本次运行不会覆盖原文件，请重新安装 App 后重新配置。", to: &warnings)
                }
                logger.error("Unable to load provider directory: \(error.localizedDescription, privacy: .public)")
            }
        }
        return providers
    }

    private func loadProvider(
        providerID: UUID,
        providerDirectory: URL,
        quarantineDirectory: URL,
        warnings: inout [String]
    ) throws -> StoredProvider? {
        let directories = try storageDirectories(for: providerID, in: providerDirectory.deletingLastPathComponent())
        let supplierOutcome = try readRecoverable(
            from: directories.supplier,
            quarantineDirectory: quarantineDirectory,
            decode: { data in
                try self.decodeSupplierEnvelope(data, expectedProviderID: providerID)
            }
        )
        if supplierOutcome.recoveredFromBackup {
            appendUnique("有一个供应商已从上次成功版本恢复。", to: &warnings)
        }
        if supplierOutcome.isolatedUnreadable {
            appendUnique("有一个供应商公共配置无法读取，原文件已移入隔离区。", to: &warnings)
        }
        if supplierOutcome.protectedUnreadable {
            protectedProviderIDs.insert(providerID)
            if supplierOutcome.incompatibleSchemaVersion == nil {
                appendUnique("有一个供应商公共配置无法读取且不能隔离，本次运行不会覆盖它。", to: &warnings)
            }
        }
        if let version = supplierOutcome.incompatibleSchemaVersion {
            appendUnique(incompatibleSchemaWarning(for: "供应商配置", version: version), to: &warnings)
        }

        var models: [UUID: ModelEnvelope] = [:]
        for fileURL in try jsonFiles(in: directories.models) {
            guard let modelID = UUID(uuidString: fileURL.deletingPathExtension().lastPathComponent) else {
                if quarantine(fileURL, in: quarantineDirectory) {
                    appendUnique("发现一个名称异常的模型配置，原文件已移入隔离区。", to: &warnings)
                } else {
                    protectedModelPaths.insert(fileURL.path)
                    appendUnique("有一个名称异常的模型配置无法隔离，本次运行不会覆盖它。", to: &warnings)
                }
                continue
            }
            let outcome = try readRecoverable(
                from: fileURL,
                quarantineDirectory: quarantineDirectory,
                decode: { data in
                    try self.decodeModelEnvelope(data, providerID: providerID, modelID: modelID)
                }
            )
            if let model = outcome.value {
                models[modelID] = model
            }
            if outcome.recoveredFromBackup {
                appendUnique("有一个模型配置已从上次成功版本恢复。", to: &warnings)
            }
            if outcome.isolatedUnreadable {
                appendUnique("有一个模型配置无法读取，原文件已单独隔离；同供应商其他模型不受影响。", to: &warnings)
            }
            if outcome.protectedUnreadable {
                protectedModelPaths.insert(fileURL.path)
                if outcome.incompatibleSchemaVersion == nil {
                    appendUnique("有一个模型配置无法读取且不能隔离，本次运行不会覆盖它。", to: &warnings)
                }
            }
            if let version = outcome.incompatibleSchemaVersion {
                if version > Self.schemaVersion {
                    // 一个未来版本模型可能改变供应商目录内的关联语义。旧 App
                    // 只读展示能确认的内容，但不再改写这个供应商的其他文件。
                    protectedProviderIDs.insert(providerID)
                }
                appendUnique(incompatibleSchemaWarning(for: "模型配置", version: version), to: &warnings)
            }
        }

        let supplier: SupplierEnvelope
        if let storedSupplier = supplierOutcome.value {
            var order: [UUID] = []
            var seen = Set<UUID>()
            for modelID in storedSupplier.orderedModelIDs
                where models[modelID] != nil && seen.insert(modelID).inserted {
                order.append(modelID)
            }
            order.append(contentsOf: models.values
                .filter { seen.insert($0.modelID).inserted }
                .sorted {
                    if $0.modifiedAt != $1.modifiedAt {
                        return $0.modifiedAt > $1.modifiedAt
                    }
                    return $0.modelID.uuidString < $1.modelID.uuidString
                }
                .map(\.modelID))
            supplier = SupplierEnvelope(
                schemaVersion: storedSupplier.schemaVersion,
                providerID: storedSupplier.providerID,
                name: storedSupplier.name,
                baseURL: storedSupplier.baseURL,
                orderedModelIDs: order,
                selectedModelID: storedSupplier.selectedModelID.flatMap {
                    models[$0] == nil ? nil : $0
                } ?? order.first,
                committedAt: storedSupplier.committedAt
            )
        } else if let newestModel = models.values.sorted(by: {
            if $0.modifiedAt != $1.modifiedAt {
                return $0.modifiedAt > $1.modifiedAt
            }
            return $0.modelID.uuidString < $1.modelID.uuidString
        }).first {
            let order = models.values.sorted {
                if $0.modifiedAt != $1.modifiedAt {
                    return $0.modifiedAt > $1.modifiedAt
                }
                return $0.modelID.uuidString < $1.modelID.uuidString
            }.map(\.modelID)
            supplier = SupplierEnvelope(
                schemaVersion: Self.schemaVersion,
                providerID: providerID,
                name: newestModel.configuration.name,
                baseURL: newestModel.configuration.baseURL,
                orderedModelIDs: order,
                selectedModelID: newestModel.modelID,
                committedAt: newestModel.modifiedAt
            )
            appendUnique("一个供应商的公共配置已从独立模型文件重建。", to: &warnings)
        } else {
            if supplierOutcome.protectedUnreadable {
                throw RepositoryError.protectedFile
            }
            return nil
        }

        return StoredProvider(supplier: supplier, models: models)
    }

    private func loadFavoriteFolders(
        from directories: Directories,
        warnings: inout [String]
    ) throws -> [FavoriteFolder] {
        let manifestOutcome = try readRecoverable(
            from: directories.favoriteManifest,
            quarantineDirectory: directories.quarantine,
            decode: decodeFavoriteManifest
        )
        if manifestOutcome.recoveredFromBackup {
            appendUnique("收藏夹顺序已从上次成功版本恢复。", to: &warnings)
        }
        if manifestOutcome.isolatedUnreadable {
            appendUnique("收藏夹顺序文件无法读取，已从各收藏夹文件重建。", to: &warnings)
        }
        if manifestOutcome.protectedUnreadable {
            favoritesManifestWriteIsBlocked = true
            if manifestOutcome.incompatibleSchemaVersion == nil {
                appendUnique("收藏夹顺序文件无法读取且不能隔离，本次运行不会覆盖它。", to: &warnings)
            }
        }
        if let version = manifestOutcome.incompatibleSchemaVersion {
            appendUnique(incompatibleSchemaWarning(for: "收藏夹顺序", version: version), to: &warnings)
        }

        var foldersByID: [UUID: FavoriteFolder] = [:]
        do {
            for fileURL in try jsonFiles(in: directories.favoriteFolders) {
                guard let folderID = UUID(uuidString: fileURL.deletingPathExtension().lastPathComponent) else {
                    if quarantine(fileURL, in: directories.quarantine) {
                        appendUnique("发现一个名称异常的收藏夹文件，原文件已移入隔离区。", to: &warnings)
                    } else {
                        protectedFavoritePaths.insert(fileURL.path)
                    }
                    continue
                }
                let outcome = try readRecoverable(
                    from: fileURL,
                    quarantineDirectory: directories.quarantine,
                    decode: { data in
                        try self.decodeFavoriteEnvelope(data, expectedID: folderID)
                    }
                )
                if let folder = outcome.value?.folder {
                    foldersByID[folderID] = folder
                }
                if outcome.recoveredFromBackup {
                    appendUnique("有一个收藏夹已从上次成功版本恢复。", to: &warnings)
                }
                if outcome.isolatedUnreadable {
                    appendUnique("有一个收藏夹无法读取，原文件已单独隔离；其他收藏夹不受影响。", to: &warnings)
                }
                if outcome.protectedUnreadable {
                    protectedFavoritePaths.insert(fileURL.path)
                    if outcome.incompatibleSchemaVersion == nil {
                        appendUnique("有一个收藏夹无法读取且不能隔离，本次运行不会覆盖它。", to: &warnings)
                    }
                }
                if let version = outcome.incompatibleSchemaVersion {
                    appendUnique(incompatibleSchemaWarning(for: "收藏夹", version: version), to: &warnings)
                }
            }
        } catch let error as RepositoryAccessError {
            throw error
        } catch {
            favoritesManifestWriteIsBlocked = true
            appendUnique("无法读取收藏夹目录，本次运行不会覆盖收藏夹文件。", to: &warnings)
        }

        var ordered: [FavoriteFolder] = []
        var seen = Set<UUID>()
        for folderID in manifestOutcome.value?.orderedFolderIDs ?? [] {
            guard let folder = foldersByID[folderID], seen.insert(folderID).inserted else {
                continue
            }
            ordered.append(folder)
        }
        ordered.append(contentsOf: foldersByID.values
            .filter { seen.insert($0.id).inserted }
            .sorted {
                if $0.createdAt != $1.createdAt {
                    return $0.createdAt < $1.createdAt
                }
                return $0.id.uuidString < $1.id.uuidString
            })
        committedFavorites = foldersByID
        committedFavoriteManifest = manifestOutcome.value
        return ordered
    }

    private func loadCapabilities(
        providers: [UUID: StoredProvider],
        directories: Directories,
        warnings: inout [String]
    ) throws -> ModelParameterSupport {
        var support = ModelParameterSupport()
        for provider in providers.values {
            let providerDirectories = try storageDirectories(
                for: provider.supplier.providerID,
                in: directories.providers
            )
            for model in provider.models.values {
                let fileURL = capabilityFileURL(
                    for: model.modelID,
                    in: providerDirectories.capabilities
                )
                let primaryExists = try itemExists(at: fileURL)
                let backupExists = try itemExists(at: backupURL(for: fileURL))
                guard primaryExists || backupExists else {
                    continue
                }
                let outcome = try readRecoverable(
                    from: fileURL,
                    quarantineDirectory: directories.quarantine,
                    decode: { data in
                        try self.decodeCapabilityEnvelope(
                            data,
                            providerID: provider.supplier.providerID,
                            modelID: model.modelID,
                            modelName: model.modelName
                        )
                    }
                )
                if let envelope = outcome.value {
                    support.mergeStorageSlice(
                        envelope.support,
                        configID: provider.supplier.providerID,
                        model: model.modelName
                    )
                }
                if outcome.recoveredFromBackup {
                    appendUnique("有一个模型的能力结果已从上次成功版本恢复。", to: &warnings)
                }
                if outcome.isolatedUnreadable {
                    appendUnique("有一个模型的能力结果无法读取，已单独隔离；该模型可以重新探测。", to: &warnings)
                }
                if outcome.protectedUnreadable {
                    protectedCapabilityPaths.insert(fileURL.path)
                    if outcome.incompatibleSchemaVersion == nil {
                        appendUnique("有一个模型的能力结果无法读取且不能隔离，本次运行不会覆盖它。", to: &warnings)
                    }
                }
                if let version = outcome.incompatibleSchemaVersion {
                    appendUnique(incompatibleSchemaWarning(for: "模型能力结果", version: version), to: &warnings)
                }
            }
        }
        return support
    }

    private func saveProvider(
        _ configuration: APIConfiguration,
        existing: StoredProvider?,
        directories: Directories
    ) -> (provider: StoredProvider?, succeeded: Bool, warningMessage: String?) {
        guard !protectedProviderIDs.contains(configuration.id) else {
            return (
                existing,
                false,
                "有一个供应商处于保护状态，最新修改未写入；原文件没有被覆盖。"
            )
        }

        var warnings: [String] = []
        var succeeded = true
        let desired = desiredProvider(from: configuration, existing: existing)
        // 第 310 条：和上次存好的一模一样就直接用上次的，不再把每个模型文件编码、读出来比一遍
        // （原来每存一次设置，所有配置都要过一遍；切模型配置时在主线程上）。
        if let existing, desired == existing {
            return (existing, true, nil)
        }
        do {
            let providerDirectories = try storageDirectories(
                for: configuration.id,
                in: directories.providers
            )
            var storedModels: [UUID: ModelEnvelope] = [:]
            var storedOrder: [UUID] = []

            for modelID in desired.supplier.orderedModelIDs {
                guard let model = desired.models[modelID] else {
                    continue
                }
                let destination = modelFileURL(for: modelID, in: providerDirectories.models)
                do {
                    try writeRecoverable(
                        model,
                        to: destination,
                        quarantineDirectory: directories.quarantine,
                        protectedPaths: protectedModelPaths,
                        decode: { data in
                            try self.decodeModelEnvelope(
                                data,
                                providerID: configuration.id,
                                modelID: modelID
                            )
                        }
                    )
                    storedModels[modelID] = model
                    storedOrder.append(modelID)
                } catch {
                    succeeded = false
                    if let previous = existing?.models[modelID],
                       fileManager.fileExists(atPath: destination.path)
                        || fileManager.fileExists(atPath: backupURL(for: destination).path) {
                        storedModels[modelID] = previous
                        storedOrder.append(modelID)
                    }
                    appendUnique("有一个模型配置的最新修改未能保存，已保留上次成功版本。", to: &warnings)
                    logger.error("Unable to save model configuration: \(error.localizedDescription, privacy: .public)")
                }
            }

            guard !storedModels.isEmpty else {
                throw RepositoryError.noStoredProvider
            }
            let selectedModelID = desired.supplier.selectedModelID.flatMap {
                storedModels[$0] == nil ? nil : $0
            } ?? storedOrder.first
            var supplier = desired.supplier
            supplier.orderedModelIDs = storedOrder
            supplier.selectedModelID = selectedModelID
            try writeRecoverable(
                supplier,
                to: providerDirectories.supplier,
                quarantineDirectory: directories.quarantine,
                protectedPaths: [],
                decode: { data in
                    try self.decodeSupplierEnvelope(data, expectedProviderID: configuration.id)
                }
            )

            let desiredModelIDs = Set(storedModels.keys)
            for fileURL in try jsonFiles(in: providerDirectories.models) {
                guard let modelID = UUID(uuidString: fileURL.deletingPathExtension().lastPathComponent),
                      !desiredModelIDs.contains(modelID),
                      !protectedModelPaths.contains(fileURL.path) else {
                    continue
                }
                do {
                    try removePrimaryAndBackup(fileURL)
                    let capabilityURL = capabilityFileURL(
                        for: modelID,
                        in: providerDirectories.capabilities
                    )
                    try removePrimaryAndBackupIfPresent(capabilityURL)
                } catch {
                    succeeded = false
                    appendUnique("删除模型文件失败，原文件继续保留。", to: &warnings)
                }
            }

            return (
                StoredProvider(supplier: supplier, models: storedModels),
                succeeded,
                warnings.isEmpty ? nil : warnings.joined(separator: "\n\n")
            )
        } catch {
            appendUnique("供应商配置保存失败，已保留上次成功版本。", to: &warnings)
            logger.error("Unable to save provider: \(error.localizedDescription, privacy: .public)")
            return (
                existing,
                false,
                warnings.joined(separator: "\n\n")
            )
        }
    }

    private func desiredProvider(
        from configuration: APIConfiguration,
        existing: StoredProvider?
    ) -> StoredProvider {
        let modelNames = storedModelNames(for: configuration)
        var existingByName: [String: ModelEnvelope] = [:]
        for model in existing?.models.values ?? Dictionary<UUID, ModelEnvelope>().values {
            existingByName[normalizedModelName(model.modelName)] = model
        }

        var models: [UUID: ModelEnvelope] = [:]
        var order: [UUID] = []
        var selectedModelID: UUID?
        let selectedName = normalizedModelName(configuration.model)

        for modelName in modelNames {
            let key = normalizedModelName(modelName)
            let previous = existingByName[key]
            let modelID = previous?.modelID ?? UUID()
            var storedConfiguration: APIConfiguration
            if key == selectedName || previous == nil {
                storedConfiguration = configuration
            } else {
                storedConfiguration = previous?.configuration ?? configuration
            }
            storedConfiguration.id = configuration.id
            storedConfiguration.name = configuration.name
            storedConfiguration.baseURL = configuration.baseURL
            storedConfiguration.model = modelName
            storedConfiguration.nativeWebSearchStrategyOverride = nil
            storedConfiguration.discoveredModels = modelName.isEmpty ? [] : [modelName]
            if let metadata = configuration.discoveredMetadata(for: modelName) {
                storedConfiguration.discoveredModelMetadata = [modelName: metadata]
            } else if let previousMetadata = previous?.configuration.discoveredMetadata(for: modelName) {
                storedConfiguration.discoveredModelMetadata = [modelName: previousMetadata]
            } else {
                storedConfiguration.discoveredModelMetadata = [:]
            }
            storedConfiguration = storedConfiguration.normalizedContextWindowConfiguration()

            let modifiedAt: Date
            if let previous, previous.configuration == storedConfiguration,
               previous.modelName == modelName {
                modifiedAt = previous.modifiedAt
            } else {
                modifiedAt = Date()
            }
            let envelope = ModelEnvelope(
                schemaVersion: Self.schemaVersion,
                providerID: configuration.id,
                modelID: modelID,
                modelName: modelName,
                configuration: storedConfiguration,
                modifiedAt: modifiedAt
            )
            models[modelID] = envelope
            order.append(modelID)
            if key == selectedName {
                selectedModelID = modelID
            }
        }

        selectedModelID = selectedModelID ?? order.first
        let previousSupplier = existing?.supplier
        var supplier = SupplierEnvelope(
            schemaVersion: Self.schemaVersion,
            providerID: configuration.id,
            name: configuration.name,
            baseURL: configuration.baseURL,
            orderedModelIDs: order,
            selectedModelID: selectedModelID,
            committedAt: Date()
        )
        if let previousSupplier,
           previousSupplier.schemaVersion == supplier.schemaVersion,
           previousSupplier.providerID == supplier.providerID,
           previousSupplier.name == supplier.name,
           previousSupplier.baseURL == supplier.baseURL,
           previousSupplier.orderedModelIDs == supplier.orderedModelIDs,
           previousSupplier.selectedModelID == supplier.selectedModelID {
            supplier.committedAt = previousSupplier.committedAt
        }
        return StoredProvider(supplier: supplier, models: models)
    }

    private func storedModelNames(for configuration: APIConfiguration) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        for model in configuration.discoveredModels {
            let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  seen.insert(normalizedModelName(trimmed)).inserted else {
                continue
            }
            names.append(trimmed)
        }
        let selected = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedKey = normalizedModelName(selected)
        if !seen.contains(selectedKey) {
            names.insert(selected, at: 0)
        }
        if names.isEmpty {
            names = [""]
        }
        return names
    }

    private func orderedStoredProviders(
        _ providers: [UUID: StoredProvider],
        preferredOrder: [UUID]
    ) -> [StoredProvider] {
        var ordered: [StoredProvider] = []
        var seen = Set<UUID>()
        for providerID in preferredOrder {
            guard let provider = providers[providerID], seen.insert(providerID).inserted else {
                continue
            }
            ordered.append(provider)
        }
        ordered.append(contentsOf: providers.values
            .filter { seen.insert($0.supplier.providerID).inserted }
            .sorted {
                let left = $0.supplier.name.localizedCaseInsensitiveCompare($1.supplier.name)
                if left != .orderedSame {
                    return left == .orderedAscending
                }
                return $0.supplier.providerID.uuidString < $1.supplier.providerID.uuidString
            })
        return ordered
    }

    private func makeRuntimeConfiguration(_ provider: StoredProvider) -> APIConfiguration? {
        makeRuntimeConfiguration(provider, selectedModelID: provider.supplier.selectedModelID)
    }

    private func missingRuntimeConfiguration(id: UUID) -> APIConfiguration {
        var configuration = APIConfiguration.blankProvider
        configuration.id = id
        configuration.localStorageState = .missing
        return configuration
    }

    private func makeRuntimeConfiguration(
        _ provider: StoredProvider,
        selectedModelID: UUID?
    ) -> APIConfiguration? {
        let orderedModels = provider.supplier.orderedModelIDs.compactMap { provider.models[$0] }
        guard let selected = selectedModelID.flatMap({ provider.models[$0] }) ?? orderedModels.first else {
            return nil
        }
        var configuration = selected.configuration
        configuration.id = provider.supplier.providerID
        configuration.name = provider.supplier.name
        configuration.baseURL = provider.supplier.baseURL
        configuration.model = selected.modelName
        configuration.nativeWebSearchStrategyOverride = nil
        configuration.discoveredModels = orderedModels.compactMap {
            $0.modelName.isEmpty ? nil : $0.modelName
        }
        configuration.discoveredModelMetadata = orderedModels.reduce(into: [:]) { result, model in
            if let metadata = model.configuration.discoveredMetadata(for: model.modelName) {
                result[model.modelName] = metadata
            }
        }
        return configuration.normalizedContextWindowConfiguration()
    }

    private func readRecoverable<Value>(
        from primaryURL: URL,
        quarantineDirectory: URL,
        decode: (Data) throws -> Value
    ) throws -> ReadOutcome<Value> {
        let backup = backupURL(for: primaryURL)
        let primaryExists = try itemExists(at: primaryURL)
        // 第 90 条：正本读得通就直接用。原来每次都把备份也读出来、解析一遍，只为体检备份（坏了重建、是将来版本就写保护）；
        // 用户 10-26 定不做这类检查，备份只在正本没有或读不出来时才读。
        let primaryRead = primaryExists
            ? try readStoredFile(at: primaryURL, exists: true, decode: decode)
            : nil
        if case let .valid(value, _)? = primaryRead {
            return ReadOutcome(value: value)
        }
        let backupExists = try itemExists(at: backup)
        let backupRead = try readStoredFile(at: backup, exists: backupExists, decode: decode)
        let backupValue: (Value, Data)?
        let backupError: Error?
        switch backupRead {
        case .missing:
            backupValue = nil
            backupError = nil
        case let .valid(value, data):
            backupValue = (value, data)
            backupError = nil
        case let .invalid(error):
            backupValue = nil
            backupError = error
        }
        let backupIsUnreadable = backupExists && backupValue == nil
        let backupIncompatibleVersion = incompatibleSchemaVersion(from: backupError)

        guard primaryExists else {
            if let backupValue {
                try? backupValue.1.write(to: primaryURL, options: .atomic)
                return ReadOutcome(value: backupValue.0, recoveredFromBackup: true)
            }
            if let backupIncompatibleVersion {
                // 降级打开或未来版本文件不能被旧 App 当成损坏文件隔离、重建或覆盖。
                return ReadOutcome(
                    value: nil,
                    protectedUnreadable: true,
                    incompatibleSchemaVersion: backupIncompatibleVersion
                )
            }
            guard backupIsUnreadable else {
                return ReadOutcome(value: nil)
            }
            let isolated = quarantine(backup, in: quarantineDirectory)
            return ReadOutcome(
                value: nil,
                isolatedUnreadable: isolated,
                protectedUnreadable: !isolated
            )
        }

        // 正本存在时不会是 .missing；读得通的上面已经直接返回了，走到这里只剩读不出来。
        guard case let .invalid(error)? = primaryRead else {
            return ReadOutcome(value: nil)
        }
        let incompatibleVersion = incompatibleSchemaVersion(from: error)
        logger.error("Unreadable settings file \(primaryURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        if let incompatibleVersion {
            // 版本不兼容不是文件损坏。保留原文件并进入写保护；若当前版本的
            // last-good 仍可读，可以只读展示它，但不能回写覆盖较新文件。
            return ReadOutcome(
                value: backupValue?.0,
                protectedUnreadable: true,
                incompatibleSchemaVersion: incompatibleVersion
            )
        }
        guard quarantine(primaryURL, in: quarantineDirectory) else {
            return ReadOutcome(
                value: backupValue?.0,
                recoveredFromBackup: backupValue != nil,
                protectedUnreadable: true
            )
        }
        if let backupValue {
            try? backupValue.1.write(to: primaryURL, options: .atomic)
            return ReadOutcome(
                value: backupValue.0,
                recoveredFromBackup: true
            )
        }
        if let backupIncompatibleVersion {
            return ReadOutcome(
                value: nil,
                protectedUnreadable: true,
                incompatibleSchemaVersion: backupIncompatibleVersion
            )
        }
        if backupIsUnreadable, !quarantine(backup, in: quarantineDirectory) {
            return ReadOutcome(
                value: nil,
                protectedUnreadable: true
            )
        }
        return ReadOutcome(
            value: nil,
            isolatedUnreadable: true
        )
    }

    private func readStoredFile<Value>(
        at url: URL,
        exists: Bool,
        decode: (Data) throws -> Value
    ) throws -> DecodedStoredFile<Value> {
        guard exists else {
            return .missing
        }
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try fileManager.attributesOfItem(atPath: url.path)
        } catch {
            throw RepositoryAccessError(underlying: error)
        }
        if attributes[.type] as? FileAttributeType == .typeDirectory {
            return .invalid(RepositoryError.unexpectedFileType)
        }
        do {
            let data = try Data(contentsOf: url)
            do {
                return .valid(value: try decode(data), data: data)
            } catch {
                // 未来版本即使改变了其余必填字段，也要先被识别成“版本不兼容”，
                // 不能因为当前结构无法完整解码而误判为损坏并移入隔离区。
                if let version = try? decoder.decode(SchemaVersionProbe.self, from: data).schemaVersion,
                   version != Self.schemaVersion {
                    return .invalid(RepositoryError.incompatibleSchema(version))
                }
                return .invalid(error)
            }
        } catch {
            throw RepositoryAccessError(underlying: error)
        }
    }

    private func writeRecoverable<Value: Codable>(
        _ value: Value,
        to destination: URL,
        quarantineDirectory: URL,
        protectedPaths: Set<String>,
        decode: (Data) throws -> Value
    ) throws {
        guard !protectedPaths.contains(destination.path) else {
            throw RepositoryError.protectedFile
        }
        let data = try encoder.encode(value)
        _ = try decode(data)
        let backup = backupURL(for: destination)

        if try itemExists(at: destination) {
            let existingData = try Data(contentsOf: destination)
            if existingData == data {
                if try !itemExists(at: backup) {
                    try data.write(to: backup, options: .atomic)
                }
                return
            }
            do {
                _ = try decode(existingData)
                try existingData.write(to: backup, options: .atomic)
            } catch {
                guard quarantine(destination, in: quarantineDirectory) else {
                    throw RepositoryError.protectedFile
                }
            }
        } else if try itemExists(at: backup) {
            let backupRead = try readStoredFile(at: backup, exists: true, decode: decode)
            if case .invalid = backupRead {
                guard quarantine(backup, in: quarantineDirectory) else {
                    throw RepositoryError.protectedFile
                }
                try data.write(to: backup, options: .atomic)
            }
        } else {
            try data.write(to: backup, options: .atomic)
        }

        try data.write(to: destination, options: .atomic)
        if try !itemExists(at: backup) {
            try data.write(to: backup, options: .atomic)
        }
    }

    private func rollbackSettingsCommit(
        to previous: SettingsEnvelope?,
        at destination: URL,
        quarantineDirectory: URL
    ) -> Bool {
        do {
            if let previous {
                try writeRecoverable(
                    previous,
                    to: destination,
                    quarantineDirectory: quarantineDirectory,
                    protectedPaths: [],
                    decode: decodeSettingsEnvelope
                )
                let restoredData = try Data(contentsOf: destination)
                return try decodeSettingsEnvelope(restoredData) == previous
            }

            if try itemExists(at: destination) {
                try fileManager.removeItem(at: destination)
            }
            let backup = backupURL(for: destination)
            if try itemExists(at: backup) {
                try fileManager.removeItem(at: backup)
            }
            return try !itemExists(at: destination) && !itemExists(at: backup)
        } catch {
            logger.error("Unable to roll back an unverified settings manifest commit: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func decodeSettingsEnvelope(_ data: Data) throws -> SettingsEnvelope {
        let envelope = try decoder.decode(SettingsEnvelope.self, from: data)
        try validateSchema(envelope.schemaVersion)
        try validateUnique(envelope.orderedProviderIDs)
        return envelope
    }

    private func decodeSupplierEnvelope(
        _ data: Data,
        expectedProviderID: UUID
    ) throws -> SupplierEnvelope {
        let envelope = try decoder.decode(SupplierEnvelope.self, from: data)
        try validateSchema(envelope.schemaVersion)
        guard envelope.providerID == expectedProviderID else {
            throw RepositoryError.identityMismatch
        }
        try validateUnique(envelope.orderedModelIDs)
        return envelope
    }

    private func decodeModelEnvelope(
        _ data: Data,
        providerID: UUID,
        modelID: UUID
    ) throws -> ModelEnvelope {
        let envelope = try decoder.decode(ModelEnvelope.self, from: data)
        try validateSchema(envelope.schemaVersion)
        guard envelope.providerID == providerID,
              envelope.modelID == modelID,
              envelope.configuration.id == providerID,
              normalizedModelName(envelope.configuration.model) == normalizedModelName(envelope.modelName) else {
            throw RepositoryError.identityMismatch
        }
        return envelope
    }

    private func decodeCapabilityEnvelope(
        _ data: Data,
        providerID: UUID,
        modelID: UUID,
        modelName: String
    ) throws -> CapabilityEnvelope {
        let envelope = try decoder.decode(CapabilityEnvelope.self, from: data)
        try validateSchema(envelope.schemaVersion)
        guard envelope.providerID == providerID,
              envelope.modelID == modelID,
              normalizedModelName(envelope.modelName) == normalizedModelName(modelName) else {
            throw RepositoryError.identityMismatch
        }
        return envelope
    }

    private func decodeFavoriteManifest(_ data: Data) throws -> FavoriteManifest {
        let manifest = try decoder.decode(FavoriteManifest.self, from: data)
        try validateSchema(manifest.schemaVersion)
        try validateUnique(manifest.orderedFolderIDs)
        return manifest
    }

    private func decodeFavoriteEnvelope(
        _ data: Data,
        expectedID: UUID
    ) throws -> FavoriteEnvelope {
        let envelope = try decoder.decode(FavoriteEnvelope.self, from: data)
        try validateSchema(envelope.schemaVersion)
        guard envelope.folderID == expectedID, envelope.folder.id == expectedID else {
            throw RepositoryError.identityMismatch
        }
        return envelope
    }

    private func validateSchema(_ version: Int) throws {
        guard version == Self.schemaVersion else {
            throw RepositoryError.incompatibleSchema(version)
        }
    }

    private func incompatibleSchemaVersion(from error: Error?) -> Int? {
        guard let error,
              case let RepositoryError.incompatibleSchema(version) = error else {
            return nil
        }
        return version
    }

    private func incompatibleSchemaWarning(for subject: String, version: Int) -> String {
        if version > Self.schemaVersion {
            return "\(subject)由较新版本 App 创建，请更新 App；原文件已保留。"
        }
        return "\(subject)使用无法兼容的旧存储版本（\(version)），原文件已保留，请重新配置。"
    }

    private func validateUnique<Value: Hashable>(_ values: [Value]) throws {
        guard Set(values).count == values.count else {
            throw RepositoryError.duplicateID
        }
    }

    private func storageDirectories() throws -> Directories {
        let root = try storageRootURL(createApplicationSupportDirectory: true)
        let providers = root.appendingPathComponent("Providers", isDirectory: true)
        let favorites = root.appendingPathComponent("Favorites", isDirectory: true)
        let favoriteFolders = favorites.appendingPathComponent("Folders", isDirectory: true)
        let quarantine = root.appendingPathComponent("Quarantine", isDirectory: true)
        try ensureDirectory(at: providers)
        try ensureDirectory(at: favoriteFolders)
        try ensureDirectory(at: quarantine)
        return Directories(
            root: root,
            providers: providers,
            favorites: favorites,
            favoriteFolders: favoriteFolders,
            quarantine: quarantine,
            settings: root.appendingPathComponent("settings.json", isDirectory: false),
            favoriteManifest: favorites.appendingPathComponent("manifest.json", isDirectory: false)
        )
    }

    private func storageRootURL(createApplicationSupportDirectory: Bool) throws -> URL {
        if let rootDirectoryOverride {
            return rootDirectoryOverride
        }
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: createApplicationSupportDirectory
        )
        return applicationSupport
            .appendingPathComponent("Wenxia", isDirectory: true)
            .appendingPathComponent("Settings-v1", isDirectory: true)
    }

    private func repositoryEstablishedMarkerURL() throws -> URL {
        try storageRootURL(createApplicationSupportDirectory: false)
            .deletingLastPathComponent()
            .appendingPathComponent(".provider-settings-established-v1", isDirectory: false)
    }

    private func itemNames(in directory: URL) throws -> Set<String> {
        let items = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        )
        return Set(items.map(\.lastPathComponent))
    }

    private func itemExists(at url: URL) throws -> Bool {
        do {
            _ = try fileManager.attributesOfItem(atPath: url.path)
            return true
        } catch where isMissingFileError(error) {
            return false
        } catch {
            throw RepositoryAccessError(underlying: error)
        }
    }

    private func isMissingFileError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           (nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError) {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain,
           nsError.code == Int(POSIXErrorCode.ENOENT.rawValue) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isMissingFileError(underlying)
        }
        return false
    }

    private func hasNonDirectoryAtExpectedStorageDirectoryPath() -> Bool {
        guard let root = try? storageRootURL(createApplicationSupportDirectory: false) else {
            return false
        }
        let expectedDirectories = [
            root,
            root.appendingPathComponent("Providers", isDirectory: true),
            root.appendingPathComponent("Favorites", isDirectory: true),
            root.appendingPathComponent("Favorites", isDirectory: true)
                .appendingPathComponent("Folders", isDirectory: true),
            root.appendingPathComponent("Quarantine", isDirectory: true)
        ]
        for directory in expectedDirectories {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
               !isDirectory.boolValue {
                return true
            }
        }
        return false
    }

    private func storageDirectories(
        for providerID: UUID,
        in providersDirectory: URL
    ) throws -> (root: URL, models: URL, capabilities: URL, supplier: URL) {
        let root = providerDirectory(for: providerID, in: providersDirectory)
        let models = root.appendingPathComponent("Models", isDirectory: true)
        let capabilities = root.appendingPathComponent("Capabilities", isDirectory: true)
        try ensureDirectory(at: root)
        try ensureDirectory(at: models)
        try ensureDirectory(at: capabilities)
        return (
            root,
            models,
            capabilities,
            root.appendingPathComponent("supplier.json", isDirectory: false)
        )
    }

    private func providerDirectory(for id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    private func modelFileURL(for id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased()).appendingPathExtension("json")
    }

    private func capabilityFileURL(for id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased()).appendingPathExtension("json")
    }

    private func favoriteFileURL(for id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased()).appendingPathExtension("json")
    }

    private func backupURL(for primary: URL) -> URL {
        primary.appendingPathExtension("last-good")
    }

    private func jsonFiles(in directory: URL) throws -> [URL] {
        let storedFiles: [URL]
        do {
            storedFiles = try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw RepositoryAccessError(underlying: error)
        }
        var primaryURLs: [String: URL] = [:]
        for fileURL in storedFiles {
            if fileURL.pathExtension.lowercased() == "json" {
                primaryURLs[fileURL.path] = fileURL
                continue
            }
            guard fileURL.pathExtension.lowercased() == "last-good" else {
                continue
            }
            let primaryURL = fileURL.deletingPathExtension()
            guard primaryURL.pathExtension.lowercased() == "json" else {
                continue
            }
            primaryURLs[primaryURL.path] = primaryURL
        }
        return primaryURLs.values.sorted { $0.path < $1.path }
    }

    private func ensureDirectory(at directory: URL) throws {
        do {
            let attributes = try fileManager.attributesOfItem(atPath: directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw RepositoryError.unexpectedFileType
            }
            return
        } catch let error as RepositoryError {
            throw error
        } catch where isMissingFileError(error) {
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                return
            } catch {
                do {
                    let attributes = try fileManager.attributesOfItem(atPath: directory.path)
                    guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                        throw RepositoryError.unexpectedFileType
                    }
                    return
                } catch let error as RepositoryError {
                    throw error
                } catch {
                    throw RepositoryAccessError(underlying: error)
                }
            }
        } catch {
            throw RepositoryAccessError(underlying: error)
        }
    }

    private func normalizedModelName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func removePrimaryAndBackup(_ primary: URL) throws {
        if fileManager.fileExists(atPath: primary.path) {
            try fileManager.removeItem(at: primary)
        }
        let backup = backupURL(for: primary)
        if fileManager.fileExists(atPath: backup.path) {
            try fileManager.removeItem(at: backup)
        }
    }

    private func removePrimaryAndBackupIfPresent(_ primary: URL) throws {
        if fileManager.fileExists(atPath: primary.path) {
            try fileManager.removeItem(at: primary)
        }
        let backup = backupURL(for: primary)
        if fileManager.fileExists(atPath: backup.path) {
            try fileManager.removeItem(at: backup)
        }
    }

    @discardableResult
    private func quarantine(_ source: URL, in directory: URL) -> Bool {
        let timestamp = Int(Date().timeIntervalSince1970 * 1_000)
        let destination = directory.appendingPathComponent(
            "\(source.lastPathComponent).\(timestamp).\(UUID().uuidString.lowercased()).corrupt"
        )
        do {
            guard try itemExists(at: source) else {
                return true
            }
            try fileManager.moveItem(at: source, to: destination)
            guard try itemExists(at: destination),
                  try !itemExists(at: source) else {
                logger.error("Unable to verify isolated settings file state.")
                return false
            }
            return true
        } catch {
            logger.error("Unable to isolate settings file: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func resetLoadState() {
        committedSettingsEnvelope = nil
        committedProviders.removeAll()
        committedFavorites.removeAll()
        committedFavoriteManifest = nil
        settingsWriteIsBlocked = false
        favoritesManifestWriteIsBlocked = false
        protectedProviderIDs.removeAll()
        protectedModelPaths.removeAll()
        protectedCapabilityPaths.removeAll()
        protectedFavoritePaths.removeAll()
    }

    private func appendUnique(_ message: String?, to warnings: inout [String]) {
        guard let message, !message.isEmpty, !warnings.contains(message) else {
            return
        }
        warnings.append(message)
    }

    private func saveFailure(_ warning: String) -> ProviderSettingsRepositorySaveResult {
        saveResult(succeeded: false, warnings: [warning])
    }

    private func saveResult(
        succeeded: Bool,
        warnings: [String]
    ) -> ProviderSettingsRepositorySaveResult {
        guard !warnings.isEmpty else {
            return ProviderSettingsRepositorySaveResult(succeeded: succeeded, warningMessage: nil)
        }
        let warning = warnings.joined(separator: "\n\n")
        return ProviderSettingsRepositorySaveResult(succeeded: succeeded, warningMessage: warning)
    }
}
