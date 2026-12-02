import Foundation
import SwiftUI

private struct ReasoningPrimaryOption: Identifiable {
    let value: String
    let title: String

    var id: String { value }
}

/// 第 245 条（11-22 用户："思考强度不应该放到这个啥里面"）：思考强度在对话设置里单独一页，"生成参数"页只放温度这类。
enum ParameterGroupScope {
    /// 温度、Top P、最大输出长度这类（不含思考强度）。
    case generation
    /// 只有思考强度。
    case reasoning
}

struct ParameterControlGroup: View {
    @Binding var configuration: APIConfiguration
    let parameterSupport: ModelParameterSupport
    /// 第 111 条：高级设置"参数"怎么定（只管温度这类）；手动指定不看探测结果、每个都能开。思考强度不受它影响。
    var probeMode: CapabilityProbeMode = .automatic
    var scope: ParameterGroupScope = .generation
    let onModeChange: (APIConfiguration, ModelParameter, ParameterOverride) -> Void

    private var visibleParameters: [ModelParameter] {
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(configID: normalized.id, baseURL: normalized.baseURL, protocolMode: normalized.protocolMode, model: normalized.model)
        return ModelParameter.allCases.filter { parameter in
            guard parameter.isApplicable(to: normalized.protocolMode) else {
                return false
            }
            if parameter == .reasoningEffort {
                // 思考能力需要显示“非思考模型/未确认”等解释，即使底层参数表把
                // reasoningEffort 记为 unsupported，也不能把整行静默隐藏。
                return scope == .reasoning
            }
            guard scope == .generation else {
                return false
            }
            switch probeMode {
            case .omitted:
                return false
            case .manual, .forced:   // "强制发送"只给图片用，参数这里当手动指定
                return true
            case .automatic:
                return parameterSupport.capability(key, parameter).isVisibleInUI
            }
        }
    }

    private var unsupportedParameters: [ModelParameter] {
        guard probeMode == .automatic, scope == .generation else {
            return []
        }
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(configID: normalized.id, baseURL: normalized.baseURL, protocolMode: normalized.protocolMode, model: normalized.model)
        return ModelParameter.allCases.filter { parameter in
            parameter != .reasoningEffort
                && parameter.isApplicable(to: normalized.protocolMode)
                && parameterSupport.capability(key, parameter).probe == .unsupported
        }
    }

