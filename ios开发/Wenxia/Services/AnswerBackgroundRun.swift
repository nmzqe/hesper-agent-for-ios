#if DEBUG
import CoreLocation
#endif
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import UserNotifications

/// 第 138 条：切到后台，回答接着写。
///
/// 10-31 先用 iOS 26 的"继续处理任务"（`BGContinuedProcessingTask`），用户嫌灵动岛上系统画的进度圈难看；11-01 改成设置里的定位保活。
/// 11-11（第 173 条）苹果第三次回信要求去掉后台定位（指南 2.5.4），用户定"先不做保活了 … 去掉保活和继续任务"：
/// 定位保活、继续处理任务（实验）都拿掉，Info.plist 不再登记后台定位和后台任务。现在：
/// - 切到后台只有系统给的 30 秒左右（`ChatStore.beginSendBackgroundTask`），到点停回答。11-11 加的 OpenAI 后台模式
///   （Responses 请求带 `background: true`、回来从断点接着收）11-12 去掉了：很多中转站不认（第 179 条）。
/// - 常亮（默认开）：回答在写、App 在前台时屏幕不自动锁，60 秒不碰盖一层黑屏，碰一下回来（`ScreenAwakeDimmer`）。
/// - 两个提醒（默认关）：每做完一步、整个回答写完。只在 App 不在前台时发系统通知（响铃模式响、静音模式震，跟系统设置走）。
///   回到前台把发过的通知清掉。
/// - 开发版把过程记进 Documents/background-answer-log.txt（最多 300 行），真机试完从手机读回来看。
/// - 第 180 条（11-12 用户："我的开发板的app要有定位保活 … 就是我手机上的版本要有这个定位的"）：**只在开发版**（Debug 配置）加回
///   11-01～11-11 那套定位保活——开着（默认开）、有定位权限时，回答在写、App 离开前台那一刻开最粗的定位（3 公里），系统就不在 30 秒后
///   挂起 App；回到前台或全部写完马上关；位置不用、不存、不发。代码都在 `#if DEBUG` 里，后台定位和权限说明只写在 Debug 用的
///   `Info-Dev.plist`，商店版（Release 配置，`Info.plist`）一行都不带。手动压缩不护（11-03 第 158 条那段没加回来）。
/// 被系统在后台停掉时回答下面那行红字（`ChatStore.updateAssistantInterrupted` 写的），气泡认这两句、后面加叹号（第 138 条，11-01）。
enum BackgroundStopNote {
    static let nothingWritten = "App 切到后台时，系统中断了本次请求。回到前台后可以点重试。"
    static let partlyWritten = "App 切到后台时，本次生成已中断；已保留已生成内容。"

    static func matches(_ text: String) -> Bool {
        text == nothingWritten || text == partlyWritten
    }
}

@MainActor
final class AnswerBackgroundRun: NSObject, ObservableObject {
    struct Preferences: Equatable {
        var stepSound = false
        var finishAlert = false
        var keepScreenAwake = true
    }

    static let shared = AnswerBackgroundRun()

