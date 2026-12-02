// Appended only to the isolated simulator app (prepare-streaming-regressions.mjs). Measurement only.
//
// 2026-10-05 正文越写越卡的对照开关，运行时由 WENXIA_AB（逗号分隔）打开，不设就和正式 App 完全一样。
// 两项修复（正文全文转原生字符串、写完的页封存进独立宿主）已进 App，开关用来退回原来的做法，
// 在同一份编译里对照新旧：
// - bridgedText：流式正文退回从 NSMutableString 复制出来的桥接字符串；
// - inlinePages：写完的页退回不封存，直接挂在整篇正文那棵 SwiftUI 树上。
// 查因时用过的 nativeText / standinPages 两个开关，对应的做法已经进了 App 或不再需要，见
// tests/results/20261005-long-reasoning-ruler/RESULTS.md §10。2026-10-07 查第 24 条用过的 syncPages
// （分页和正在写的那段字同一次更新）10-08 已进 App，开关删了，对照数据见
// tests/results/20261007-completion-jump/RESULTS.md §6。
enum AnswerPathAB {
    static let flags: Set<String> = Set(
        (ProcessInfo.processInfo.environment["WENXIA_AB"] ?? "").split(separator: ",").map(String.init))
    static let bridgedText = flags.contains("bridgedText")
    static let inlinePages = flags.contains("inlinePages")
    /// 2026-10-10 第 41 条：退回改之前——正在写的那一行不常驻（滑出屏幕跟着格子拆、离开聊天跟着暂停）。
    static let oldOffscreen = flags.contains("oldOffscreen")
    /// 2026-10-17 第 50 条：引用退回竖条和内容并排放在 `HStack` 里（内容量三遍）。
    static let quoteHStack = flags.contains("quoteHStack")
    /// 2026-10-18 第 50 条实验：尾巴里的列表、引用、表格退回纯文本（不单独成块、不按富文本显示）。
    static let plainTailBlocks = flags.contains("plainTailBlocks")
    /// 2026-10-18 第 50 条：代码区退回整块一个 SwiftUI `Text`（不用系统文字框）。
    static let codeInText = flags.contains("codeInText")
    /// 2026-10-18 第 50 条：表格退回系统网格（每加一行整张重量，80 行以上缩进能上下滑的小框）。
    static let gridTable = flags.contains("gridTable")
    /// 2026-10-19 第 50 条：表格量过的行不跨视图记（每个表格视图自己量；写完换成封存的表格那一下要重量）。
    static let noRowMemo = flags.contains("noRowMemo")
    /// 2026-10-21 第 50 条：表格进 App 改成 UIKit 画；swiftUITable 退回 SwiftUI 表格（改之前的样子）。
    /// uikitOneChunk 整张一块，uikitChunk8 / 12 / 32 一块几行（App 是 12）；uikitNoCap 让 SwiftUI 表格 400 行以上也整张展开
    /// （10-21 起 UIKit 表格本来就不进小框）。
    /// 10-19～10-21 比列宽规则用过的开关（tableNoMin、tableWrap、tableAdaptive、tableFold、tableMajority 等）对应的做法已删，
    /// 数据见 tests/实验.md 第 17～29 项。
    static let swiftUITable = flags.contains("swiftUITable")
    static let uikitOneChunk = flags.contains("uikitOneChunk")
    static let uikitChunkRows: Int? = uikitOneChunk ? 100_000
        : flags.contains("uikitChunk8") ? 8 : flags.contains("uikitChunk12") ? 12 : flags.contains("uikitChunk32") ? 32 : nil
    static let uikitNoCap = flags.contains("uikitNoCap")
    /// 2026-10-21 第 51 条：narrowChat 退回原来的聊天排法（左右各 12、头像在左边单占一列、正文右边留 24）。
    static let narrowChat = flags.contains("narrowChat")
    /// 2026-10-21 第 50 条：fullTailSplit 让没写完的尾巴退回每次从头认（改之前的样子）。
    static let fullTailSplit = flags.contains("fullTailSplit")
    // 2026-11-23 第 249 条：persistenceShadow 打开存库新做法的影子对拍（`PersistenceShadow`，在 `StreamingInteractionRegression.run` 开头打开）。
}
