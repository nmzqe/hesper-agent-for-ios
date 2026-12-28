import Foundation

// MARK: - Theme and prompt settings

extension ChatStore {
    func updateTheme(_ theme: AppTheme) {
        settings.theme = theme
        persistAppSettings()
    }

    /// 换配色时强调色换回"跟随配色"：配色自带的强调色才配得上它的底色。
    func updatePalette(_ palette: AppPalette) {
        settings.palette = palette
        settings.accentColor = .automatic
        persistAppSettings()
    }

    func updateAccentColor(_ accentColor: AppAccentColor) {
        settings.accentColor = accentColor
        persistAppSettings()
    }

    func updateFontSize(_ fontSize: AppFontSize) {
        settings.fontSize = fontSize
        persistAppSettings()
    }

    /// 首页显示什么（第 64 条）：开关小组件、排顺序、问候开关。
    func updateHomeScreen(_ change: (inout HomeScreenSettings) -> Void) {
        change(&settings.homeScreen)
        saveSettings()
    }

    func updateShowMessageStats(_ isEnabled: Bool) {
        settings.showMessageStats = isEnabled
        persistAppSettings()
    }

    func updateShowsComposerNote(_ isOn: Bool) {
        settings.showsComposerNote = isOn
        persistAppSettings()
    }

    /// 第 138 条：设置 → 后台与提醒 页的开关（11-11 第 173 条拿掉了定位保活）。
    func updateStepDoneSound(_ isOn: Bool) {
        settings.stepDoneSound = isOn
        persistAppSettings()
    }

    func updateFinishAlert(_ isOn: Bool) {
        settings.finishAlert = isOn
        persistAppSettings()
    }

    /// 第 173 条：回答时屏幕不锁（默认开）。
    func updateKeepScreenAwake(_ isOn: Bool) {
        settings.keepScreenAwake = isOn
        persistAppSettings()
    }

    func updateTextEncodingParsingMode(_ mode: TextEncodingParsingMode) {
        settings.textEncodingSettings.mode = mode
        saveSettings()
    }

    func updateTextEncodingAutomaticScope(_ scope: TextEncodingAutomaticScope) {
        settings.textEncodingSettings.automaticScope = scope
        saveSettings()
    }

    func updateAutomaticTextEncoding(_ encoding: TextFileEncoding, isEnabled: Bool) {
        guard !encoding.isUnicode else { return }
        if isEnabled {
            settings.textEncodingSettings.customLegacyEncodings.insert(encoding)
        } else {
            settings.textEncodingSettings.customLegacyEncodings.remove(encoding)
        }
        saveSettings()
    }

    func updateManualTextEncoding(_ encoding: TextFileEncoding) {
        settings.textEncodingSettings.manualEncoding = encoding
        saveSettings()
    }

    func updateMessageStatItem(_ item: MessageStatItem, isEnabled: Bool) {
        if isEnabled {
            settings.messageStatItems.insert(item)
        } else {
            settings.messageStatItems.remove(item)
        }
        persistAppSettings()
    }

    func savePromptTemplate(title: String, content: String) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedContent.isEmpty else {
            return
        }

        settings.promptTemplates.removeAll { $0.title == trimmedTitle }
        settings.promptTemplates.insert(
            PromptTemplate(title: trimmedTitle, content: trimmedContent),
            at: 0
        )
        persistAppSettings()
    }

    func updatePromptTemplate(_ template: PromptTemplate, title: String, content: String) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedContent.isEmpty else {
            return
        }

        settings.promptTemplates.removeAll {
            $0.id != template.id && $0.title == trimmedTitle
        }

        guard let index = settings.promptTemplates.firstIndex(where: { $0.id == template.id }) else {
            settings.promptTemplates.insert(
                PromptTemplate(title: trimmedTitle, content: trimmedContent),
                at: 0
            )
            persistAppSettings()
            return
        }

        settings.promptTemplates[index].title = trimmedTitle
        settings.promptTemplates[index].content = trimmedContent
        persistAppSettings()
    }

    func updateSystemPromptTemplate(_ template: PromptTemplate, title: String, content: String) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty,
              settings.systemPromptTemplates.contains(where: { $0.id == template.id }) else {
            return
        }

        settings.systemPromptTemplates.removeAll {
            $0.id != template.id && $0.title == trimmedTitle
        }

        guard let updatedIndex = settings.systemPromptTemplates.firstIndex(where: { $0.id == template.id }) else {
            return
        }
        settings.systemPromptTemplates[updatedIndex].title = trimmedTitle
        settings.systemPromptTemplates[updatedIndex].content = trimmedContent
        persistAppSettings()
    }

    func deletePromptTemplate(_ template: PromptTemplate) {
        settings.promptTemplates.removeAll { $0.id == template.id }
        persistAppSettings()
    }

    func deleteSystemPromptTemplate(_ template: PromptTemplate) {
        settings.systemPromptTemplates.removeAll { $0.id == template.id }
        persistAppSettings()
    }
}
