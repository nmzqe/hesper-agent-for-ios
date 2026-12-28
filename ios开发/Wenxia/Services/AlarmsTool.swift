@preconcurrency import AlarmKit
import SwiftUI

/// AlarmKit 要一个"附带数据"类型；我们不带数据，名字等记在 `PhoneAlarmRecords`。
@available(iOS 26.0, *)
struct WenxiaAlarmMetadata: AlarmMetadata {}

/// 第 117 条：AI 定、改、删闹钟（manage_alarms，AlarmKit，iOS 26 起）。到点像系统闹钟一样响，静音、专注模式也响；
/// 只响一下、不带"稍后提醒"倒计时，所以不用另做锁屏小组件（官方：带倒计时的才要 Live Activity）。
/// App 只能管自己定的闹钟，"时钟"App 里的看不到；设置 → Agent 模式 → 闹钟 能看、能删（`AppAlarmsPage`）。
@available(iOS 26.0, *)
@MainActor
final class AlarmsTool {
    static let shared = AlarmsTool()

    var isAuthorized: Bool { AlarmManager.shared.authorizationState == .authorized }

    func execute(_ toolCall: ToolCall) async -> ToolResult {
        let args = PhoneToolArguments(toolCall)
        do {
            guard let action = args.action else { throw PhoneTools.Failure.badAction }
            try await ensureAccess()
            switch action {
            case .list:
                let alarms = try currentAlarms()
                return PhoneTools.success(toolCall, [
                    "action": "list",
                    "alarms": alarms.map(\.jsonObject),
                    "note": alarms.isEmpty ? "这个 App 现在没有定着的闹钟（“时钟”App 里的闹钟看不到）。" : "只列这个 App 定的闹钟；改、删时用这里的 id。"
                ])
            case .create:
                let alarm = try await schedule(PhoneAlarmPlan.resolve(args, existing: nil, now: Date()))
                return PhoneTools.success(toolCall, ["action": "create", "alarm": alarm.jsonObject])
            case .update:
                // 先定新的、成功了再删旧的：新的没定上，旧的还在。
                let existing = try find(args)
                let alarm = try await schedule(PhoneAlarmPlan.resolve(args, existing: existing, now: Date()))
                try? delete(id: existing.id)
                return PhoneTools.success(toolCall, [
                    "action": "update", "before": existing.jsonObject, "alarm": alarm.jsonObject,
                    "note": "闹钟的 id 变了，以后用 alarm.id。"
                ])
            case .delete:
                let existing = try find(args)
                try delete(id: existing.id)
                return PhoneTools.success(toolCall, ["action": "delete", "deleted": existing.jsonObject])
            }
        } catch let failure as PhoneTools.Failure {
            return PhoneTools.failure(toolCall, failure)
        } catch AlarmManager.AlarmError.maximumLimitReached {
            return PhoneTools.failure(toolCall, PhoneTools.Failure(
                code: "limit_reached", message: "闹钟数量已经到系统上限。", guidance: "告诉用户先删掉一些不用的闹钟（action=list 后 delete）。"))
        } catch {
            return PhoneTools.failure(toolCall, PhoneTools.Failure(
                code: "alarm_error", message: "闹钟没有定成功：\(error.localizedDescription)", guidance: "把原因告诉用户，不要反复重试同样的调用。"))
        }
    }

    /// 系统里还在的、这个 App 定的闹钟（时间和重复以系统为准，名字从本机记录拿）；响过一次的、删掉的记录顺手清掉。
    func currentAlarms() throws -> [PhoneAlarm] {
        let alarms = try AlarmManager.shared.alarms
        let records = PhoneAlarmRecords.all()
        PhoneAlarmRecords.retain(Set(alarms.map(\.id)))
        return alarms.map { alarm in
            var item = records[alarm.id] ?? PhoneAlarm(id: alarm.id, label: "闹钟", hour: 0, minute: 0, weekdays: [], fireDate: nil)
            if let schedule = alarm.schedule {
                switch schedule {
                case let .fixed(date):
                    let parts = PhoneToolTime.calendar.dateComponents([.hour, .minute], from: date)
                    item.hour = parts.hour ?? 0
                    item.minute = parts.minute ?? 0
                    item.weekdays = []
                    item.fireDate = date
                case let .relative(relative):
                    item.hour = relative.time.hour
                    item.minute = relative.time.minute
                    if case let .weekly(days) = relative.repeats {
                        item.weekdays = days.map(Self.index).sorted()
                    } else {
                        item.weekdays = []
                    }
                @unknown default:
                    break
                }
            }
            return item
        }
        .sorted { ($0.hour, $0.minute, $0.label) < ($1.hour, $1.minute, $1.label) }
    }

