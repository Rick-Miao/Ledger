import SwiftUI
import LedgerCore

/// 账户创建 / 编辑表单（sheet 自带 NavigationStack）。
///
/// - `accountID == nil` 为新建；否则读取现有账户并遵循 store 的编辑规则：
///   有交易不能改初始余额（引导余额校准）、有引用不能改币种、已有交易不能变更资产/负债性质；
///   有交易时 DatePicker 不能晚于最早交易（由 store 校验并展示错误）。
/// - 所有错误在表单顶部横幅展示，**不清空任何已填输入**；保存中禁用重复提交。
/// - 金额解析使用 `MoneyParser`（初始余额允许负与零），不使用 Double。
struct AccountEditorSheet: View {
    let accountID: UUID?
    var onSaved: ((Account) -> Void)?

    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var didPrepare = false
    @State private var name = ""
    @State private var typeID: UUID?
    @State private var groupID: UUID?
    @State private var currencyCode = CurrencyCatalog.defaultCode
    @State private var initialBalanceText = ""
    @State private var openingDate = Date()
    @State private var icon = LedgerPalette.defaultAccountIcon
    @State private var colorHex = LedgerPalette.defaultAccountColorHex
    @State private var creditLimitText = ""
    @State private var statementDay = 0
    @State private var repaymentDay = 0
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(accountID: UUID? = nil, onSaved: ((Account) -> Void)? = nil) {
        self.accountID = accountID
        self.onSaved = onSaved
    }

    // MARK: - Derived state

    private var existingAccount: Account? {
        guard let accountID else { return nil }
        return store.accounts.first { $0.id == accountID }
    }

    private var isEditingMissing: Bool {
        accountID != nil && existingAccount == nil
    }

    private var existingImpact: AccountDeletionImpact? {
        guard let accountID, existingAccount != nil else { return nil }
        return store.accountDeletionImpact(id: accountID)
    }

    private var hasTransactions: Bool { (existingImpact?.transactions ?? 0) > 0 }
    private var hasReferences: Bool { existingImpact?.hasReferences ?? false }

    private var selectedType: AccountType? {
        guard let typeID else { return nil }
        return store.accountTypes.first { $0.id == typeID }
    }

    private var isCreditCard: Bool { selectedType?.isCreditCard ?? false }

    private var existingHasCreditTerms: Bool {
        guard let existingAccount else { return false }
        return existingAccount.creditLimitMinor != nil
            || existingAccount.statementDay != nil
            || existingAccount.repaymentDay != nil
    }

    private var currencyLabel: String {
        let currency = CurrencyCatalog.displayCurrency(for: currencyCode)
        return "\(currency.name)（\(currency.code)）"
    }

    private var typeOptions: [AccountType] {
        let sorted = AccountUISupport.activeTypes(store: store)
        return sorted.filter { !$0.archived || $0.id == typeID }
    }

    private var groupOptions: [AccountGroup] {
        AccountUISupport.activeGroups(store: store).filter { !$0.archived || $0.id == groupID }
    }

    private var parsedInitialMinor: Int64? {
        let trimmed = initialBalanceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        return try? MoneyParser.parse(trimmed, currencyCode: currencyCode, allowNegative: true, allowZero: true)
    }

