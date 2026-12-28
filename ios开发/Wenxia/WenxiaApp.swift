import SwiftUI

@main
struct WenxiaApp: App {
    // 第 115 条：第一次打开先看协议，同意了才建主界面（主界面建起来才会有请求）。之后在设置里撤回，由 ContentView 盖一层同意页。
    @State private var contentMounted = PrivacyConsent.isGranted

    init() {
        // 第 171 条：在本机查一次买过 Agent 模式没有（不联网、不弹密码）；发布版不开性能探针（诊断开关页也不出）。
        AgentPurchase.shared.start()
        #if DEBUG
        if AppEdition.isRelease { DevelopmentDiagnostics.disableAll() }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            if contentMounted {
                ContentView()
            } else {
                PrivacyConsentView {
                    PrivacyConsent.grant()
                    contentMounted = true
                }
            }
        }
    }
}
