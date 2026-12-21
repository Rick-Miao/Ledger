import SwiftUI
import UIKit
import LedgerCore

/// 首次启动向导（由根视图在 `!settings.onboardingCompleted` 时展示；无强制登录）。
///
/// 步骤：欢迎与本地优先/iCloud 说明 → 默认币种、报表时区、每周起始日 → 首个账户（可明确跳过）
/// → 可选应用锁（6 位以上密码 + 二次确认，调用 `AppServices.enableAppLockForOnboarding(password:)`）。
/// 最终调用 `LedgerStore.completeOnboarding(_:)`；任何错误都在当前页横幅展示并保留全部已填输入。
struct OnboardingView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var step: OnboardingStep = .welcome
    @State private var didLoadDefaults = false
    @State private var currencyCode = CurrencyCatalog.defaultCode
    @State private var timeZoneID = TimeZone.current.identifier
    @State private var firstWeekday = 2

    @State private var wantsAccount = true
    @State private var accountName = ""
    @State private var accountTypeID: UUID?
    @State private var initialBalanceText = ""
    @State private var openingDate = Date()
    @State private var accountIcon = LedgerPalette.defaultAccountIcon
    @State private var accountColorHex = LedgerPalette.defaultAccountColorHex

    @State private var enableAppLock = false
    @State private var password = ""
    @State private var confirmPassword = ""

    @State private var errorMessage: String?
    @State private var isSubmitting = false

    // MARK: - Derived state

    private var selectedCalendar: ReportingCalendar {
        (try? ReportingCalendar(timeZoneID: timeZoneID, firstWeekday: firstWeekday)) ?? store.calendar
    }

    private var accountTypeOptions: [AccountType] {
        store.accountTypes
            .filter { !$0.archived }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    private var initialPreviewMinor: Int64? {
        let trimmed = initialBalanceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        return try? MoneyParser.parse(trimmed, currencyCode: currencyCode, allowNegative: true, allowZero: true)
    }

    private var isNegativeInput: Bool {
        initialBalanceText.trimmingCharacters(in: .whitespaces).hasPrefix("-")
    }

    private var summaryAccountText: String {
        guard wantsAccount else { return "先跳过（进入空账本）" }
        let trimmed = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "尚未填写名称" }
        return "\(trimmed)（\(currencyCode)）"
    }

    private var nextButtonTitle: String {
        switch step {
        case .welcome: return "开始设置"
        case .preferences: return "设置首个账户"
        case .firstAccount: return "设置应用锁"
        case .appLock: return "完成设置"
        }
    }

    // MARK: - Body

    var body: some View {
        Group {
            if store.isReady && store.settings.onboardingCompleted {
                completedView
            } else if !store.isReady {
                loadingOrFailureView
            } else {
                wizard
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .task {
            if !store.isReady && !store.isLoading {
                await store.load()
            }
            if store.isReady {
                loadDefaultsIfNeeded()
            }
        }
        .onChange(of: store.isReady) { _, ready in
            if ready { loadDefaultsIfNeeded() }
        }
    }

    // MARK: - Completed / loading

    private var completedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("设置完成")
                .font(.title2.bold())
            Text("默认币种、报表时区与首个账户已保存，正在进入 Ledger。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("进入账本") { dismiss() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("onboarding.finish")
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var loadingOrFailureView: some View {
        if let loadError = store.loadError {
            VStack(alignment: .leading, spacing: 12) {
                LedgerErrorBanner(
                    message: loadError,
                    onRetry: { Task { await store.refresh() } },
                    onDismiss: { store.clearLoadError() }
                )
                Text("需要先加载本地账本才能继续首次设置；加载失败不会展示或写入任何账户与金额。若问题持续，请重新打开应用。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            }
            .padding(16)
        } else if store.isLoading {
            LedgerLoadingView(text: "正在准备本地账本…")
        } else {
            VStack(spacing: 12) {
                LedgerLoadingView(text: "正在准备本地账本…")
                Button("重新加载") {
                    Task { await store.load() }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("onboarding.retry")
            }
        }
    }

    // MARK: - Wizard

    private var wizard: some View {
        NavigationStack {
            VStack(spacing: 0) {
                progressHeader
                Form {
                    formSections
                }
                .scrollDismissesKeyboard(.interactively)
                bottomBar
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("初始设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if step != .welcome {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            goBack()
                        } label: {
                            Label("上一步", systemImage: "chevron.left")
                        }
                        .disabled(isSubmitting)
                        .accessibilityIdentifier("onboarding.previous")
                    }
                }
            }
        }
    }

    private var progressHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("第 \(step.rawValue + 1) 步，共 \(OnboardingStep.allCases.count) 步")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(step.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: Double(step.rawValue + 1), total: Double(OnboardingStep.allCases.count))
                .tint(.accentColor)
                .accessibilityLabel("设置进度")
                .accessibilityValue("第 \(step.rawValue + 1) 步，共 \(OnboardingStep.allCases.count) 步")
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var formSections: some View {
        if let errorMessage {
            Section {
                LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                    .accessibilityIdentifier("onboarding.error")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
        }

        switch step {
        case .welcome:
            welcomeSections
        case .preferences:
            preferencesSections
        case .firstAccount:
            firstAccountSections
        case .appLock:
            appLockSections
        }
    }

    // MARK: - Step 1: Welcome

    @ViewBuilder
    private var welcomeSections: some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: "wallet.pass.fill")
                    .font(.system(size: 52, weight: .regular))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("欢迎使用 Ledger")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text("一款本地优先、多币种独立统计的个人记账应用。无需注册或登录。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding.welcome")
        }

        Section {
            welcomeFeature(
                systemImage: "iphone.and.arrow.forward",
                title: "本地优先，离线可用",
                detail: "账本优先保存在本机；没有网络也能记账、查询和统计。"
            )
            welcomeFeature(
                systemImage: "icloud.fill",
                title: "iCloud 用于跨设备同步",
                detail: "iCloud 是可选同步方式，不是使用前提；不同步也能完整使用本地账本。"
            )
            welcomeFeature(
                systemImage: "chart.bar.doc.horizontal",
                title: "多币种独立统计",
                detail: "各币种分别展示资产、负债与收支，不做汇率换算，也绝不把不同币种相加。"
            )
            welcomeFeature(
                systemImage: "lock.shield.fill",
                title: "隐私由你掌控",
                detail: "可随时隐藏全部金额，也可在下一步选择是否启用应用锁；不要求银行或第三方账号。"
            )
        }
    }

    private func welcomeFeature(systemImage: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Step 2: Preferences

    @ViewBuilder
    private var preferencesSections: some View {
        Section {
            NavigationLink {
                LedgerCurrencyPicker(selection: $currencyCode)
            } label: {
                HStack(spacing: 8) {
                    Text("默认币种")
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(CurrencyCatalog.displayCurrency(for: currencyCode).name)
                            .foregroundStyle(.secondary)
                        Text("\(currencyCode) · \(CurrencyCatalog.displayCurrency(for: currencyCode).minorUnit) 位小数")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityIdentifier("onboarding.currency")
        } header: {
            Text("默认币种")
        } footer: {
            Text("新建账户与记账默认使用该币种；支持 CNY、AUD、USD、JPY、KRW 以及三位小数币种等。不同币种独立统计，不做汇率换算。")
        }

        Section {
            NavigationLink {
                LedgerTimeZonePicker(selection: $timeZoneID)
            } label: {
                HStack(spacing: 8) {
                    Text("报表时区")
                    Spacer(minLength: 8)
                    Text(LedgerDateText.timeZoneSummary(timeZoneID))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
            .accessibilityIdentifier("onboarding.timezone")
        } header: {
            Text("报表时区")
        } footer: {
            Text("账单分日、月度预算与报表都按此 Gregorian 日历时区计算；默认使用设备当前时区。之后仍可在设置中修改，修改时历史分组可能改变。")
        }

        Section {
            Picker("每周起始日", selection: $firstWeekday) {
                ForEach(1...7, id: \.self) { day in
                    Text(LedgerDateText.weekdayName(day)).tag(day)
                }
            }
            .accessibilityIdentifier("onboarding.firstWeekday")
        } header: {
            Text("每周起始日")
        } footer: {
            Text("用于周报与日历分组；默认跟随系统日历设置。")
        }
    }

    // MARK: - Step 3: First account

    @ViewBuilder
    private var firstAccountSections: some View {
        Section {
            Toggle("暂时跳过创建账户", isOn: Binding(
                get: { !wantsAccount },
                set: { wantsAccount = !$0 }
            ))
            .accessibilityIdentifier("onboarding.account.skip")
        } footer: {
            Text(wantsAccount
                ? "填写首个账户后，账本会从该账户余额开始记录；之后仍可继续添加其他账户。"
                : "将进入空账本；总览与账户页会提供“创建账户”引导。你仍会完成币种、时区与安全设置。")
        }

        if wantsAccount {
            Section {
                TextField("账户名称，例如：现金", text: $accountName)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("onboarding.account.name")
                Picker("账户类型", selection: $accountTypeID) {
                    ForEach(accountTypeOptions) { type in
                        Label(type.name, systemImage: type.icon).tag(Optional(type.id))
                    }
                }
                .accessibilityIdentifier("onboarding.account.type")
                HStack(spacing: 8) {
                    Text("币种")
                    Spacer(minLength: 8)
                    Text("\(CurrencyCatalog.displayCurrency(for: currencyCode).name)（\(currencyCode)）")
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("onboarding.account.currency")
            } header: {
                Text("首个账户")
            } footer: {
                Text("首个账户的币种与默认币种一致；如需更换，请返回上一步修改“默认币种”。")
            }

            Section {
                HStack(spacing: 8) {
                    Text(CurrencyCatalog.displayCurrency(for: currencyCode).symbol)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField(CurrencyCatalog.decimalString(minor: 0, currencyCode: currencyCode), text: $initialBalanceText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .accessibilityLabel("初始余额")
                        .accessibilityIdentifier("onboarding.account.initialBalance")
                    Button {
                        toggleInitialBalanceSign()
                    } label: {
                        Image(systemName: "plus.forwardslash.minus")
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 32, minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel(isNegativeInput ? "切换为正数" : "切换为负数")
                    .accessibilityIdentifier("onboarding.account.signToggle")
                }
                DatePicker("开户日期", selection: $openingDate, in: ...store.now(), displayedComponents: .date)
                    .environment(\.calendar, selectedCalendar.calendar)
                    .environment(\.timeZone, selectedCalendar.timeZone)
                    .accessibilityIdentifier("onboarding.account.openingDate")
            } header: {
                Text("期初余额与开户日")
            } footer: {
                Text("初始余额可为负（例如信用卡欠款）或 0；开户日期不能晚于今天。首个账户创建后，修改初始余额仅限尚无交易时，否则需使用余额校准。")
                if let initialPreviewMinor, initialPreviewMinor < 0 {
                    Text("当前为负初始余额：将按负头寸计入负债合计，仍可保存。")
                }
            }

            Section {
                LedgerIconColorPicker(icon: $accountIcon, colorHex: $accountColorHex)
            } header: {
                Text("图标与颜色")
            }
        } else {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("先跳过创建账户")
                        .font(.subheadline.weight(.semibold))
                    Text("完成后会直接进入空账本；在「总览」或「账户」页可以随时创建账户。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("改为创建首个账户") {
                        wantsAccount = true
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("onboarding.account.create")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: - Step 4: App lock

    @ViewBuilder
    private var appLockSections: some View {
        Section {
            Toggle("启用应用锁", isOn: $enableAppLock)
                .disabled(services.isAppLockEnabled)
                .accessibilityIdentifier("onboarding.appLock.toggle")
        } header: {
            Text("应用锁（可选）")
        } footer: {
            if services.isAppLockEnabled {
                Text("应用锁已经启用。可继续完成首次设置；如需关闭或修改密码，请稍后在设置中验证当前密码后操作。")
            } else {
                Text("启用后，打开或回到 Ledger 时需要验证。应用锁使用独立 App 密码并保留密码回退；不启用可直接进入账本。应用密码不等同于端到端加密。")
            }
        }

        if enableAppLock {
            if services.isAppLockEnabled {
                Section {
                    Label("应用锁已启用，无需在此重复设置密码。", systemImage: "lock.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    SecureField("至少 6 位", text: $password)
                        .textContentType(.newPassword)
                        .accessibilityIdentifier("onboarding.appLock.password")
                    SecureField("再次输入密码", text: $confirmPassword)
                        .textContentType(.newPassword)
                        .accessibilityIdentifier("onboarding.appLock.confirm")
                } header: {
                    Text("设置应用密码")
                } footer: {
                    Text("密码至少 6 位，两次输入需一致。密码只保存在本机安全存储中，不会上传、写入日志或包含在备份中；请妥善记住。")
                }
            }
        }

        Section {
            summaryRow("默认币种", value: "\(CurrencyCatalog.displayCurrency(for: currencyCode).name)（\(currencyCode)）")
            summaryRow("报表时区", value: LedgerDateText.timeZoneSummary(timeZoneID))
            summaryRow("每周起始日", value: LedgerDateText.weekdayName(firstWeekday))
            summaryRow("首个账户", value: summaryAccountText)
            summaryRow("应用锁", value: enableAppLock ? "启用" : "未启用")
        } header: {
            Text("设置摘要")
        } footer: {
            Text("点击“完成设置”后保存以上选择并进入 Ledger。之后可在设置中调整币种、时区与安全选项。")
        }
    }

    private func summaryRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if isSubmitting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在保存设置…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            Button {
                if step == .appLock {
                    complete()
                } else {
                    advance()
                }
            } label: {
                HStack(spacing: 8) {
                    if isSubmitting {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(nextButtonTitle)
                        .font(.body.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isSubmitting || !didLoadDefaults)
            .accessibilityIdentifier(step == .appLock ? "onboarding.complete" : "onboarding.next")
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(.bar)
    }

    // MARK: - Actions

    private func loadDefaultsIfNeeded() {
        guard store.isReady, !didLoadDefaults else { return }
        if let currency = CurrencyCatalog.currency(for: store.settings.defaultCurrencyCode) {
            currencyCode = currency.code
        }
        if TimeZone(identifier: store.settings.reportingTimeZoneID) != nil {
            timeZoneID = store.settings.reportingTimeZoneID
        }
        if (1...7).contains(store.settings.firstWeekday) {
            firstWeekday = store.settings.firstWeekday
        }
        if accountTypeID == nil {
            let options = accountTypeOptions
            accountTypeID = options.first(where: { $0.nature == .asset })?.id ?? options.first?.id
        }
        openingDate = selectedCalendar.startOfDay(store.now())
        enableAppLock = services.isAppLockEnabled
        didLoadDefaults = true
    }

    private func toggleInitialBalanceSign() {
        let trimmed = initialBalanceText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("-") {
            initialBalanceText = String(trimmed.dropFirst())
        } else {
            initialBalanceText = "-" + trimmed
        }
    }

    private func advance() {
        guard !isSubmitting else { return }
        errorMessage = nil
        if step == .firstAccount {
            do {
                _ = try validatedSetup()
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        guard let next = OnboardingStep(rawValue: step.rawValue + 1) else { return }
        withAnimation(reduceMotion ? nil : .default) {
            step = next
        }
    }

    private func goBack() {
        guard !isSubmitting else { return }
        errorMessage = nil
        guard let previous = OnboardingStep(rawValue: step.rawValue - 1) else { return }
        withAnimation(reduceMotion ? nil : .default) {
            step = previous
        }
    }

    private func complete() {
        guard !isSubmitting else { return }
        errorMessage = nil

        if enableAppLock && !services.isAppLockEnabled {
            guard password.count >= 6 else {
                errorMessage = "应用密码至少需要 6 位；或关闭“启用应用锁”后跳过。"
                return
            }
            guard password.count <= 64 else {
                errorMessage = "应用密码不能超过 64 位；已填内容已保留。"
                return
            }
            guard password == confirmPassword else {
                errorMessage = "两次输入的应用密码不一致，请重新确认；已填内容已保留。"
                return
            }
        }

        let setup: OnboardingSetup
        do {
            setup = try validatedSetup()
        } catch let error as OnboardingValidationError {
            errorMessage = error.localizedDescription
            withAnimation(reduceMotion ? nil : .default) {
                step = .firstAccount
            }
            return
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        isSubmitting = true
        let shouldEnableLock = enableAppLock && !services.isAppLockEnabled
        let rawPassword = password
        Task { @MainActor in
            defer { isSubmitting = false }
            do {
                if shouldEnableLock {
                    try await services.enableAppLockForOnboarding(password: rawPassword)
                }
                try await store.completeOnboarding(setup)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func validatedSetup() throws -> OnboardingSetup {
        guard CurrencyCatalog.currency(for: currencyCode) != nil else {
            throw OnboardingValidationError("请选择受支持的默认币种")
        }
        guard TimeZone(identifier: timeZoneID) != nil else {
            throw OnboardingValidationError("请选择有效的报表时区")
        }
        guard (1...7).contains(firstWeekday) else {
            throw OnboardingValidationError("请选择每周起始日")
        }

        var firstAccount: Account?
        if wantsAccount {
            let trimmedName = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                throw OnboardingValidationError("请输入首个账户名称，或开启“暂时跳过创建账户”")
            }
            guard let accountTypeID, let type = store.accountTypes.first(where: { $0.id == accountTypeID }) else {
                throw OnboardingValidationError("请选择有效的账户类型，或开启“暂时跳过创建账户”")
            }
            guard !type.archived else {
                throw OnboardingValidationError("所选账户类型已归档，请选择其他类型")
            }
            let trimmedBalance = initialBalanceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let balanceMinor: Int64
            if trimmedBalance.isEmpty {
                balanceMinor = 0
            } else {
                do {
                    balanceMinor = try MoneyParser.parse(trimmedBalance, currencyCode: currencyCode, allowNegative: true, allowZero: true)
                } catch {
                    throw OnboardingValidationError("初始余额：\(error.localizedDescription)")
                }
            }
            let calendar = selectedCalendar
            guard calendar.startOfDay(openingDate) <= calendar.startOfDay(store.now()) else {
                throw OnboardingValidationError("开户日期不能晚于今天")
            }
            firstAccount = Account(
                name: trimmedName,
                typeID: accountTypeID,
                currencyCode: currencyCode,
                initialBalanceMinor: balanceMinor,
                openingDate: openingDate,
                icon: accountIcon,
                colorHex: accountColorHex
            )
        }

        return OnboardingSetup(
            defaultCurrencyCode: currencyCode,
            reportingTimeZoneID: timeZoneID,
            firstWeekday: firstWeekday,
            firstAccount: firstAccount
        )
    }
}

// MARK: - Step model & validation error

private enum OnboardingStep: Int, CaseIterable, Equatable {
    case welcome
    case preferences
    case firstAccount
    case appLock

    var title: String {
        switch self {
        case .welcome: return "欢迎"
        case .preferences: return "币种与时间"
        case .firstAccount: return "首个账户"
        case .appLock: return "应用锁"
        }
    }
}

private struct OnboardingValidationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