    var body: some View {
        ForEach(visibleParameters) { parameter in
            ParameterControl(
                configuration: $configuration,
                parameter: parameter,
                capability: capability(for: parameter),
                featureCapability: featureCapability,
                showsProbeState: probeMode == .automatic
            ) { mode in
                onModeChange(configuration, parameter, mode)
            }
        }

        if !unsupportedParameters.isEmpty {
            DisclosureGroup {
                Text("该模型不支持以下参数")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)

                ForEach(unsupportedParameters) { parameter in
                    Label(parameter.title, systemImage: parameter.systemImage)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                }
            } label: {
                Label("不支持的参数", systemImage: "eye.slash")
            }
        }
    }

    private func capability(for parameter: ModelParameter) -> ParameterCapability {
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(configID: normalized.id, baseURL: normalized.baseURL, protocolMode: normalized.protocolMode, model: normalized.model)
        return parameterSupport.capability(key, parameter)
    }

    private var featureCapability: ModelFeatureCapability {
        Self.featureCapability(configuration: configuration, parameterSupport: parameterSupport)
    }

    /// 思考强度用的能力：探测结果再叠上内置表。对话设置首屏的"思考强度"磁贴也用这一份（第 245 条）。
    static func featureCapability(configuration: APIConfiguration, parameterSupport: ModelParameterSupport) -> ModelFeatureCapability {
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(configID: normalized.id, baseURL: normalized.baseURL, protocolMode: normalized.protocolMode, model: normalized.model)
        var feature = parameterSupport.featureCapability(key)
        if let catalog = normalized.reasoningRequestCatalogEntry {
            feature.applyReasoningCatalog(catalog)
        }
        return feature
    }

    /// 第 245 条：对话设置首屏"思考强度"磁贴那行小字（现在是哪一档）和亮不亮（开着思考才亮）。
    /// 判断和下面 `ParameterControl` 里的分段选择一致：开关类看是不是关了，只能思考的看是自动还是手选了某档。
    static func reasoningSummary(configuration: APIConfiguration, parameterSupport: ModelParameterSupport) -> (title: String, isOn: Bool) {
        let feature = featureCapability(configuration: configuration, parameterSupport: parameterSupport)
        let normalized = configuration.providerCompatibleConfiguration
        let key = ModelKey(configID: normalized.id, baseURL: normalized.baseURL, protocolMode: normalized.protocolMode, model: normalized.model)
        let override = parameterSupport.capability(key, .reasoningEffort).override
        let current = ReasoningEffort(rawValue: configuration.reasoningEffort)
        let namedLevel = current.flatMap { effort in
            effort.isNamedReasoningLevel && feature.supportedReasoningLevels.contains(effort) ? effort : nil
        }
        switch feature.reasoningControlKind {
        case .toggle:
            let isOff = override == .off || current == ReasoningEffort.none
            return (isOff ? "关闭" : "开启", !isOff)
        case .toggleWithEffort:
            let isOff = override == .off || current == ReasoningEffort.none
            return (isOff ? "关闭" : (namedLevel?.title ?? "开启"), !isOff)
        case .thinkingOnly:
            if let forced = forcedSummary(override: override, configuration: normalized, feature: feature) {
                return forced
            }
            if override == .manual, let namedLevel {
                return (namedLevel.title, true)
            }
            return ("自动", true)
        case .nonThinking:
            return ("非思考模型", false)
        case .unconfirmed:
            return forcedSummary(override: override, configuration: normalized, feature: feature) ?? ("未确认", false)
        }
    }

    /// 第 269 条：选了"强制"时磁贴那行小字写"强制 · medium"；强制关闭不亮。
    private static func forcedSummary(override: ParameterOverride, configuration: APIConfiguration, feature: ModelFeatureCapability) -> (title: String, isOn: Bool)? {
        guard override == .forced,
              let level = ReasoningRequestResolver.forcedLevel(
                current: configuration.reasoningEffort,
                levels: ReasoningRequestResolver.forcedLevels(for: configuration, feature: feature)
              ) else {
            return nil
        }
        return ("强制 · \(level.title)", level != .none)
    }
}

struct ParameterControl: View {
    @Binding var configuration: APIConfiguration
    let parameter: ModelParameter
    let capability: ParameterCapability
    let featureCapability: ModelFeatureCapability
    /// 手动指定时不探测，说明前面不写"未探测 / 支持"（第 111 条）。
    var showsProbeState = true
    let onModeChange: (ParameterOverride) -> Void