    private var isNegativeInput: Bool {
        initialBalanceText.trimmingCharacters(in: .whitespaces).hasPrefix("-")
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Group {
                if !didPrepare {
                    LedgerLoadingView(text: "正在准备账户表单…")
                } else if isEditingMissing {
                    LedgerEmptyState(
                        systemImage: "questionmark.folder",
                        title: "账户不存在",
                        message: "该账户可能已被删除，请关闭后重试。"
                    )
                } else {
                    formContent
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(accountID == nil ? "新建账户" : "编辑账户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("accountEditor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        if isSaving {
                            ProgressView()
                                .accessibilityLabel("正在保存")
                        } else {
                            Text("保存")
                        }
                    }
                    .disabled(isSaving || !didPrepare || isEditingMissing)
                    .accessibilityIdentifier("accountEditor.save")
                }
            }
            .interactiveDismissDisabled(isSaving)
            .task { prepareIfNeeded() }
        }
    }

    // MARK: - Form

    private var formContent: some View {
        Form {
            if let errorMessage {
                Section {
                    LedgerErrorBanner(message: errorMessage, onDismiss: { self.errorMessage = nil })
                        .accessibilityIdentifier("accountEditor.error")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section {
                TextField("账户名称", text: $name)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("accountEditor.name")

                Picker("账户类型", selection: $typeID) {
                    ForEach(typeOptions) { type in
                        Label(type.name, systemImage: type.icon).tag(Optional(type.id))
                    }
                }
                .accessibilityIdentifier("accountEditor.type")

                Picker("账户分组", selection: $groupID) {
                    Text("不分组").tag(UUID?.none)
                    ForEach(groupOptions) { group in
                        Text(group.name).tag(Optional(group.id))
                    }
                }
                .accessibilityIdentifier("accountEditor.group")
            } header: {
                Text("基本信息")
            } footer: {
                if hasTransactions {
                    Text("该账户已有交易：不能变更资产/负债性质或币种，也不能直接修改初始余额；请新建账户，或使用余额校准。")
                } else if isCreditCard {
                    Text("信用卡类型必须为负债性质；额度、账单日与还款日均为可选。")
                }
            }

            Section {
                currencyRow
                initialBalanceRow
                DatePicker("开户日期", selection: $openingDate, in: ...store.now(), displayedComponents: .date)
                    .environment(\.calendar, store.calendar.calendar)
                    .environment(\.timeZone, store.calendar.timeZone)
                    .accessibilityIdentifier("accountEditor.openingDate")
            } header: {
                Text("币种与期初")
            } footer: {
                if hasReferences {
                    Text("该账户已有交易或关联规则，不能变更币种；如需更换请新建账户并通过转账/校准迁移。")
                }
                if hasTransactions {
                    Text("该账户已有交易，不能直接修改初始余额；请在账户详情中使用「余额校准」。开户日期不能晚于该账户最早交易。")
                } else {
                    Text("初始余额可为负（例如信用卡欠款）或 0；已有交易后只能通过余额校准调整。")
                    if let parsedInitialMinor, parsedInitialMinor < 0 {
                        Text("当前为负初始余额：将按负头寸计入负债合计，仍可保存。")
                    }
                }
            }

            if isCreditCard {
                Section {
                    HStack(spacing: 8) {
                        Text("信用额度")
                        Spacer(minLength: 8)
                        Text(CurrencyCatalog.displayCurrency(for: currencyCode).symbol)
                            .foregroundStyle(.secondary)
                        TextField("不设置", text: $creditLimitText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("accountEditor.creditLimit")
                    }
                    Picker("账单日", selection: $statementDay) {
                        Text("未设置").tag(0)
                        ForEach(1...31, id: \.self) { day in
                            Text("每月 \(day) 日").tag(day)
                        }
                    }
                    .accessibilityIdentifier("accountEditor.statementDay")
                    Picker("还款日", selection: $repaymentDay) {
                        Text("未设置").tag(0)
                        ForEach(1...31, id: \.self) { day in
                            Text("每月 \(day) 日").tag(day)
                        }
                    }
                    .accessibilityIdentifier("accountEditor.repaymentDay")
                } header: {
                    Text("信用卡设置（可选）")
                } footer: {
                    Text("仅保存与展示账单日、还款日，不自动推算银行结算规则；额度留空表示未配置，不会伪造可用额度。")
                }
            } else if existingHasCreditTerms {
                Section {
                    Label(
                        "原信用卡设置需先清除：请先选择原信用卡类型，清空额度/账单日/还款日并保存，再更换为非信用卡类型。",
                        systemImage: "exclamationmark.circle"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }

            Section {
                LedgerIconColorPicker(icon: $icon, colorHex: $colorHex)
            } header: {
                Text("图标与颜色")
            }
        }
    }

    @ViewBuilder
    private var currencyRow: some View {
        if hasReferences {
            HStack(spacing: 8) {
                Text("币种")
                Spacer(minLength: 8)
                Text(currencyLabel)
                    .foregroundStyle(.secondary)
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("accountEditor.currency")
        } else {
            NavigationLink {
                LedgerCurrencyPicker(selection: $currencyCode)
            } label: {
                HStack(spacing: 8) {
                    Text("币种")
                    Spacer(minLength: 8)
                    Text(currencyLabel)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("accountEditor.currency")
        }
    }

    @ViewBuilder
    private var initialBalanceRow: some View {
        if hasTransactions {
            HStack(spacing: 8) {
                Text("初始余额")
                Spacer(minLength: 8)
                AmountText(
                    minor: existingAccount?.initialBalanceMinor ?? 0,
                    currencyCode: currencyCode,
                    showSign: true,
                    accessibilityPrefix: "初始余额"
                )
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .accessibilityIdentifier("accountEditor.initialBalance")
        } else {
            HStack(spacing: 8) {
                Text(CurrencyCatalog.displayCurrency(for: currencyCode).symbol)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(CurrencyCatalog.decimalString(minor: 0, currencyCode: currencyCode), text: $initialBalanceText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .accessibilityLabel("初始余额")
                    .accessibilityIdentifier("accountEditor.initialBalance")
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
                .accessibilityIdentifier("accountEditor.signToggle")
            }
        }
    }

    // MARK: - Actions

    private func toggleInitialBalanceSign() {
        let trimmed = initialBalanceText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("-") {
            initialBalanceText = String(trimmed.dropFirst())
        } else {
            initialBalanceText = "-" + trimmed
        }
    }

    private func prepareIfNeeded() {
        guard !didPrepare else { return }
        if let existing = existingAccount {
            name = existing.name
            typeID = existing.typeID
            groupID = existing.groupID
            currencyCode = existing.currencyCode
            initialBalanceText = CurrencyCatalog.decimalString(minor: existing.initialBalanceMinor, currencyCode: existing.currencyCode)
            openingDate = existing.openingDate
            icon = existing.icon
            colorHex = existing.colorHex
            creditLimitText = existing.creditLimitMinor.map {
                CurrencyCatalog.decimalString(minor: $0, currencyCode: existing.currencyCode)
            } ?? ""
            statementDay = existing.statementDay ?? 0
            repaymentDay = existing.repaymentDay ?? 0
        } else {
            currencyCode = store.settings.defaultCurrencyCode
            let active = AccountUISupport.activeTypes(store: store).filter { !$0.archived }
            typeID = active.first(where: { $0.nature == .asset })?.id ?? active.first?.id
            groupID = nil
            openingDate = store.calendar.startOfDay(store.now())
            initialBalanceText = ""
            icon = LedgerPalette.defaultAccountIcon
            colorHex = LedgerPalette.defaultAccountColorHex
            creditLimitText = ""
            statementDay = 0
            repaymentDay = 0
        }
        didPrepare = true
    }

    private func save() {
        guard !isSaving else { return }
        errorMessage = nil
        do {
            let candidate = try makeCandidate()
            isSaving = true
            let editingID = accountID
            let savedCallback = onSaved
            Task { @MainActor in
                defer { isSaving = false }
                do {
                    let saved: Account
                    if let editingID {
                        var updated = candidate
                        updated.id = editingID
                        saved = try await store.updateAccount(updated)
                    } else {
                        saved = try await store.addAccount(candidate)
                    }
                    savedCallback?(saved)
                    dismiss()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func makeCandidate() throws -> Account {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw AccountEditorValidationError("请输入账户名称") }
        guard let typeID, let type = store.accountTypes.first(where: { $0.id == typeID }) else {
            throw AccountEditorValidationError("请选择有效的账户类型")
        }
        if accountID == nil && type.archived {
            throw AccountEditorValidationError("所选账户类型已归档，请选择其他类型")
        }

        let existing = existingAccount
        let hasTransactions = (existing.map { store.accountDeletionImpact(id: $0.id).transactions } ?? 0) > 0

        let balanceMinor: Int64
        if hasTransactions {
            balanceMinor = existing?.initialBalanceMinor ?? 0
        } else {
            let trimmed = initialBalanceText.trimmingCharacters(in: .whitespacesAndNewlines)
            balanceMinor = trimmed.isEmpty
                ? 0
                : try MoneyParser.parse(trimmed, currencyCode: currencyCode, allowNegative: true, allowZero: true)
        }

        var creditLimit: Int64?
        var statement: Int?
        var repayment: Int?
        if type.isCreditCard {
            let trimmedLimit = creditLimitText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedLimit.isEmpty {
                let parsedLimit = try MoneyParser.parse(trimmedLimit, currencyCode: currencyCode, allowNegative: false, allowZero: false)
                guard parsedLimit > 0 else {
                    throw AccountEditorValidationError("信用额度必须大于 0；不设置请留空")
                }
                creditLimit = parsedLimit
            }
            statement = statementDay == 0 ? nil : statementDay
            repayment = repaymentDay == 0 ? nil : repaymentDay
        }

        if var existing {
            existing.name = trimmedName
            existing.typeID = typeID
            existing.groupID = groupID
            existing.currencyCode = currencyCode
            existing.initialBalanceMinor = balanceMinor
            existing.openingDate = openingDate
            existing.icon = icon
            existing.colorHex = colorHex
            existing.creditLimitMinor = creditLimit
            existing.statementDay = statement
            existing.repaymentDay = repayment
            return existing
        }

        return Account(
            name: trimmedName,
            typeID: typeID,
            groupID: groupID,
            currencyCode: currencyCode,
            initialBalanceMinor: balanceMinor,
            openingDate: openingDate,
            icon: icon,
            colorHex: colorHex,
            creditLimitMinor: creditLimit,
            statementDay: statement,
            repaymentDay: repayment
        )
    }
}

private struct AccountEditorValidationError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
