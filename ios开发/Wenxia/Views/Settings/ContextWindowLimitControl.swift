import SwiftUI

/// 第 148 条（11-02 用户："这个就放到压缩上下问的选项里面 里面加上一个问号 点开也会告知原因"）：上下文用量按服务商返回还是本机估算。
/// 放在对话设置的"上下文压缩"和服务商模型页的"上下文限制"里，改的都是那个模型自己的配置。
struct ContextTokenSourcePicker: View {
    @Binding var selection: ContextTokenSource
    @State private var showsHelp = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("上下文用量")
                Button {
                    showsHelp = true
                } label: {
                    Image(systemName: "questionmark.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("上下文用量为什么有两种算法")
                Spacer(minLength: 0)
            }
            Picker("上下文用量", selection: $selection) {
                ForEach(ContextTokenSource.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .alert("上下文用量怎么算", isPresented: $showsHelp) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(ContextTokenSource.helpText)
        }
    }
}

/// 第 159 条（11-03 用户："模型可以手动设置最大输出 放在图片的位置"）：服务商模型页"上下文限制"里的"最大输出"。
/// 样子照"上下文上限"：自动识别 / 手动填写。0 = 自动（Claude 格式按识别到的输出上限发，别的格式不发）。
struct MaxOutputTokensControl: View {
    let configuration: APIConfiguration
    @Binding var value: Int

    private var isAutomaticBinding: Binding<Bool> {
        Binding {
            value == 0
        } set: { isAutomatic in
            if isAutomatic {
                value = 0
            } else if value == 0 {
                value = Self.clamped(configuration.detectedOutputTokenLimit(for: configuration.model)
                    ?? APIConfiguration.anthropicFallbackMaxTokens)
            }
        }
    }

    private var manualValueBinding: Binding<Int> {
        Binding {
            value
        } set: { newValue in
            value = Self.clamped(newValue)
        }
    }