    @State private var draftText: String?
    @State private var isShowingReasoningProbeHelp = false
    @FocusState private var isTextFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            explanation
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if parameter == .reasoningEffort {
                reasoningControl
            } else if capability.override == .manual {
                valueControl
            }
        }
        .padding(.vertical, 6)
        .onChange(of: isTextFieldFocused) { _, isFocused in
            if !isFocused {
                draftText = nil
            }
        }
        .onChange(of: capability.override) { _, newMode in
            if newMode == .auto || newMode == .off {
                draftText = nil
            }
        }
    }

    /// 第一行只放名字和模式；"未探测""支持"挪到说明文字开头（`explanation`）。
    /// 第 62 条：原来名字、状态、模式挤一行，名字被折成"Temperatu / re""最大输出 / 长度"。
    /// 推理强度没有模式菜单，状态（带"?"说明）照旧放第一行。
    private var header: some View {
        HStack(spacing: 10) {
            Label(parameter.title, systemImage: parameter.systemImage)
                .font(.body.weight(.medium))

            Spacer()

            if parameter == .reasoningEffort {
                probeStatus
            } else {
                Picker("模式", selection: modeBinding) {
                    ForEach(ParameterOverride.allCases.filter { $0 != .forced }) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
            }
        }
    }

    private var explanation: Text {
        if parameter == .reasoningEffort || !showsProbeState {
            return Text(parameter.explanation)
        }
        let status = Text(capability.probe.title).foregroundStyle(capability.probe.tint)
        return Text("\(status) · \(parameter.explanation)")
    }

    /// 推理强度第一行右边的状态；别的参数的状态在说明文字开头。
    @ViewBuilder
    private var probeStatus: some View {
        switch featureCapability.reasoningControlKind {
        case .toggle, .toggleWithEffort, .thinkingOnly:
            Label(ParameterProbeState.supported.title, systemImage: ParameterProbeState.supported.systemImage)
                .font(.caption)
                .foregroundStyle(ParameterProbeState.supported.tint)
                .labelStyle(.titleAndIcon)
        case .nonThinking:
            Label("非思考模型", systemImage: "minus.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
        case .unconfirmed:
            HStack(spacing: 4) {
                Text("未确认")

                Button {
                    isShowingReasoningProbeHelp = true
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看思考强度未确认的原因")
                .popover(
                    isPresented: $isShowingReasoningProbeHelp,
                    attachmentAnchor: .rect(.bounds),
                    arrowEdge: .top
                ) {
                    reasoningProbeHelp
                        .presentationCompactAdaptation(.popover)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var reasoningProbeHelp: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("为什么是“未确认”？")
                .font(.headline)

            Text(reasoningProbeHelpReason)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            Text("“未确认”不等于“不支持”。为避免发送可能无效的字段，App 只开放有明确证据支持的思考等级。你可以确认请求格式和中转站兼容性后重新探测。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(idealWidth: 310)
    }

    private var reasoningProbeHelpReason: String {
        let states = Array(featureCapability.reasoningEffortLevels.values)
            + featureCapability.reasoningStrategyProbeStates.values.flatMap { $0.values }
        if states.contains(.accepted) {
            return "其他生成参数已经探测完成。接口也接受了思考字段，但响应没有回显实际等级，也没有提供足够的思考内容或 Token 差异，App 无法确认字段是否真正生效。中转站可能忽略了字段，或没有完整转发返回信息。"
        }
        if states.contains(.failed) {
            return "其他生成参数已经探测完成，但思考等级测试没有得到可验证结果。常见原因包括中转站网关格式不规范、思考字段未完整转发、返回结构与所选请求格式不一致，以及临时网络或鉴权错误。"
        }
        return "其他生成参数已经探测完成，但当前响应不足以确认思考等级。常见原因包括中转站没有完整转发思考字段、返回格式不规范，或模型只支持思考开关而不支持多个等级。"
    }

    @ViewBuilder
    private var valueControl: some View {
        switch parameter {
        case .temperature, .topP, .minP, .frequencyPenalty, .presencePenalty:
            numericControl(range: parameter.range ?? 0...1)
        case .topK:
            integerControl(for: .topK)
        case .maxTokens:
            integerControl(for: .maxTokens)
        case .reasoningEffort:
            reasoningControl
        }
    }

    private func numericControl(range: ClosedRange<Double>) -> some View {
        HStack(spacing: 12) {
            Slider(value: numericSliderBinding(range: range), in: range, step: 0.01)

            TextField(parameter.title, text: numericTextBinding(range: range))
                .keyboardType(range.lowerBound < 0 ? .numbersAndPunctuation : .decimalPad)
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .frame(width: 96)
                .autocorrectionDisabled()
                .focused($isTextFieldFocused)
        }
    }

    private func integerControl(for parameter: ModelParameter) -> some View {
        HStack {
            Text("0 表示默认")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            TextField("0", text: integerTextBinding(for: parameter))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)
                .autocorrectionDisabled()
                .focused($isTextFieldFocused)
        }
    }

    private var reasoningControl: some View {
        Group {
            switch featureCapability.reasoningControlKind {
            case .toggle:
                reasoningPrimaryPicker(options: [
                    ReasoningPrimaryOption(value: "off", title: "关闭"),
                    ReasoningPrimaryOption(value: "on", title: "开启")
                ])
            case .toggleWithEffort:
                VStack(alignment: .leading, spacing: 10) {
                    reasoningPrimaryPicker(options: [
                        ReasoningPrimaryOption(value: "off", title: "关闭"),
                        ReasoningPrimaryOption(value: "on", title: "开启")
                    ])
                    if reasoningPrimarySelection == "on" {
                        reasoningLevelPicker(
                            title: "开启时的等级",
                            emptyMessage: "当前没有已确认支持的思考档位",
                            includesDefault: true
                        )
                    }
                }
            case .thinkingOnly:
                // 第 269 条：自动 / 手动 / 强制（11-27 用户定）。
                VStack(alignment: .leading, spacing: 10) {
                    reasoningPrimaryPicker(options: [
                        ReasoningPrimaryOption(value: "auto", title: "自动"),
                        ReasoningPrimaryOption(value: "manual", title: "手动"),
                        ReasoningPrimaryOption(value: "forced", title: "强制")
                    ])
                    if reasoningPrimarySelection == "manual" {
                        reasoningLevelPicker(
                            title: "手动选择等级",
                            emptyMessage: "当前没有已确认可选的思考档位",
                            includesDefault: false
                        )
                    } else if reasoningPrimarySelection == "forced" {
                        forcedReasoningControls
                    }
                }
            case .nonThinking:
                Label("非思考模型", systemImage: "minus.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .unconfirmed:
                // 第 269 条：没探测出来时没有"手动"，可以"强制"自己选一档（11-27 用户："没有探测出来就强制"，选 A：默认还是自动）。
                VStack(alignment: .leading, spacing: 10) {
                    Label("思考能力尚未确认。想要思考可以选“强制”，自己定一档。", systemImage: "questionmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    reasoningPrimaryPicker(options: [
                        ReasoningPrimaryOption(value: "auto", title: "自动"),
                        ReasoningPrimaryOption(value: "forced", title: "强制")
                    ])
                    if reasoningPrimarySelection == "forced" {
                        forcedReasoningControls
                    }
                }
            }
        }
    }

    /// 第 269 条："强制"能选的档（这种请求格式的全部标准档）、当前是哪档。
    private var forcedReasoningLevels: [ReasoningEffort] {
        ReasoningRequestResolver.forcedLevels(
            for: configuration.providerCompatibleConfiguration,
            feature: featureCapability
        )
    }

    private var forcedReasoningLevel: ReasoningEffort? {
        ReasoningRequestResolver.forcedLevel(current: configuration.reasoningEffort, levels: forcedReasoningLevels)
    }

    private var forcedLevelBinding: Binding<String> {
        Binding {
            forcedReasoningLevel?.rawValue ?? ""
        } set: { value in
            guard let effort = ReasoningEffort(rawValue: value), forcedReasoningLevels.contains(effort) else {
                return
            }
            applyReasoningSelection(effort, override: .forced)
        }
    }

    @ViewBuilder
    private var forcedReasoningControls: some View {
        let levels = forcedReasoningLevels
        if levels.isEmpty {
            Label("这种请求格式没有可以强制的思考字段", systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            if levels.count > 4 {
                Picker("强制的档位", selection: forcedLevelBinding) {
                    ForEach(levels) { effort in
                        Text(effort.title).tag(effort.rawValue)
                    }
                }
                .pickerStyle(.menu)
            } else {
                Picker("强制的档位", selection: forcedLevelBinding) {
                    ForEach(levels) { effort in
                        Text(effort.title).tag(effort.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }
            Label("不看探测结果，选哪档就发哪档；模型不支持时请求会报错。", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var supportedReasoningLevels: [ReasoningEffort] {
        featureCapability.supportedReasoningLevels
    }

    private var preferredReasoningEnableEffort: ReasoningEffort {
        featureCapability.preferredReasoningEnableEffort
    }

    private var reasoningPrimarySelection: String {
        switch featureCapability.reasoningControlKind {
        case .toggle, .toggleWithEffort:
            let isOff = capability.override == .off
                || configuration.reasoningEffort == ReasoningEffort.none.rawValue
            return isOff ? "off" : "on"
        case .thinkingOnly:
            if capability.override == .manual {
                return "manual"
            }
            return capability.override == .forced ? "forced" : "auto"
        case .unconfirmed:
            return capability.override == .forced ? "forced" : "auto"
        case .nonThinking:
            return ""
        }
    }

    private var reasoningPrimaryBinding: Binding<String> {
        Binding {
            reasoningPrimarySelection
        } set: { value in
            guard parameter == .reasoningEffort else {
                return
            }

            switch featureCapability.reasoningControlKind {
            case .toggle:
                applyReasoningSelection(
                    value == "off" ? ReasoningEffort.none : preferredReasoningEnableEffort,
                    override: .manual
                )
            case .toggleWithEffort:
                if value == "off" {
                    applyReasoningSelection(ReasoningEffort.none, override: .manual)
                } else {
                    let current = ReasoningEffort(rawValue: configuration.reasoningEffort)
                    let selected: ReasoningEffort
                    if let current,
                       current.isNamedReasoningLevel,
                       supportedReasoningLevels.contains(current) {
                        selected = current
                    } else {
                        selected = preferredReasoningEnableEffort
                    }
                    applyReasoningSelection(selected, override: .manual)
                }
            case .thinkingOnly, .unconfirmed:
                if value == "auto" {
                    applyReasoningSelection(nil, override: .auto)
                } else if value == "forced" {
                    applyReasoningSelection(forcedReasoningLevel, override: .forced)
                } else {
                    let current = ReasoningEffort(rawValue: configuration.reasoningEffort)
                    let selected: ReasoningEffort
                    if let current,
                       current.isNamedReasoningLevel,
                       supportedReasoningLevels.contains(current) {
                        selected = current
                    } else {
                        selected = supportedReasoningLevels.first ?? .on
                    }
                    applyReasoningSelection(selected, override: .manual)
                }
            case .nonThinking:
                break
            }
        }
    }

    private var reasoningLevelBinding: Binding<String> {
        Binding {
            let current = ReasoningEffort(rawValue: configuration.reasoningEffort)
            if let current,
               current.isNamedReasoningLevel,
               supportedReasoningLevels.contains(current) {
                return current.rawValue
            }
            if featureCapability.reasoningControlKind == .thinkingOnly {
                return supportedReasoningLevels.first?.rawValue ?? ReasoningEffort.on.rawValue
            }
            return preferredReasoningEnableEffort.rawValue
        } set: { value in
            let isSupportedLevel = supportedReasoningLevels.contains { $0.rawValue == value }
            let isDefault = featureCapability.reasoningControlKind == .toggleWithEffort
                && value == preferredReasoningEnableEffort.rawValue
            guard isSupportedLevel || isDefault else {
                return
            }
            applyReasoningSelection(
                ReasoningEffort(rawValue: value) ?? .on,
                override: .manual
            )
        }
    }

    private func applyReasoningSelection(
        _ effort: ReasoningEffort?,
        override: ParameterOverride
    ) {
        draftText = nil
        configuration.reasoningEffort = effort?.rawValue ?? ""
        onModeChange(override)
    }

    private func reasoningPrimaryPicker(options: [ReasoningPrimaryOption]) -> some View {
        Picker("思考模式", selection: reasoningPrimaryBinding) {
            ForEach(options) { option in
                Text(option.title).tag(option.value)
            }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private func reasoningLevelPicker(
        title: String,
        emptyMessage: String,
        includesDefault: Bool
    ) -> some View {
        if supportedReasoningLevels.isEmpty {
            Label(emptyMessage, systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if supportedReasoningLevels.count > 4 {
            Picker(title, selection: reasoningLevelBinding) {
                if includesDefault {
                    Text("默认").tag(preferredReasoningEnableEffort.rawValue)
                }
                ForEach(supportedReasoningLevels) { effort in
                    Text(effort.title).tag(effort.rawValue)
                }
            }
            .pickerStyle(.menu)
        } else {
            Picker(title, selection: reasoningLevelBinding) {
                if includesDefault {
                    Text("默认").tag(preferredReasoningEnableEffort.rawValue)
                }
                ForEach(supportedReasoningLevels) { effort in
                    Text(effort.title).tag(effort.rawValue)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var modeBinding: Binding<ParameterOverride> {
        Binding {
            capability.override
        } set: { newMode in
            onModeChange(newMode)
            if newMode == .auto {
                resetToDefaultValues()
                draftText = nil
            } else if newMode == .manual,
                      parameter == .reasoningEffort,
                      !supportedReasoningLevels.contains(where: { $0.rawValue == configuration.reasoningEffort }) {
                configuration.reasoningEffort = supportedReasoningLevels.first?.rawValue ?? ReasoningEffort.on.rawValue
            }
        }
    }

    private var isAuto: Bool {
        capability.override == .auto
    }

    private func resetToDefaultValues() {
        switch parameter {
        case .temperature:
            configuration.temperature = 0.7
        case .topP:
            configuration.topP = 1.0
        case .minP:
            configuration.minP = 0
        case .frequencyPenalty, .presencePenalty:
            setCurrentDoubleValue(0, for: parameter)
        case .topK, .maxTokens:
            setCurrentIntegerValue(0, for: parameter)
        case .reasoningEffort:
            configuration.reasoningEffort = ""
        }
    }

    private func numericSliderBinding(range: ClosedRange<Double>) -> Binding<Double> {
        Binding {
            displayDoubleValue(for: parameter)
        } set: { newValue in
            guard capability.override == .manual else { return }
            let clamped = min(max(newValue, range.lowerBound), range.upperBound)
            setCurrentDoubleValue(clamped, for: parameter)
            draftText = nil
        }
    }

    private func numericTextBinding(range: ClosedRange<Double>) -> Binding<String> {
        Binding {
            if let draftText {
                return draftText
            }
            return formattedDouble(displayDoubleValue(for: parameter))
        } set: { newValue in
            guard capability.override == .manual else { return }

            draftText = newValue
            if newValue.isEmpty {
                setCurrentDoubleValue(defaultDoubleValue(for: parameter), for: parameter)
                return
            }

            let normalized = newValue.replacingOccurrences(of: ",", with: ".")
            guard !["-", ".", "-."].contains(normalized),
                  let parsed = Double(normalized) else {
                return
            }

            let clamped = min(max(parsed, range.lowerBound), range.upperBound)
            setCurrentDoubleValue(clamped, for: parameter)
        }
    }

    private func integerTextBinding(for parameter: ModelParameter) -> Binding<String> {
        Binding {
            if let draftText {
                return draftText
            }
            return String(displayIntegerValue(for: parameter))
        } set: { newValue in
            guard capability.override == .manual else { return }

            let digits = newValue.filter(\.isNumber)
            draftText = digits
            if digits.isEmpty {
                setCurrentIntegerValue(0, for: parameter)
                return
            }

            setCurrentIntegerValue(Int(digits) ?? 0, for: parameter)
        }
    }

    private func defaultDoubleValue(for parameter: ModelParameter) -> Double {
        switch parameter {
        case .temperature:
            return 0.7
        case .topP:
            return 1.0
        case .minP, .frequencyPenalty, .presencePenalty:
            return 0
        case .topK, .maxTokens, .reasoningEffort:
            return 0
        }
    }

    private func displayDoubleValue(for parameter: ModelParameter) -> Double {
        if isAuto {
            return defaultDoubleValue(for: parameter)
        }
        return currentDoubleValue(for: parameter)
    }

    private func displayIntegerValue(for parameter: ModelParameter) -> Int {
        if isAuto {
            return 0
        }
        return currentIntegerValue(for: parameter)
    }

    private func currentDoubleValue(for parameter: ModelParameter) -> Double {
        switch parameter {
        case .temperature:
            return configuration.temperature
        case .topP:
            return configuration.topP
        case .minP:
            return configuration.minP
        case .frequencyPenalty:
            return configuration.frequencyPenalty
        case .presencePenalty:
            return configuration.presencePenalty
        case .topK, .maxTokens, .reasoningEffort:
            return 0
        }
    }

    private func setCurrentDoubleValue(_ value: Double, for parameter: ModelParameter) {
        switch parameter {
        case .temperature:
            configuration.temperature = value
        case .topP:
            configuration.topP = value
        case .minP:
            configuration.minP = value
        case .frequencyPenalty:
            configuration.frequencyPenalty = value
        case .presencePenalty:
            configuration.presencePenalty = value
        case .topK, .maxTokens, .reasoningEffort:
            break
        }
    }

    private func currentIntegerValue(for parameter: ModelParameter) -> Int {
        switch parameter {
        case .topK:
            return configuration.topK
        case .maxTokens:
            return configuration.maxTokens
        case .temperature, .topP, .minP, .frequencyPenalty, .presencePenalty, .reasoningEffort:
            return 0
        }
    }

    private func setCurrentIntegerValue(_ value: Int, for parameter: ModelParameter) {
        switch parameter {
        case .topK:
            configuration.topK = value
        case .maxTokens:
            configuration.maxTokens = value
        case .temperature, .topP, .minP, .frequencyPenalty, .presencePenalty, .reasoningEffort:
            break
        }
    }

    private func formattedDouble(_ value: Double) -> String {
        var text = String(format: "%.4f", value)
        while text.contains(".") && text.last == "0" {
            text.removeLast()
        }
        if text.last == "." {
            text.removeLast()
        }
        return text
    }
}

private extension ModelParameter {
    var explanation: String {
        switch self {
        case .temperature:
            return "控制回答的随机性。数值越低越稳定，越高越灵活多样。"
        case .topP:
            return "只从累计概率范围内选择内容。数值越低，回答越集中和保守。"
        case .topK:
            return "只从概率最高的前 K 个候选中选择。数值越低，输出越稳定。"
        case .minP:
            return "过滤概率过低的候选内容。数值越高，越少选择低概率内容。"
        case .maxTokens:
            return "限制单次回答的最大输出长度。填写 0 时使用服务商默认值。"
        case .frequencyPenalty:
            return "根据内容出现次数降低重复倾向。数值越高，越少反复使用相同表达。"
        case .presencePenalty:
            return "降低已经出现过的内容再次出现的倾向。数值越高，越鼓励引入新内容。"
        case .reasoningEffort:
            return "控制模型的推理深度。更高强度通常更慢，并可能消耗更多 Token。"
        }
    }

    var systemImage: String {
        switch self {
        case .temperature:
            return "thermometer.medium"
        case .topP:
            return "slider.horizontal.2.square"
        case .topK:
            return "number"
        case .minP:
            return "slider.horizontal.3"
        case .maxTokens:
            return "text.word.spacing"
        case .frequencyPenalty:
            return "repeat"
        case .presencePenalty:
            return "person.text.rectangle"
        case .reasoningEffort:
            return "lightbulb"
        }
    }
}

private extension ParameterProbeState {
    var title: String {
        switch self {
        case .unknown:
            return "未探测"
        case .supported:
            return "支持"
        case .unsupported:
            return "不支持"
        }
    }

    var systemImage: String {
        switch self {
        case .unknown:
            return "questionmark.circle"
        case .supported:
            return "checkmark.circle"
        case .unsupported:
            return "exclamationmark.triangle"
        }
    }

    var tint: Color {
        switch self {
        case .unknown:
            return .secondary
        case .supported:
            return .green
        case .unsupported:
            return .orange
        }
    }
}