    /// ChatStore 启动时接上，要用时现读设置。
    var preferences: @MainActor () -> Preferences = { Preferences() }
    /// App 在不在前台（回归测试换成假的）。
    var isAppActive: @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }

    /// 发过的提醒正文（回归测试用）。
    private(set) var postedReminders: [String] = []

    /// 正在写的对话。
    private var answering: Set<UUID> = []
    /// 30 秒到点被停的对话：到点那一刻已经提醒过，结束时不再说"写完了"。
    private var cutOff: Set<UUID> = []

    #if DEBUG
    /// 第 180 条：开发版定位保活的开关存在 UserDefaults（不进设置文件），默认开。
    static let locationKeepAliveKey = "dev.locationKeepAlive"
    /// 定位权限，设置页按它显示提示。
    @Published private(set) var locationAuthorization: CLAuthorizationStatus = .notDetermined
    /// 正开着定位。
    private(set) var isLocating = false
    fileprivate var locationManager: CLLocationManager?
    #endif

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                #if DEBUG
                AnswerBackgroundRun.shared.stopLocation("回到前台，关了定位")
                #endif
                UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            }
        }
        #if DEBUG
        // 第 180 条：只有"使用 App 期间"权限时，到了后台不能再新开定位，要在离开前台那一刻开。
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AnswerBackgroundRun.shared.startLocationIfNeeded() }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let run = AnswerBackgroundRun.shared
                let remaining = UIApplication.shared.backgroundTimeRemaining
                run.record("切到后台：\(run.answering.count) 个在写，定位\(run.isLocating ? "开着" : "没开")，后台剩余时间 "
                    + (remaining > 1e6 ? "不限" : String(format: "%.0f 秒", remaining)))
            }
        }
        #endif
    }

    /// 设置页改了常亮开关：当场生效。
    func preferencesChanged() {
        refreshScreenAwake()
    }

    /// 点发送那一刻调（还在前台）。
    func begin(sessionID: UUID) {
        answering.insert(sessionID)
        cutOff.remove(sessionID)
        refreshScreenAwake()
    }

    /// 第 180 条：开发版定位保活正护着这个对话，30 秒到点不停回答。商店版永远是 false。
    func covers(_ sessionID: UUID) -> Bool {
        #if DEBUG
        return isLocating && answering.contains(sessionID)
        #else
        return false
        #endif
    }

    /// 30 秒到点要停的对话：当场提醒（之后 App 马上被挂起，等回答真结束时已经回到前台了）。
    func markCutOff(_ sessionID: UUID, title: String) {
        guard answering.contains(sessionID), cutOff.insert(sessionID).inserted else { return }
        record("30 秒到点，回答停了")
        if preferences().finishAlert, !isAppActive() {
            post(id: "answer.finish.\(sessionID.uuidString)", title: title, body: "在后台被系统停了")
        }
    }

    /// 做完一个工具调用。
    func stepDone(sessionID: UUID, title: String) {
        guard answering.contains(sessionID), preferences().stepSound, !isAppActive() else { return }
        // 同一个名字：新的一条顶掉上一条，通知中心里不堆一串。
        post(id: "answer.step.\(sessionID.uuidString)", title: title, body: "做完一步")
    }

    /// 这个对话的回答结束（写完、出错、点停止都算）。
    func end(sessionID: UUID, title: String) {
        guard answering.remove(sessionID) != nil else { return }
        if cutOff.remove(sessionID) == nil, preferences().finishAlert, !isAppActive() {
            post(id: "answer.finish.\(sessionID.uuidString)", title: title, body: "写完了")
        }
        refreshScreenAwake()
        #if DEBUG
        if answering.isEmpty {
            stopLocation("都写完了，关了定位")
        }
        #endif
    }

    // MARK: - 常亮（第 173 条）

    private func refreshScreenAwake() {
        ScreenAwakeDimmer.shared.setAnswering(preferences().keepScreenAwake && !answering.isEmpty)
    }

    // MARK: - 提醒

    /// 打开提醒开关时调：没问过就弹通知权限框。返回能不能发。
    func requestNotificationPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default:
            return false
        }
    }

    /// 设置页用：通知权限被关了。
    func notificationsDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    private func post(id: String, title: String, body: String) {
        postedReminders.append(body)
        let content = UNMutableNotificationContent()
        content.title = title.isEmpty ? "回答" : title
        content.body = body
        content.sound = .default
        // 写完那一刻 App 随时会被挂起：要几秒后台时间，等系统收下这条通知再还。
        let hold = UIApplication.shared.beginBackgroundTask(withName: "Wenxia reminder")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { _ in
            guard hold != .invalid else { return }
            Task { @MainActor in UIApplication.shared.endBackgroundTask(hold) }
        }
        record("发提醒：\(body)")
    }

    // MARK: - 记录

    #if DEBUG
    private var logLines: [String] = []
    #endif

    /// 开发版：过程记进 Documents/background-answer-log.txt，最多 300 行（前后台、到点、提醒、开发版定位保活）。
    private func record(_ text: String) {
        #if DEBUG
        // 第 171 条：发布版不存诊断记录。
        guard !AppEdition.isRelease else { return }
        logLines.append("\(Date().formatted(date: .omitted, time: .standard)) \(text)")
        if logLines.count > 300 { logLines.removeFirst(logLines.count - 300) }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("background-answer-log.txt")
        try? logLines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        #endif
    }
}

#if DEBUG
// MARK: - 定位保活（第 180 条，只在开发版）

extension AnswerBackgroundRun: CLLocationManagerDelegate {
    var locationKeepAliveOn: Bool {
        UserDefaults.standard.object(forKey: Self.locationKeepAliveKey) as? Bool ?? true
    }

    /// 设置页打开开关时调：没问过就弹系统的定位权限框。
    func requestLocationPermission() {
        let manager = makeLocationManager()
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    /// 设置页出现时调：读一下现在的权限。
    func refreshLocationAuthorization() {
        locationAuthorization = makeLocationManager().authorizationStatus
    }

    private func makeLocationManager() -> CLLocationManager {
        if let locationManager { return locationManager }
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
        locationManager = manager
        return manager
    }

    fileprivate func startLocationIfNeeded() {
        guard !isLocating, !answering.isEmpty, locationKeepAliveOn, !AppEdition.isRelease else { return }
        let manager = makeLocationManager()
        let status = manager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            record("没开定位：没有定位权限")
            return
        }
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
        isLocating = true
        record("离开前台，开了定位（\(answering.count) 个在写）")
    }

