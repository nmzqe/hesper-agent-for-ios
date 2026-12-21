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

    /// 第 304 条（11-30 用户："默认空白 然后一个虚影 里面说最大为xxx"）：选了"手动"、输入框还空着时也停在"手动"
    /// （没填数时存的还是 0，按默认线算）。nil = 还没出现过，照存的值：填过数就是手动。
    @State private var manualCompactionChosen: Bool?
    /// 第 304 条：手动时只填触发 Token（原来还有一条"触发比例"滑块，去掉了）。输入框里的字，空着 = 没填。
    @State private var compactionText = ""
    @FocusState private var compactionFieldFocused: Bool

    private var isManualCompaction: Bool {
        manualCompactionChosen ?? (compactionTokenLimit > 0)
    }

    private var isManualCompactionBinding: Binding<Bool> {
        Binding {
            isManualCompaction
        } set: { isManual in
            manualCompactionChosen = isManual
            if !isManual {
                compactionTokenLimit = 0
                compactionPercentage = APIConfiguration.defaultAutomaticCompactionUsagePercentage
                compactionText = ""
            }
        }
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

            if isManualCompaction {
                HStack(spacing: 12) {
                    Text("触发 Token")
                        .font(.subheadline)
                    Spacer()
                    TextField(compactionPlaceholder, text: $compactionText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 120, maxWidth: 170)
                        .focused($compactionFieldFocused)
                        .onSubmit(commitCompactionText)
                        .accessibilityLabel("触发 Token")
                }

                // 超出范围时才说（用户："不要给这个可填写的范围提示"），离开输入框时拉回边界。
                if let compactionInputError {
                    Text(compactionInputError)
                        .font(.footnote)
                        .foregroundStyle(.red)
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
        .onAppear {
            if manualCompactionChosen == nil {
                manualCompactionChosen = compactionTokenLimit > 0
            }
            compactionText = compactionTokenLimit > 0
                ? clampedCompactionTokenLimit(compactionTokenLimit).formatted() : ""
        }
        .onChange(of: compactionText) { _, _ in
            compactionTextChanged()
        }
        .onChange(of: compactionFieldFocused) { _, focused in
            if !focused { commitCompactionText() }
        }
        // 上下文上限改了，填过的数超出新范围就拉回来。
        .onChange(of: effectiveContextWindowTokens) { _, _ in
            guard compactionTokenLimit > 0, !compactionFieldFocused else { return }
            let clamped = clampedCompactionTokenLimit(compactionTokenLimit)
            if clamped != compactionTokenLimit {
                storeCompactionTokens(clamped)
                compactionText = clamped.formatted()
            }
        }
        .onDisappear(perform: commitCompactionText)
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

    /// 手动触发 Token 能填的范围：上下文上限的 10%–90%（第 304 条）。
    private var compactionTokenBounds: ClosedRange<Int> {
        let contextWindow = max(1, effectiveContextWindowTokens)
        let lowerBound = max(
            1,
            Int(Double(contextWindow) * Double(APIConfiguration.minimumAutomaticCompactionUsagePercentage) / 100)
        )
        let upperBound = max(
            lowerBound,
            Int(Double(contextWindow) * Double(APIConfiguration.maximumAutomaticCompactionUsagePercentage) / 100)
        )
        return lowerBound...upperBound
    }

    private func clampedCompactionTokenLimit(_ newValue: Int) -> Int {
        let bounds = compactionTokenBounds
        return min(max(newValue, bounds.lowerBound), bounds.upperBound)
    }

    private var compactionPlaceholder: String {
        "最大为 \(compactionTokenBounds.upperBound.formatted())"
    }

    /// 输入框里的数（只认数字，逗号这些跳过）；空着是 nil。
    private var typedCompactionTokens: Int? {
        let digits = String(compactionText.filter { $0.isASCII && $0.isNumber }.prefix(12))
        return digits.isEmpty ? nil : Int(digits)
    }

    var compactionInputError: String? {
        guard isManualCompaction, let typed = typedCompactionTokens else { return nil }
        let bounds = compactionTokenBounds
        if typed > bounds.upperBound {
            return "不能超过上下文上限的 \(APIConfiguration.maximumAutomaticCompactionUsagePercentage)%（最多 \(bounds.upperBound.formatted())）"
        }
        if typed < bounds.lowerBound {
            return "不能低于上下文上限的 \(APIConfiguration.minimumAutomaticCompactionUsagePercentage)%（最少 \(bounds.lowerBound.formatted())）"
        }
        return nil
    }

    /// 边打边存：范围里的数直接存；清空了就回到"没填"（按默认线算）；超出范围的先不存，等离开输入框拉回边界。
    private func compactionTextChanged() {
        guard isManualCompaction else { return }
        guard let typed = typedCompactionTokens else {
            if compactionTokenLimit != 0 {
                compactionTokenLimit = 0
                compactionPercentage = APIConfiguration.defaultAutomaticCompactionUsagePercentage
            }
            return
        }
        if compactionTokenBounds.contains(typed), typed != compactionTokenLimit {
            storeCompactionTokens(typed)
        }
    }

    private func commitCompactionText() {
        guard isManualCompaction, let typed = typedCompactionTokens else { return }
        let clamped = clampedCompactionTokenLimit(typed)
        if clamped != compactionTokenLimit {
            storeCompactionTokens(clamped)
        }
        let shown = clamped.formatted()
        if compactionText != shown {
            compactionText = shown
        }
    }

    private func storeCompactionTokens(_ tokens: Int) {
        compactionTokenLimit = tokens
        compactionPercentage = APIConfiguration.clampedAutomaticCompactionUsagePercentage(
            Int((Double(tokens) / Double(max(1, effectiveContextWindowTokens)) * 100).rounded())
        )
    }

    private var manualStep: Int {
        configuration.manualContextWindowUpperBound >= 128_000 ? 8_000 : 1_000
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
