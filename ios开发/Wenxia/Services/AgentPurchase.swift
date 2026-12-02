import Foundation
import StoreKit
import os

/// 开发版 / 发布版开关（第 171 条，11-04 用户："默认两个都做付费墙 只是一个展示一个不展示"）：同一份代码，只差这一个值。
/// ios开发 里是 false；`scripts/make-release.py` 复制出 ios发布 时改成 true，别处不用改。
/// 发布版：Agent 模式要买（`AgentPurchase`）；不出"诊断开关"、不开性能探针（用户："也别探测也别保存"）；
/// 不出、不存"探测历史"（模型参数探测的记录）。
enum AppEdition {
    static let releaseBuild = false

    static var isRelease: Bool {
        #if DEBUG
        return regressionOverride.withLock { $0 } ?? releaseBuild
        #else
        return releaseBuild
        #endif
    }

    #if DEBUG
    /// 回归测试里临时切到另一种（nil = 按 `releaseBuild`）。
    static func setRegressionOverride(_ isRelease: Bool?) {
        regressionOverride.withLock { $0 = isRelease }
    }
    private static let regressionOverride = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    #endif
}

/// 第 171 条（11-04 用户："付费墙准备一下 我想的是 不强制弹窗 也不搞乱七八糟 然后可以恢复购买只要是一个账号 可以给家人共享
/// 但是我们不说出来"、"默认agent模式相关的都锁住 然后点击可以给一个弹窗 简单介绍一下 … 这个具体效果取决于模型"）：
/// Agent 模式一次买断（第 133 条定 6 元，价格按 App Store 当地价显示，不写死）。只在发布版里管用，开发版一直算解锁。
/// - 不弹窗：只有点 Agent 模式相关的地方（设置那一行、对话里的开关）才出说明（`AgentUnlockSheet`）。
/// - 打开 App 只在本机查一次买过没有（`Transaction.currentEntitlements`，不联网、不弹密码）；价格到说明页才去取。
/// - "恢复购买"按钮才叫 `AppStore.sync()`（可能要输 Apple ID 密码，只在用户点时调）。
/// - 退款、家人共享收回：`Transaction.updates` 会来，跟着重查、锁上。家人共享在 App Store Connect 里给商品打开，App 里不提。
/// 没解锁时 `ConversationSettings.advancedToolsEnabled` 一律当关（已经打开的对话也一样），读的地方不用各自判断。
@MainActor
final class AgentPurchase: ObservableObject {
    static let shared = AgentPurchase()
    /// App Store Connect 里建的商品 ID（非消耗型）。建商品时照这个填。
    static let productID = "hesper.agent.lifetime"

    /// 能用 Agent 模式：开发版一直能；发布版要买过（开发编译的回归测试能临时解锁，见 `debugUnlocked`）。模型层在任何线程读它，所以放在锁里。
    nonisolated static var unlocked: Bool {
        !AppEdition.isRelease || flags.withLock { $0.purchased || $0.debugUnlocked }
    }

    enum Phase: Equatable {
        case idle, loadingProduct, purchasing, restoring
    }

    @Published private(set) var isUnlocked: Bool
    @Published private(set) var product: Product?
    @Published private(set) var phase: Phase = .idle
    /// 取过商品但没取到（没联网，或 App Store Connect 里还没建这个商品）。
    @Published private(set) var productUnavailable = false
    /// 最近一次购买、恢复的结果，写在说明下面。
    @Published var message: String?

    private struct Flags: Sendable {
        var purchased: Bool
        var debugUnlocked: Bool
    }
    /// 上次查到的结果存一份：打开 App 那一瞬间（本机查完之前）就发的请求也按买过算。
    nonisolated private static let purchasedKey = "hesper.agentMode.purchased.v1"
    nonisolated private static let flags = OSAllocatedUnfairLock(
        initialState: Flags(purchased: UserDefaults.standard.bool(forKey: purchasedKey), debugUnlocked: false))
    private var updatesTask: Task<Void, Never>?

    private init() {
        isUnlocked = Self.unlocked
    }

    /// 打开 App 时调一次：听交易变化（含上次没处理完的），再在本机查一次买过没有。
    func start() {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                guard case .verified(let transaction) = result else { continue }
                await transaction.finish()
                await self?.refreshEntitlement()
            }
        }
        Task { await refreshEntitlement() }
    }

    /// 本机查（不联网、不弹密码）：这个 Apple ID 有没有没被收回的这件商品。
    func refreshEntitlement() async {
        var found = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == Self.productID,
               transaction.revocationDate == nil {
                found = true
            }
        }
        let purchased = found
        Self.flags.withLock { $0.purchased = purchased }
        UserDefaults.standard.set(purchased, forKey: Self.purchasedKey)
        isUnlocked = Self.unlocked
    }

    /// 说明页出来时取价格；取到过就不再取。
    func loadProduct() async {
        guard product == nil, phase == .idle else { return }
        phase = .loadingProduct
        defer { phase = .idle }
        product = try? await Product.products(for: [Self.productID]).first
        productUnavailable = product == nil
    }

    func buy() async {
        guard phase == .idle else { return }
        if product == nil { await loadProduct() }
        guard let product else {
            message = "暂时读不到商品，请稍后再试。"
            return
        }
        phase = .purchasing
        defer { phase = .idle }
        message = nil
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                await transaction.finish()
                await refreshEntitlement()
                if !isUnlocked { message = "已付款，正在等 App Store 确认。" }
            case .success(.unverified):
                message = "这笔购买没通过校验，没有解锁。"
            case .pending:
                message = "等待确认（比如需要家长同意），确认后会自动解锁。"
            case .userCancelled:
                break
            @unknown default:
                message = "购买没有完成。"
            }
        } catch {
            message = "购买没有完成，请稍后再试。"
        }
    }

    /// 用户点"恢复购买"：先和 App Store 同步（可能要输 Apple ID 密码），再在本机查。
    func restore() async {
        guard phase == .idle else { return }
        phase = .restoring
        defer { phase = .idle }
        message = nil
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return
        } catch {
            message = "没连上 App Store，请稍后再试。"
            return
        }
        await refreshEntitlement()
        message = isUnlocked ? "已恢复。" : "这个 Apple ID 没有买过\(AdvancedTools.displayName)。"
    }

    #if DEBUG
    /// 回归测试里临时当买过（只在内存里，不存盘）。第 173 条（11-04 用户："还有一个这个直接开启"）起界面上不再有
    /// "直接解锁 / 改回没买"按钮；Release 编译（上架、装手机的发布版）里没有这一项。
    var debugUnlocked: Bool {
        get { Self.flags.withLock { $0.debugUnlocked } }
        set {
            Self.flags.withLock { $0.debugUnlocked = newValue }
            isUnlocked = Self.unlocked
        }
    }

    /// 回归测试切了开发版 / 发布版以后，让界面跟着重算。
    func refreshForRegression() {
        isUnlocked = Self.unlocked
    }
    #endif
}