    fileprivate func stopLocation(_ reason: String) {
        guard isLocating, let manager = locationManager else { return }
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        isLocating = false
        record(reason)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in AnswerBackgroundRun.shared.locationAuthorization = status }
    }

    /// 位置不用、不存。
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let code = (error as NSError).code
        Task { @MainActor in AnswerBackgroundRun.shared.record("定位出错：\(code)") }
    }
}
#endif

// MARK: - 常亮和黑屏（第 173 条）

/// 11-11 用户："常量也选上 默认开着"，选了"只在回答在写时不锁屏、一段时间不碰盖黑屏、碰一下回来"（像 Open Minis 的 Always On）。
/// App 在前台就一直在跑，不用任何后台权限。黑屏是盖在最上面的一个窗口（设置页、弹窗也盖住），点一下就收起；
/// 写完时还盖着就改成"写完了"，屏幕交还系统按自动锁定走。
@MainActor
final class ScreenAwakeDimmer {
    static let shared = ScreenAwakeDimmer()
    /// 多久不碰盖黑屏。
    static let idleSeconds: TimeInterval = 60

    private var answering = false
    private var lastTouch = Date()
    private var timer: Timer?
    private var window: UIWindow?
    private let model = DimOverlayModel()
    /// 键盘开着（在打字，按键不经过我们的窗口）就不盖黑屏。
    private var keyboardVisible = false

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ScreenAwakeDimmer.shared.keyboardVisible = true }
        }
        center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                ScreenAwakeDimmer.shared.keyboardVisible = false
                ScreenAwakeDimmer.shared.lastTouch = Date()
            }
        }
    }

    func setAnswering(_ on: Bool) {
        guard on != answering else { return }
        answering = on
        UIApplication.shared.isIdleTimerDisabled = on
        timer?.invalidate()
        timer = nil
        if on {
            lastTouch = Date()
            model.finished = false
            installTouchTracking()
            timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
                MainActor.assumeIsolated { ScreenAwakeDimmer.shared.tick() }
            }
        } else if window?.isHidden == false {
            model.finished = true
        }
    }

    /// 碰了屏幕（任何地方）：记时间，盖着黑屏就收起。
    func noteTouch() {
        lastTouch = Date()
        if window?.isHidden == false {
            window?.isHidden = true
            model.finished = false
        }
    }

    private func tick() {
        guard answering, !keyboardVisible, UIApplication.shared.applicationState == .active,
              Date().timeIntervalSince(lastTouch) >= Self.idleSeconds,
              window?.isHidden != false else { return }
        show()
    }

    private func show() {
        if window == nil {
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }) else { return }
            let overlay = UIWindow(windowScene: scene)
            overlay.windowLevel = .alert + 1
            overlay.backgroundColor = .black
            let host = DimOverlayHostingController(rootView: DimOverlayView(model: model))
            host.view.backgroundColor = .black
            overlay.rootViewController = host
            window = overlay
        }
        window?.isHidden = false
    }

    /// 每个窗口挂一个只记"碰了"的手势（马上放弃，不抢别的手势、不挡点击）。
    private func installTouchTracking() {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            // 只挂普通层级的窗口（App 自己的界面），不碰键盘、系统弹层的窗口。
            for window in scene.windows where window !== self.window && window.windowLevel == .normal
                && !(window.gestureRecognizers ?? []).contains(where: { $0 is TouchActivityRecognizer }) {
                window.addGestureRecognizer(TouchActivityRecognizer())
            }
        }
    }
}

@MainActor
private final class DimOverlayModel: ObservableObject {
    @Published var finished = false
}

private final class DimOverlayHostingController: UIHostingController<DimOverlayView> {
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
}

private struct DimOverlayView: View {
    @ObservedObject var model: DimOverlayModel

    var body: some View {
        VStack(spacing: 12) {
            if !model.finished {
                DotMatrixSpinner(color: Color(white: 0.35), dotSize: 4, gap: 2.4)
            }
            Text(model.finished ? "写完了，点一下回来" : "回答还在写，点一下回来")
                .font(.footnote)
                .foregroundStyle(Color(white: 0.35))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .contentShape(Rectangle())
        .onTapGesture { ScreenAwakeDimmer.shared.noteTouch() }
        .ignoresSafeArea()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

private final class TouchActivityRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        ScreenAwakeDimmer.shared.noteTouch()
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}
