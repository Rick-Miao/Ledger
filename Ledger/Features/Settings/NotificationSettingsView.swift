import SwiftUI
import UIKit
import UserNotifications
import LedgerCore

/// 通知提醒设置：周期账单、预算阈值、每日记账提醒与提醒时间。
///
/// - 权限按需申请（`NotificationCoordinator.requestAuthorizationIfNeeded()`），未授权不阻塞保存，也不影响核心记账。
/// - 保存通过 `store.updateSettings` 写入 `NotificationPreferences`，随后 `await coordinator.synchronize(store:)` 重新排程。
/// - 通知内容由 `NotificationCoordinator` 生成，默认最小披露（不含金额、商家、账户名、备注）；通知不是记账证明。
struct NotificationSettingsView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(NotificationCoordinator.self) private var notificationCoordinator

    @State private var didLoad = false
    @State private var recurringReminders = true
    @State private var budgetAlerts = true
    @State private var dailyReminderEnabled = false
    @State private var dailyTime = Date()
    @State private var isSaving = false
    @State private var isRefreshing = false
    @State private var errorMessage: String?
    @State private var successMessage: String?

    // MARK: - Time helpers

    private var reportingCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: store.settings.reportingTimeZoneID) ?? .current
        return calendar
    }

    private func timeDate(hour: Int, minute: Int) -> Date {
        var components = DateComponents()
        components.year = 2000
        components.month = 1
        components.day = 1
        components.hour = hour
        components.minute = minute
        return reportingCalendar.date(from: components) ?? Date()
    }

    private var dailyTimeComponents: (hour: Int, minute: Int) {
        let components = reportingCalendar.dateComponents([.hour, .minute], from: dailyTime)
        return (min(max(components.hour ?? 20, 0), 23), min(max(components.minute ?? 0, 0), 59))
    }

    private var anyReminderEnabled: Bool {
        recurringReminders || budgetAlerts || dailyReminderEnabled
    }

    private var isAuthorized: Bool {
        switch notificationCoordinator.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    private var isDenied: Bool {
        notificationCoordinator.authorizationStatus == .denied
    }

    private var authorizationTitle: String {
        switch notificationCoordinator.authorizationStatus {
        case .authorized: return "通知已授权"
        case .provisional: return "通知临时授权"
        case .ephemeral: return "通知临时授权"
        case .denied: return "系统通知已关闭"
        case .notDetermined: return "尚未请求通知权限"
        @unknown default: return "通知权限状态未知"
        }
    }

    private var authorizationDetail: String {
        switch notificationCoordinator.authorizationStatus {
        case .authorized:
            return "系统允许 Ledger 发送本地通知。实际送达时间受系统调度影响，不保证精确时刻。"
        case .provisional, .ephemeral:
            return "系统仅授予临时通知权限，送达方式受系统限制。"
        case .denied:
            return "系统通知权限已关闭，提醒不会送达；记账、预算、周期等核心功能完全不受影响。如需要提醒，可前往系统设置开启。"
        case .notDetermined:
            return "尚未请求通知权限。开启任一提醒并保存时会按需请求；拒绝也不会阻塞记账或保存设置。"
        @unknown default:
            return "无法确定通知权限状态，请稍后刷新。"
        }
    }

    private var authorizationTint: Color {
        if isAuthorized { return .green }
        if isDenied { return .red }
        return .secondary
    }

    private var authorizationSymbol: String {
        if isAuthorized { return "bell.badge.fill" }
        if isDenied { return "bell.slash.fill" }
        return "bell"
    }

    // MARK: - Body

    var body: some View {
        Group {
            if didLoad {
                formContent
            } else {
                LedgerLoadingView(text: "正在读取提醒设置…")
            }
        }
        .navigationTitle("通知提醒")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await notificationCoordinator.refreshAuthorizationStatus()
            loadIfNeeded()
        }
    }

    private var formContent: some View {
        Form {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("notificationSettings.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }
            if let successMessage {
                Section {
                    SettingsNoticeBanner(message: successMessage, style: .success, onDismiss: { self.successMessage = nil })
                        .accessibilityIdentifier("notificationSettings.success")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            permissionSection
            remindersSection
            syncSection
            disclosureSection
        }
        .disabled(isSaving)
    }

    // MARK: - Permission

    private var permissionSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: authorizationSymbol)
                    .font(.title3)
                    .foregroundStyle(authorizationTint)
                    .frame(width: 30)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(authorizationTitle)
                        .font(.body.weight(.semibold))
                    Text(authorizationDetail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("系统通知权限：\(authorizationTitle)。\(authorizationDetail)")
            .accessibilityIdentifier("notificationSettings.authorizationStatus")

            Button {
                refreshAuthorization()
            } label: {
                HStack(spacing: 8) {
                    Label("刷新系统权限状态", systemImage: "arrow.clockwise")
                    Spacer(minLength: 8)
                    if isRefreshing { ProgressView() }
                }
            }
            .disabled(isRefreshing)
            .accessibilityIdentifier("notificationSettings.refreshAuthorization")

            if isDenied {
                Button {
                    openSystemSettings()
                } label: {
                    Label("前往系统设置开启通知", systemImage: "gearshape.fill")
                }
                .accessibilityIdentifier("notificationSettings.openSettings")
            }
        } header: {
            Text("系统通知权限")
        } footer: {
            Text("权限只在需要时申请；未授权时仍可正常记账、查看预算与周期待处理事项。通知权限由系统控制，App 不会也无法绕过。")
        }
    }

    // MARK: - Reminders

    private var remindersSection: some View {
        Section {
            Toggle(isOn: recurringReminderBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("周期账单提醒")
                    Text("到期未处理时提醒一次；仅提醒，仍需打开 App 确认后才入账")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("notificationSettings.recurringReminders")

            Toggle(isOn: budgetAlertBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("预算提醒")
                    Text("预算周期触达阈值时提醒一次；应用内预算进度始终可见")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("notificationSettings.budgetAlerts")

            Toggle(isOn: dailyReminderBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("每日记账提醒")
                    Text("按报表时区每天提醒一次；关闭后移除已排程的每日提醒")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("notificationSettings.dailyReminder")

            if dailyReminderEnabled {
                DatePicker(
                    "提醒时间",
                    selection: $dailyTime,
                    displayedComponents: .hourAndMinute
                )
                .accessibilityLabel("每日提醒时间，\(SettingsFormatters.time(hour: dailyTimeComponents.hour, minute: dailyTimeComponents.minute))")
                .accessibilityIdentifier("notificationSettings.dailyTime")
            }
        } header: {
            Text("提醒类别")
        } footer: {
            Text("更改开关或时间后需点击下方“保存提醒设置”才会写入并重新排程；未保存的修改不会生效。每日提醒时间按当前报表时区（\(reportingTimeZoneIDText)）解释。")
        }
    }

    private var reportingTimeZoneIDText: String {
        let id = store.settings.reportingTimeZoneID
        return LedgerDateText.timeZoneSummary(id)
    }

    // MARK: - Sync

    private var syncSection: some View {
        Section {
            Button {
                save()
            } label: {
                HStack(spacing: 8) {
                    Label("保存提醒设置", systemImage: "checkmark.circle.fill")
                        .font(.body.weight(.semibold))
                    Spacer(minLength: 8)
                    if isSaving {
                        ProgressView()
                    } else if !isAuthorized && anyReminderEnabled {
                        Text("需通知权限")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(isSaving || !didLoad)
            .accessibilityIdentifier("notificationSettings.save")

            Button {
                syncNow()
            } label: {
                HStack(spacing: 8) {
                    Label("立即同步提醒排程", systemImage: "arrow.triangle.2.circlepath")
                    Spacer(minLength: 8)
                    if isRefreshing { ProgressView() }
                }
            }
            .disabled(isSaving || isRefreshing)
            .accessibilityIdentifier("notificationSettings.syncNow")

            if let summary = notificationCoordinator.lastSynchronization {
                VStack(alignment: .leading, spacing: 4) {
                    Text("最近一次同步结果")
                        .font(.subheadline.weight(.semibold))
                    Text(syncSummaryText(summary))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let lastError = notificationCoordinator.lastError, !lastError.isEmpty {
                        Text(lastError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("notificationSettings.lastSyncSummary")
            }
            if let lastError = notificationCoordinator.lastError, !lastError.isEmpty, notificationCoordinator.lastSynchronization == nil {
                Text(lastError)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("保存与同步")
        } footer: {
            Text("保存会写入账本设置并调用通知协调器重新排程；已排程的重复提醒不会重复发送，关闭类别会移除对应待发通知。排程失败不会影响账务数据，可稍后重试。")
        }
    }

    // MARK: - Disclosure

    private var disclosureSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                disclosureRow(
                    icon: "eye.slash.fill",
                    title: "默认最小披露",
                    text: "通知内容只包含“有待处理账单”“预算提醒”“今日记账提醒”等通用文字，不显示金额、商家、账户名或备注。"
                )
                disclosureRow(
                    icon: "clock.badge.exclamationmark",
                    title: "不保证精确时刻",
                    text: "本地通知由系统调度；低电量、专注模式、后台限制或设备关机都可能延迟或跳过提醒。后台刷新时机由系统决定。"
                )
                disclosureRow(
                    icon: "checkmark.seal.fill",
                    title: "通知不是记账证明",
                    text: "周期账单到期后可能仅创建待处理提醒；是否已入账以账单列表与账本事实为准，不会因为收到通知就自动生成交易。"
                )
            }
            .padding(.vertical, 4)
        } header: {
            Text("需要了解的边界")
        }
    }

    private func disclosureRow(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Bindings

    private var recurringReminderBinding: Binding<Bool> {
        Binding(
            get: { recurringReminders },
            set: { newValue in
                recurringReminders = newValue
                if newValue { requestPermissionIfNeeded() }
            }
        )
    }

    private var budgetAlertBinding: Binding<Bool> {
        Binding(
            get: { budgetAlerts },
            set: { newValue in
                budgetAlerts = newValue
                if newValue { requestPermissionIfNeeded() }
            }
        )
    }

    private var dailyReminderBinding: Binding<Bool> {
        Binding(
            get: { dailyReminderEnabled },
            set: { newValue in
                dailyReminderEnabled = newValue
                if newValue { requestPermissionIfNeeded() }
            }
        )
    }

    // MARK: - Load / Actions

    private func loadIfNeeded() {
        guard !didLoad else { return }
        let preferences = store.settings.notificationPreferences
        recurringReminders = preferences.recurringReminders
        budgetAlerts = preferences.budgetAlerts
        dailyReminderEnabled = preferences.dailyReminderEnabled
        dailyTime = timeDate(hour: preferences.dailyReminderHour, minute: preferences.dailyReminderMinute)
        didLoad = true
    }

    private func refreshAuthorization() {
        guard !isRefreshing else { return }
        isRefreshing = true
        errorMessage = nil
        Task { @MainActor in
            defer { isRefreshing = false }
            await notificationCoordinator.refreshAuthorizationStatus()
        }
    }

    /// 用户开启某个提醒时按需请求权限；已拒绝时不再弹窗，也不阻塞操作。
    private func requestPermissionIfNeeded() {
        Task { @MainActor in
            _ = await notificationCoordinator.requestAuthorizationIfNeeded()
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    private func save() {
        guard !isSaving else { return }
        errorMessage = nil
        successMessage = nil
        let components = dailyTimeComponents
        var candidate = store.settings
        candidate.notificationPreferences = NotificationPreferences(
            recurringReminders: recurringReminders,
            budgetAlerts: budgetAlerts,
            dailyReminderEnabled: dailyReminderEnabled,
            dailyReminderHour: components.hour,
            dailyReminderMinute: components.minute
        )
        let wantsAny = anyReminderEnabled
        isSaving = true
        Task { @MainActor in
            defer { isSaving = false }
            do {
                if wantsAny {
                    // 按需请求；拒绝/不可用都不阻塞保存与核心功能。
                    _ = await notificationCoordinator.requestAuthorizationIfNeeded()
                }
                try await store.updateSettings(candidate)
                let saved = store.settings.notificationPreferences
                recurringReminders = saved.recurringReminders
                budgetAlerts = saved.budgetAlerts
                dailyReminderEnabled = saved.dailyReminderEnabled
                dailyTime = timeDate(hour: saved.dailyReminderHour, minute: saved.dailyReminderMinute)

                let summary = await notificationCoordinator.synchronize(store: store)
                successMessage = successMessageFor(summary: summary, wantsAny: wantsAny)
            } catch {
                // 保留开关与时间输入，用户可修正后重试。
                errorMessage = error.localizedDescription
            }
        }
    }

    private func syncNow() {
        guard !isSaving, !isRefreshing else { return }
        errorMessage = nil
        successMessage = nil
        isRefreshing = true
        Task { @MainActor in
            defer { isRefreshing = false }
            await notificationCoordinator.refreshAuthorizationStatus()
            let summary = await notificationCoordinator.synchronize(store: store)
            if notificationCoordinator.lastError != nil {
                errorMessage = notificationCoordinator.lastError
            } else {
                successMessage = successMessageFor(summary: summary, wantsAny: anyReminderEnabled)
            }
        }
    }

    private func successMessageFor(summary: NotificationSyncSummary, wantsAny: Bool) -> String {
        if !wantsAny {
            return "提醒已全部关闭；已同步并移除本应用排程的周期、预算与每日提醒。"
        }
        if !isAuthorized {
            return "提醒设置已保存。系统通知未授权，提醒不会送达；开启后将按需重新申请，核心记账不受影响。"
        }
        var parts: [String] = ["提醒设置已保存并完成同步"]
        parts.append("本次排程 \(summary.scheduled) 条")
        if summary.alreadyHandled > 0 { parts.append("已处理 \(summary.alreadyHandled) 条") }
        if summary.denied > 0 { parts.append("未授权 \(summary.denied) 条") }
        if !summary.errors.isEmpty { parts.append("失败 \(summary.errors.count) 条") }
        return parts.joined(separator: "，")
    }

    private func syncSummaryText(_ summary: NotificationSyncSummary) -> String {
        var parts: [String] = []
        parts.append("已排程 \(summary.scheduled) 条")
        parts.append("已处理 \(summary.alreadyHandled) 条")
        parts.append("未授权 \(summary.denied) 条")
        parts.append("失败 \(summary.errors.count) 条")
        var text = parts.joined(separator: " · ")
        if !summary.errors.isEmpty {
            text += "\n" + summary.errors.joined(separator: "\n")
        }
        return text
    }
}