    func delete(id: UUID) throws {
        try AlarmManager.shared.cancel(id: id)
        PhoneAlarmRecords.remove(id)
    }

    /// 第一次用时系统弹框问；用户拒绝过就告诉模型怎么去设置里打开。
    private func ensureAccess() async throws {
        let manager = AlarmManager.shared
        var state = manager.authorizationState
        if state == .notDetermined {
            state = (try? await manager.requestAuthorization()) ?? .denied
        }
        guard state == .authorized else {
            throw PhoneTools.Failure(
                code: "permission_denied", message: "用户没有允许本 App 定闹钟。",
                guidance: "告诉用户：要用这个功能，请到 iOS“设置”里本 App 的页面打开闹钟权限。不要再重试。")
        }
    }

    private func find(_ args: PhoneToolArguments) throws -> PhoneAlarm {
        guard let id = args.uuid("id") else {
            throw PhoneTools.Failure.missing("id", "先用 action=list 拿到闹钟的 id。")
        }
        guard let alarm = try currentAlarms().first(where: { $0.id == id }) else {
            throw PhoneTools.Failure(code: "not_found", message: "没有找到这个闹钟（可能已经响过或删掉了）。", guidance: "重新用 action=list 查，用结果里的 id。")
        }
        return alarm
    }

    /// 不重复的按那个时刻响一次（`.fixed`）；按周重复的用 `.relative`（换时区也按当地时间响）。
    private func schedule(_ plan: PhoneAlarmPlan) async throws -> PhoneAlarm {
        let id = UUID()
        let schedule: Alarm.Schedule
        if plan.weekdays.isEmpty, let fireDate = plan.fireDate {
            schedule = .fixed(fireDate)
        } else {
            schedule = .relative(Alarm.Schedule.Relative(
                time: Alarm.Schedule.Relative.Time(hour: plan.hour, minute: plan.minute),
                repeats: .weekly(plan.weekdays.map(Self.weekday))))
        }
        let attributes = AlarmAttributes<WenxiaAlarmMetadata>(presentation: AlarmPresentation(alert: Self.alert(plan.label)), tintColor: .accentColor)
        let configuration = AlarmManager.AlarmConfiguration<WenxiaAlarmMetadata>(schedule: schedule, attributes: attributes)
        _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
        let alarm = PhoneAlarm(id: id, label: plan.label, hour: plan.hour, minute: plan.minute,
                               weekdays: plan.weekdays, fireDate: plan.weekdays.isEmpty ? plan.fireDate : nil)
        PhoneAlarmRecords.save(alarm)
        return alarm
    }

    /// 响铃时的标题；iOS 26.1 起"停止"按钮由系统画（带 stopButton 的写法 26.1 起不用了）。
    private static func alert(_ label: String) -> AlarmPresentation.Alert {
        let title = LocalizedStringResource(stringLiteral: label)
        if #available(iOS 26.1, *) {
            return AlarmPresentation.Alert(title: title)
        }
        return AlarmPresentation.Alert(title: title, stopButton: AlarmButton(text: "停止", textColor: .white, systemImageName: "stop.circle"))
    }

    private static func index(_ day: Locale.Weekday) -> Int {
        switch day {
        case .sunday: return 1
        case .monday: return 2
        case .tuesday: return 3
        case .wednesday: return 4
        case .thursday: return 5
        case .friday: return 6
        case .saturday: return 7
        @unknown default: return 1
        }
    }

    private static func weekday(_ index: Int) -> Locale.Weekday {
        [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday][min(max(index, 1), 7) - 1]
    }
}
