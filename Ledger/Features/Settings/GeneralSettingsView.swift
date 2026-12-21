import SwiftUI
import LedgerCore

/// 通用设置：默认币种、报表时区、每周起始日与小组件偏好。
///
/// - 修改立即调用 `store.updateSettings`；失败时展示错误并保留用户的当前选择（不清空/不回滚输入）。
/// - 报表时区是会影响历史分日/报表区间的设置：选择后先二次确认，确认后才写入。
struct GeneralSettingsView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(NotificationCoordinator.self) private var notificationCoordinator

    @State private var draft = LedgerSettings()
    @State private var didLoad = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var successMessage: String?
    @State private var pendingTimeZoneID: String?
    @State private var showTimeZoneConfirmation = false

    var body: some View {
        Group {
            if didLoad {
                formContent
            } else {
                LedgerLoadingView(text: "正在读取设置…")
            }
        }
        .navigationTitle("通用设置")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !didLoad else { return }
            draft = store.settings
            didLoad = true
        }
        .alert(
            "修改报表时区？",
            isPresented: $showTimeZoneConfirmation,
            presenting: pendingTimeZoneID
        ) { id in
            Button("取消", role: .cancel) {
                pendingTimeZoneID = nil
            }
            Button("确认修改") {
                confirmTimeZoneChange(to: id)
            }
        } message: { id in
            Text("将报表时区修改为 \(LedgerDateText.timeZoneSummary(id))。\n\n历史交易的分日、周/月/年报表区间与统计结果可能随之改变；预算周期、周期规则与已有备份不会被改写，周期规则仍按其各自固定时区运行。")
        }
    }

    // MARK: - Form

    private var formContent: some View {
        Form {
            if errorMessage != nil || successMessage != nil {
                Section {
                    if let errorMessage {
                        LedgerErrorBanner(
                            message: errorMessage,
                            onRetry: { retrySave() },
                            onDismiss: { self.errorMessage = nil }
                        )
                        .accessibilityIdentifier("generalSettings.error")
                    }
                    if let successMessage {
                        SettingsNoticeBanner(message: successMessage, style: .success, onDismiss: { self.successMessage = nil })
                            .accessibilityIdentifier("generalSettings.success")
                    }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            currencySection
            timeZoneSection
            firstWeekdaySection
            widgetSection
            versionSection
        }
        .disabled(isSaving)
        .overlay(alignment: .top) {
            if isSaving {
                ProgressView()
                    .controlSize(.small)
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 6)
                    .accessibilityLabel("正在保存设置")
            }
        }
    }

    // MARK: - 默认币种

    private var currencySection: some View {
        Section {
            NavigationLink {
                LedgerCurrencyPicker(selection: currencyBinding)
            } label: {
                HStack {
                    Text("默认币种")
                    Spacer(minLength: 8)
                    Text(currencyDisplayName(draft.defaultCurrencyCode))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                .frame(minHeight: 36)
            }
            .accessibilityIdentifier("generalSettings.currency")
        } header: {
            Text("默认币种")
        } footer: {
            Text("默认币种用于新账户、预算等表单的初始选择，并作为小组件“跟随默认币种”时的币种。不同币种永不折算或合计；修改默认币种不会改变已有账户、交易或报表的币种。")
        }
    }

    private func currencyDisplayName(_ code: String) -> String {
        let upper = code.uppercased()
        if let currency = CurrencyCatalog.currency(for: upper) {
            return "\(currency.code) · \(currency.name)"
        }
        return upper
    }

    private var currencyBinding: Binding<String> {
        Binding(
            get: { draft.defaultCurrencyCode },
            set: { newValue in
                guard didLoad, newValue != draft.defaultCurrencyCode else { return }
                draft.defaultCurrencyCode = newValue
                requestSave(successMessage: "默认币种已更新为 \(currencyDisplayName(newValue))")
            }
        )
    }

    // MARK: - 报表时区

    private var timeZoneSection: some View {
        Section {
            NavigationLink {
                LedgerTimeZonePicker(selection: timeZonePickerBinding)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("报表时区")
                        Text(draft.reportingTimeZoneID)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 8)
                    Text(LedgerDateText.timeZoneSummary(draft.reportingTimeZoneID))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                .frame(minHeight: 40)
            }
            .accessibilityIdentifier("generalSettings.timeZone")
            .accessibilityLabel("报表时区，\(LedgerDateText.timeZoneSummary(draft.reportingTimeZoneID))，\(draft.reportingTimeZoneID)")
        } header: {
            Text("报表时区")
        } footer: {
            Text("账单分日、周/月/年报表、预算物化周期与统计都按此 Gregorian 日历时区计算。修改时区需要二次确认，并可能改变历史交易的分日与周/月归属；周期规则始终使用各自保存的固定时区，不会被改写。")
        }
    }

    private var timeZonePickerBinding: Binding<String> {
        Binding(
            get: { draft.reportingTimeZoneID },
            set: { newValue in
                guard didLoad, newValue != draft.reportingTimeZoneID else { return }
                pendingTimeZoneID = newValue
                showTimeZoneConfirmation = true
            }
        )
    }

    private func confirmTimeZoneChange(to id: String) {
        pendingTimeZoneID = nil
        guard id != draft.reportingTimeZoneID else { return }
        draft.reportingTimeZoneID = id
        requestSave(
            successMessage: "报表时区已更新为 \(LedgerDateText.timeZoneSummary(id))；历史分日与报表区间可能已变化。",
            resyncNotifications: true
        )
    }

    // MARK: - 每周起始日

    private var firstWeekdaySection: some View {
        Section {
            Picker("每周起始日", selection: weekdayBinding) {
                ForEach(1...7, id: \.self) { weekday in
                    Text(weekdayFullName(weekday)).tag(weekday)
                }
            }
            .accessibilityIdentifier("generalSettings.firstWeekday")
        } header: {
            Text("每周起始日")
        } footer: {
            Text("用于“本周”账单范围与按周聚合的报表。修改后跨周交易的周归属可能变化；日/月/年区间不受影响。")
        }
    }

    private func weekdayFullName(_ weekday: Int) -> String {
        switch weekday {
        case 1: return "周日"
        case 2: return "周一"
        case 3: return "周二"
        case 4: return "周三"
        case 5: return "周四"
        case 6: return "周五"
        case 7: return "周六"
        default: return LedgerDateText.weekdayName(weekday)
        }
    }

    private var weekdayBinding: Binding<Int> {
        Binding(
            get: { draft.firstWeekday },
            set: { newValue in
                guard didLoad, newValue != draft.firstWeekday else { return }
                draft.firstWeekday = newValue
                requestSave(successMessage: "每周起始日已更新为\(weekdayFullName(newValue))")
            }
        )
    }

    // MARK: - 小组件

    private var widgetSection: some View {
        Section {
            Toggle(isOn: widgetAmountsBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("小组件显示金额")
                    Text(draft.widgetShowsSensitiveAmounts ? "已允许：锁屏或金额隐藏时仍会遮盖" : "默认最小披露：只显示安全入口")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(isSaving)
            .accessibilityIdentifier("generalSettings.widgetAmounts")

            Picker("小组件币种", selection: widgetCurrencyBinding) {
                Text("跟随默认币种（\(draft.defaultCurrencyCode)）").tag(String?.none)
                ForEach(CurrencyCatalog.choices(defaultCode: draft.defaultCurrencyCode)) { currency in
                    Text("\(currency.code) · \(currency.name)").tag(Optional(currency.code))
                }
            }
            .accessibilityIdentifier("generalSettings.widgetCurrency")
        } header: {
            Text("桌面小组件")
        } footer: {
            Text("小组件默认不显示金额；开启后仍会遵守金额遮罩与应用锁定。小组件只展示所选币种的数据，不跨币种合计或折算。刷新时机由系统调度，不保证即时；此页修改后小组件不会立刻刷新。")
        }
    }

    private var widgetAmountsBinding: Binding<Bool> {
        Binding(
            get: { draft.widgetShowsSensitiveAmounts },
            set: { newValue in
                guard didLoad, newValue != draft.widgetShowsSensitiveAmounts else { return }
                draft.widgetShowsSensitiveAmounts = newValue
                requestSave(successMessage: newValue ? "已允许小组件显示金额；锁屏/金额隐藏时仍会自动遮盖。" : "小组件已恢复默认最小披露（不显示金额）。")
            }
        )
    }

    private var widgetCurrencyBinding: Binding<String?> {
        Binding(
            get: { draft.widgetCurrencyCode },
            set: { newValue in
                guard didLoad, newValue != draft.widgetCurrencyCode else { return }
                draft.widgetCurrencyCode = newValue
                if let newValue {
                    requestSave(successMessage: "小组件币种已更新为 \(newValue)")
                } else {
                    requestSave(successMessage: "小组件已改为跟随默认币种（\(draft.defaultCurrencyCode)）")
                }
            }
        )
    }

    // MARK: - 版本

    private var versionSection: some View {
        Section {
            HStack {
                Label("应用版本", systemImage: "number")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(SettingsInfo.appVersionText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("generalSettings.version")
        } header: {
            Text("应用信息")
        } footer: {
            Text("版本号读取自应用 Bundle；设置只保存在本机账本记录中（随账本同步，但绝不含密码或 Keychain 内容）。")
        }
    }

    // MARK: - Saving

    private func retrySave() {
        requestSave(successMessage: "设置已保存", resyncNotifications: true)
    }

    /// 串行化保存请求：若上一次保存仍在进行，等待结束后再以最新 draft 保存，避免丢失快速连续修改。
    private func requestSave(successMessage message: String, resyncNotifications: Bool = false) {
        Task { @MainActor in
            while isSaving {
                try? await Task.sleep(nanoseconds: 80_000_000)
            }
            await persist(successMessage: message, resyncNotifications: resyncNotifications)
        }
    }

    private func persist(successMessage message: String, resyncNotifications: Bool) async {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        let candidate = draft
        defer { isSaving = false }
        do {
            try await store.updateSettings(candidate)
            draft = store.settings
            successMessage = message
            if resyncNotifications {
                // 仅在通知已授权时按新时区重排；未授权/未请求时绝不因保存设置而弹权限对话框。
                switch notificationCoordinator.authorizationStatus {
                case .authorized, .provisional, .ephemeral:
                    _ = await notificationCoordinator.synchronize(store: store)
                default:
                    break
                }
            }
        } catch {
            // 保留 draft：用户当前选择仍显示在表单里，可修改后重试。
            errorMessage = error.localizedDescription
            successMessage = nil
        }
    }
}
