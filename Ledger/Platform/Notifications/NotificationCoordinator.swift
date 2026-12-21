import Foundation
import Observation
import UserNotifications
import LedgerCore

struct NotificationSyncSummary: Equatable, Sendable {
    var scheduled = 0
    var denied = 0
    var alreadyHandled = 0
    var errors: [String] = []
}

/// 本地通知协调器：按需申请权限；未授权时只记录应用内可观察状态，不阻断记账。
/// 通知内容默认最小披露：不包含金额、商家、备注或账户名。
@MainActor
@Observable
final class NotificationCoordinator {
    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private(set) var lastSynchronization: NotificationSyncSummary?
    private(set) var lastError: String?

    @ObservationIgnored private let center = UNUserNotificationCenter.current()
    @ObservationIgnored private let isUITesting: Bool
    @ObservationIgnored private let dailyIdentifier = "ledger.daily.reminder"
    @ObservationIgnored private let managedPrefixes = ["recurring.due|", "budgetThreshold|"]

    init(isUITesting: Bool = ProcessInfo.processInfo.arguments.contains("--ui-testing")) {
        self.isUITesting = isUITesting
    }

    func refreshAuthorizationStatus() async {
        guard !isUITesting else {
            authorizationStatus = .notDetermined
            return
        }
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    /// 在用户启用提醒或即将产生提醒时调用；已拒绝时不重复弹窗。
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        guard !isUITesting else { return false }
        await refreshAuthorizationStatus()
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                await refreshAuthorizationStatus()
                return granted
            } catch {
                lastError = "无法请求通知权限：\(error.localizedDescription)"
                return false
            }
        @unknown default:
            return false
        }
    }

    private var isAuthorized: Bool {
        authorizationStatus == .authorized || authorizationStatus == .provisional || authorizationStatus == .ephemeral
    }

    /// 前台/数据变化后的幂等同步：
    /// - 待确认周期实例仅提醒一次（dedupKey = recurring.due|occurrenceKey）
    /// - 当前预算周期触达阈值仅提醒一次（dedupKey 由 BudgetEngine 给出）
    /// - 每日记账提醒按设置重排；关闭后移除
    @discardableResult
    func synchronize(store: LedgerStore) async -> NotificationSyncSummary {
        var summary = NotificationSyncSummary()
        if isUITesting { return summary }
        await refreshAuthorizationStatus()

        let preferences = store.settings.notificationPreferences
        let pendingOccurrences = preferences.recurringReminders ? store.pendingRecurringOccurrences : []
        let now = store.now()
        let budgetThresholds: [(view: BudgetPeriodView, thresholdBasisPoints: Int, dedupKey: String)]
        if preferences.budgetAlerts, let all = try? store.reachedBudgetThresholds() {
            budgetThresholds = all.filter { item in
                item.view.period.startAt <= now && now < item.view.period.endAt && item.view.plan.active
            }
        } else {
            budgetThresholds = []
        }
        let needsPermission = !pendingOccurrences.isEmpty || !budgetThresholds.isEmpty || preferences.dailyReminderEnabled
        if needsPermission {
            if authorizationStatus == .notDetermined {
                _ = await requestAuthorizationIfNeeded()
            }
        }

        let pendingIdentifiers = Set(await center.pendingNotificationRequests().map(\.identifier))
        func existing(_ key: String) -> NotificationRecord? {
            store.notificationRecord(forDedupKey: key)
        }

        // 关闭类别时移除之前由本 App 排程的待发通知。
        if !preferences.recurringReminders {
            let toRemove = pendingIdentifiers.filter { $0.hasPrefix("recurring.due|") }
            if !toRemove.isEmpty { center.removePendingNotificationRequests(withIdentifiers: Array(toRemove)) }
        }
        if !preferences.budgetAlerts {
            let toRemove = pendingIdentifiers.filter { $0.hasPrefix("budgetThreshold|") }
            if !toRemove.isEmpty { center.removePendingNotificationRequests(withIdentifiers: Array(toRemove)) }
        }

        // 1) 周期待确认
        for occurrence in pendingOccurrences {
            let key = RecurringEngine.notificationDedupKey(forOccurrenceKey: occurrence.occurrenceKey)
            let prior = existing(key)
            if prior?.status == .scheduled || prior?.status == .failed {
                summary.alreadyHandled += 1
                continue
            }
            if prior?.status == .denied && !isAuthorized {
                summary.denied += 1
                continue
            }
            guard isAuthorized else {
                _ = try? await store.recordNotificationRequest(dedupKey: key, kind: .recurringDue, associatedID: occurrence.ruleID, status: .denied, detail: "通知权限未授权，仅显示应用内待处理")
                summary.denied += 1
                continue
            }
            let request = UNNotificationRequest(
                identifier: key,
                content: notificationContent(title: "有待处理账单", body: "打开 Ledger 查看并确认周期账单"),
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
            )
            do {
                try await center.add(request)
                _ = try? await store.recordNotificationRequest(dedupKey: key, kind: .recurringDue, associatedID: occurrence.ruleID, status: .scheduled, detail: "本地通知已排程（仅提醒，不代替记账）")
                summary.scheduled += 1
            } catch {
                lastError = "周期通知排程失败：\(error.localizedDescription)"
                summary.errors.append(lastError ?? "")
                _ = try? await store.recordNotificationRequest(dedupKey: key, kind: .recurringDue, associatedID: occurrence.ruleID, status: .failed, detail: error.localizedDescription)
            }
        }

        // 2) 预算阈值（仅当前活动周期；内容不含金额）
        for item in budgetThresholds {
            let key = item.dedupKey
            let prior = existing(key)
            if prior?.status == .scheduled || prior?.status == .failed {
                summary.alreadyHandled += 1
                continue
            }
            if prior?.status == .denied && !isAuthorized {
                summary.denied += 1
                continue
            }
            guard isAuthorized else {
                _ = try? await store.recordNotificationRequest(dedupKey: key, kind: .budgetThreshold, associatedID: item.view.plan.id, status: .denied, detail: "通知权限未授权，预算状态仍显示在应用内")
                summary.denied += 1
                continue
            }
            let request = UNNotificationRequest(
                identifier: key,
                content: notificationContent(title: "预算提醒", body: "打开 Ledger 查看预算进度"),
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
            )
            do {
                try await center.add(request)
                _ = try? await store.recordNotificationRequest(dedupKey: key, kind: .budgetThreshold, associatedID: item.view.plan.id, status: .scheduled, detail: "阈值 \(item.thresholdBasisPoints) bp；仅一次提醒")
                summary.scheduled += 1
            } catch {
                lastError = "预算通知排程失败：\(error.localizedDescription)"
                summary.errors.append(lastError ?? "")
                _ = try? await store.recordNotificationRequest(dedupKey: key, kind: .budgetThreshold, associatedID: item.view.plan.id, status: .failed, detail: error.localizedDescription)
            }
        }

        // 3) 每日记账提醒（重复日历触发器；时区变化会重排）
        if preferences.dailyReminderEnabled {
            let key = "dailyReminder|\(preferences.dailyReminderHour):\(preferences.dailyReminderMinute)|\(store.settings.reportingTimeZoneID)"
            let prior = existing(key)
            if !(prior?.status == .scheduled && pendingIdentifiers.contains(dailyIdentifier)) {
                if isAuthorized {
                    var components = DateComponents()
                    components.hour = preferences.dailyReminderHour
                    components.minute = preferences.dailyReminderMinute
                    components.timeZone = TimeZone(identifier: store.settings.reportingTimeZoneID) ?? .current
                    let request = UNNotificationRequest(
                        identifier: dailyIdentifier,
                        content: notificationContent(title: "今日记账提醒", body: "打开 Ledger 记录今天的收支"),
                        trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
                    )
                    center.removePendingNotificationRequests(withIdentifiers: [dailyIdentifier])
                    do {
                        try await center.add(request)
                        if prior?.status != .scheduled || prior?.dedupKey != key {
                            _ = try? await store.recordNotificationRequest(dedupKey: key, kind: .dailyReminder, associatedID: nil, status: .scheduled, detail: "每日 \(preferences.dailyReminderHour):\(String(format: "%02d", preferences.dailyReminderMinute))，时区 \(store.settings.reportingTimeZoneID)")
                        }
                        summary.scheduled += 1
                    } catch {
                        lastError = "每日提醒排程失败：\(error.localizedDescription)"
                        summary.errors.append(lastError ?? "")
                    }
                } else if prior?.status != .denied {
                    _ = try? await store.recordNotificationRequest(dedupKey: key, kind: .dailyReminder, associatedID: nil, status: .denied, detail: "通知权限未授权，每日提醒未排程")
                    summary.denied += 1
                }
            } else {
                summary.alreadyHandled += 1
            }
        } else if pendingIdentifiers.contains(dailyIdentifier) {
            center.removePendingNotificationRequests(withIdentifiers: [dailyIdentifier])
        }

        lastSynchronization = summary
        return summary
    }

    private func notificationContent(title: String, body: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // 明确不包含金额、商家、备注、账户名；默认通知只写“有待处理账单”类安全提示。
        return content
    }

    /// 清除本 App 管理的一切待发/已送达通知（删除全部数据或关闭提醒时调用）。
    func clearAll() async {
        guard !isUITesting else { return }
        let pending = await center.pendingNotificationRequests()
        let ours = pending.map(\.identifier).filter { id in
            id == dailyIdentifier || id.hasPrefix("recurring.due|") || id.hasPrefix("budgetThreshold|")
        }
        if !ours.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ours) }
        center.removeAllDeliveredNotifications()
    }
}