    static func clamped(_ tokens: Int) -> Int {
        let range = APIConfiguration.manualMaxOutputTokensRange
        return min(max(tokens, range.lowerBound), range.upperBound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最大输出")
                .font(.subheadline.weight(.semibold))

            Picker("最大输出", selection: isAutomaticBinding) {
                Text("自动识别").tag(true)
                Text("手动填写").tag(false)
            }
            .pickerStyle(.segmented)

            if value > 0 {
                HStack(spacing: 12) {
                    Text("输出 Token")
                        .font(.subheadline)
                    Spacer()
                    TextField("Token 数", value: manualValueBinding, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 120, maxWidth: 170)
                }
            }

            LabeledContent("当前") {
                Text(value > 0
                    ? "手动 \(APIConfiguration.formattedTokenLimit(value))"
                    : "自动 · \(configuration.detectedOutputTokenSummary)")
                    .foregroundStyle(.secondary)
            }

            Text("手动填了，每次请求都按这个数发；对话设置里填了“最大输出长度”时以对话设置为准。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

struct ContextWindowLimitControl: View {
    let configuration: APIConfiguration
    @Binding var value: Int
    @Binding var compactionPercentage: Int
    @Binding var compactionTokenLimit: Int

    private var isAutomaticBinding: Binding<Bool> {
        Binding {
            value == 0
        } set: { isAutomatic in
            if isAutomatic {
                value = 0
            } else if value == 0 {
                value = configuration.detectedMaxContextWindowTokens
            }
        }
    }

    private var manualValueBinding: Binding<Int> {
        Binding {
            value > 0 ? value : configuration.detectedMaxContextWindowTokens
        } set: { newValue in
            value = configuration.clampedManualContextWindow(newValue)
        }
    }

    private var compactionPercentageSliderBinding: Binding<Double> {
        Binding {
            Double(currentCompactionTriggerPercentage)
        } set: { newValue in
            let percentage = APIConfiguration.clampedAutomaticCompactionUsagePercentage(
                Int(newValue.rounded())
            )
            compactionPercentage = percentage
            if compactionTokenLimit > 0 {
                compactionTokenLimit = clampedCompactionTokenLimit(
                    Int(Double(effectiveContextWindowTokens) * Double(percentage) / 100)
                )
            }
        }
    }

    private var isManualCompactionBinding: Binding<Bool> {
        Binding {
            compactionTokenLimit > 0
        } set: { isManual in
            if isManual {
                if compactionTokenLimit <= 0 {
                    compactionTokenLimit = percentageBasedCompactionTokenThreshold
                }
            } else {
                compactionTokenLimit = 0
                compactionPercentage = APIConfiguration.defaultAutomaticCompactionUsagePercentage
            }
        }
    }

    private var compactionTokenLimitBinding: Binding<Int> {
        Binding {
            compactionTokenLimit > 0
                ? clampedCompactionTokenLimit(compactionTokenLimit)
                : percentageBasedCompactionTokenThreshold
        } set: { newValue in
            compactionTokenLimit = clampedCompactionTokenLimit(newValue)
        }
    }

    private var compactionPercentageRange: ClosedRange<Double> {
        ClosedRange(
            uncheckedBounds: (
                lower: Double(APIConfiguration.minimumAutomaticCompactionUsagePercentage),
                upper: Double(APIConfiguration.maximumAutomaticCompactionUsagePercentage)
            )
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("上下文上限")
                .font(.subheadline.weight(.semibold))

            Picker("上下文上限", selection: isAutomaticBinding) {
                Text("自动识别").tag(true)
                Text("手动填写").tag(false)
            }
            .pickerStyle(.segmented)

            if value > 0 {
                HStack(spacing: 12) {
                    Text("上下文 Token")
                        .font(.subheadline)
                    Spacer()
                    TextField("Token 数", value: manualValueBinding, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 120, maxWidth: 170)
                }

                Stepper(
                    "微调：\(APIConfiguration.formattedTokenLimit(manualValueBinding.wrappedValue))",
                    value: manualValueBinding,
                    in: manualRange,
                    step: manualStep
                )
            }

            // 没填模型时不给兜底数字（2026-10-03 用户："未填写模型就直接啥也不说"）；手动填了上限照常显示。
            if showsCurrentLimit {
                LabeledContent("当前上限") {
                    Text(currentContextWindowSummary)
                        .foregroundStyle(.secondary)
                }
            }

            if showsDetectionResult {
                LabeledContent("识别结果") {
                    Text(configuration.detectedContextWindowSummary)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            Text("自动压缩阈值")
                .font(.subheadline.weight(.semibold))

            Picker("压缩方式", selection: isManualCompactionBinding) {
                Text("自动").tag(false)
                Text("手动").tag(true)
            }
            .pickerStyle(.segmented)

            LabeledContent("当前阈值") {
                Text(compactionThresholdSummary)
                    .foregroundStyle(.secondary)
            }

            if compactionTokenLimit > 0 {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("触发比例")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text("\(compactionPercentage)%")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(compactionPercentageTint)
                    }

                    Slider(
                        value: compactionPercentageSliderBinding,
                        in: compactionPercentageRange,
                        step: 1
                    )
                    .tint(compactionPercentageTint)

                    HStack {
                        Text("更早压缩")
                        Spacer()
                        Text("更接近上限")
                    }
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)

                HStack(spacing: 12) {
                    Text("触发 Token")
                        .font(.subheadline)
                    Spacer()
                    TextField("Token 数", value: compactionTokenLimitBinding, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 120, maxWidth: 170)
                }

                compactionPercentageNotice
            } else {
                // 10-22 第 55 条默认改成 60%，这句原来还写着 75%（第 62 条巡览时发现）。
                Text("自动模式在 \(APIConfiguration.defaultAutomaticCompactionUsagePercentage)% 触发，为本轮输入和模型输出预留余量。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Text("模型表只用于自动识别。中转站、本地模型或私有改名模型建议手动填写上下文上限。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var hasModel: Bool {
        !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 回归直接读这两个判断（SwiftUI 文字在测试里读不到）。
    var showsCurrentLimit: Bool { hasModel || value > 0 }
    var showsDetectionResult: Bool { hasModel }

    private var effectiveContextWindowTokens: Int {
        if value > 0 {
            return configuration.clampedManualContextWindow(value)
        }
        return configuration.detectedMaxContextWindowTokens
    }

    private var currentContextWindowSummary: String {
        if value > 0 {
            return "手动 \(APIConfiguration.formattedTokenLimit(effectiveContextWindowTokens))"
        }
        return configuration.contextWindowLimitSummary
    }

    private var percentageBasedCompactionTokenThreshold: Int {
        let percentage = compactionTokenLimit > 0
            ? compactionPercentage
            : APIConfiguration.defaultAutomaticCompactionUsagePercentage
        return max(
            1,
            Int(
                Double(effectiveContextWindowTokens)
                    * Double(percentage)
                    / 100
            )
        )
    }

    private var currentCompactionTokenThreshold: Int {
        if compactionTokenLimit > 0 {
            return clampedCompactionTokenLimit(compactionTokenLimit)
        }
        return percentageBasedCompactionTokenThreshold
    }

    private var currentCompactionTriggerPercentage: Int {
        guard effectiveContextWindowTokens > 0 else {
            return 0
        }
        return min(
            100,
            max(
                0,
                Int(
                    (Double(currentCompactionTokenThreshold)
                        / Double(effectiveContextWindowTokens)
                        * 100).rounded()
                )
            )
        )
    }

    var compactionThresholdSummary: String {
        let tokens = APIConfiguration.formattedTokenLimit(currentCompactionTokenThreshold)
        if compactionTokenLimit > 0 {
            return "\(tokens) · 约 \(currentCompactionTriggerPercentage)%"
        }
        // 上限是兜底估出来的，换算成 token 数没有意义。
        guard hasModel || value > 0 else { return "\(APIConfiguration.defaultAutomaticCompactionUsagePercentage)%" }
        return "\(APIConfiguration.defaultAutomaticCompactionUsagePercentage)% · 约 \(tokens)"
    }

    private func clampedCompactionTokenLimit(_ newValue: Int) -> Int {
        let contextWindow = max(1, effectiveContextWindowTokens)
        let lowerBound = max(
            1,
            Int(
                Double(contextWindow)
                    * Double(APIConfiguration.minimumAutomaticCompactionUsagePercentage)
                    / 100
            )
        )
        let upperBound = max(
            lowerBound,
            Int(
                Double(contextWindow)
                    * Double(APIConfiguration.maximumAutomaticCompactionUsagePercentage)
                    / 100
            )
        )
        return min(max(newValue, lowerBound), upperBound)
    }

    private var manualStep: Int {
        configuration.manualContextWindowUpperBound >= 128_000 ? 8_000 : 1_000
    }

    private var compactionPercentageTint: Color {
        if currentCompactionTriggerPercentage >= 85 {
            return .red
        }
        if currentCompactionTriggerPercentage >= 80 {
            return .orange
        }
        return Color.accentColor
    }

    private var compactionPercentageNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold))
                .padding(.top, 1)

            Text("设置越高，越容易出现 API 报错；输入 Token 消耗更多，留给本轮输入、工具结果和模型输出的余量更少。")
                .font(.footnote)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
        .foregroundStyle(.orange)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var manualRange: ClosedRange<Int> {
        let upperBound = configuration.manualContextWindowUpperBound
        return min(APIConfiguration.minimumManualContextWindowTokens, upperBound)...upperBound
    }

}
