import SwiftUI
import LedgerCore

// MARK: - Form + builder

struct RecurringEditorForm: Equatable {
    var name: String = ""
    var isEnabled: Bool = true
    var mode: RecurrenceMode = .automatic
    var kind: TransactionKind = .expense
    var amountText: String = ""
    var accountID: UUID?
    var targetAccountID: UUID?
    var targetAmountText: String = ""
    var categoryRows: [TxCategoryRow] = [TxCategoryRow()]
    var tagIDs: [UUID] = []
    var counterpartyID: UUID?
    var note: String = ""
    var feeEnabled: Bool = false
    var feeAmountText: String = ""
    var feeAccountID: UUID?
    var feeCategoryID: UUID?
    var feeNote: String = ""
    var frequency: RecurrenceUnit = .monthly
    var interval: Int = 1
    var anchorDate: Date = Date()
    var timeZoneID: String = TimeZone.current.identifier
    var hasEndDate: Bool = false
    var endDate: Date = Date()
    var lastAutoAllocationText: String = ""
}

@MainActor
enum RecurringEditorBuilder {
    /// 生成规则模板快照。金额、每个分类金额、转入金额均必填，最终仍由 `LedgerStore` 校验。
    static func snapshot(from form: RecurringEditorForm, store: LedgerStore) throws -> TransactionDraft {
        let kinds: [TransactionKind] = [.expense, .income, .transfer]
        guard kinds.contains(form.kind) else { throw TxEditorError("周期规则仅支持收入、支出与转账") }
        var draft = TransactionDraft(kind: form.kind, occurredAt: store.now())
        draft.eventTimeZoneID = form.timeZoneID
        let trimmedNote = TxFormat.trimmed(form.note)
        draft.note = trimmedNote.isEmpty ? nil : trimmedNote
        draft.tagIDs = form.tagIDs
        draft.counterpartyID = form.counterpartyID
        draft.source = .manual
        draft.templateID = nil

        switch form.kind {
        case .expense, .income:
            guard let accountID = form.accountID else { throw TxEditorError("请选择规则账户") }
            let currency = store.projection.accountsByID[accountID]?.currencyCode ?? store.settings.defaultCurrencyCode
            let amount = try parseRequired(form.amountText, currency: currency, label: "周期")
            let direction: CategoryDirection = form.kind == .income ? .income : .expense
            let rows = form.categoryRows
            guard !rows.isEmpty else { throw TxEditorError("请至少添加一条\(direction.title)分类明细") }
            var allocations: [AllocationDraft] = []
            var sum: Int64 = 0
            for (index, row) in rows.enumerated() {
                guard let categoryID = row.categoryID else {
                    throw TxEditorError("第 \(index + 1) 条分类明细还没有选择分类")
                }
                guard let category = store.projection.categoriesByID[categoryID] else {
                    throw TxEditorError("第 \(index + 1) 条分类明细引用的分类不存在，请重新选择")
                }
                guard category.direction == direction else {
                    throw TxEditorError("分类“\(category.name)”不是\(direction.title)分类")
                }
                let rowAmount = try parseRequired(row.amountText, currency: currency, label: "分类“\(category.name)”的")
                do { sum = try MoneyMath.add(sum, rowAmount) } catch { throw TxEditorError("分类明细金额合计超出可表示范围") }
                let trimmedRowNote = TxFormat.trimmed(row.note)
                allocations.append(AllocationDraft(categoryID: categoryID, amountMinor: rowAmount, note: trimmedRowNote.isEmpty ? nil : trimmedRowNote))
            }
            guard sum == amount else {
                throw TxEditorError("分类明细合计与周期金额不一致，请调整至精确相等后再保存")
            }
            draft.amountMinor = amount
            draft.accountID = accountID
            draft.allocations = allocations

        case .transfer:
            guard let sourceID = form.accountID else { throw TxEditorError("请选择转出账户") }
            guard let targetID = form.targetAccountID else { throw TxEditorError("请选择转入账户") }
            guard sourceID != targetID else { throw TxEditorError("转出账户与转入账户不能相同") }
            let sourceCurrency = store.projection.accountsByID[sourceID]?.currencyCode ?? store.settings.defaultCurrencyCode
            let targetCurrency = store.projection.accountsByID[targetID]?.currencyCode ?? store.settings.defaultCurrencyCode
            let sourceAmount = try parseRequired(form.amountText, currency: sourceCurrency, label: "转出")
            let targetAmount: Int64
            if sourceCurrency == targetCurrency {
                targetAmount = sourceAmount
            } else {
                targetAmount = try parseRequired(form.targetAmountText, currency: targetCurrency, label: "转入")
            }
            draft.amountMinor = sourceAmount
            draft.accountID = sourceID
            draft.targetAccountID = targetID
            draft.targetAmountMinor = targetAmount
            if form.feeEnabled {
                let feeAccountID = form.feeAccountID ?? sourceID
                let feeCurrency = store.projection.accountsByID[feeAccountID]?.currencyCode ?? sourceCurrency
                let feeAmount = try parseRequired(form.feeAmountText, currency: feeCurrency, label: "手续费")
                let feeCategoryID = form.feeCategoryID ?? defaultExpenseCategoryID(store: store)
                guard store.projection.categoriesByID[feeCategoryID] != nil else {
                    throw TxEditorError("请选择有效的手续费支出分类")
                }
                let trimmedFeeNote = TxFormat.trimmed(form.feeNote)
                draft.fee = TransferFeeDraft(
                    accountID: feeAccountID,
                    amountMinor: feeAmount,
                    categoryID: feeCategoryID,
                    note: trimmedFeeNote.isEmpty ? nil : trimmedFeeNote
                )
            }

        default:
            throw TxEditorError("周期规则仅支持收入、支出与转账")
        }
        return draft
    }

    private static func parseRequired(_ raw: String, currency: String, label: String) throws -> Int64 {
        let text = TxFormat.trimmed(raw)
        guard !text.isEmpty else { throw TxEditorError("请填写\(label)金额") }
        do {
            return try MoneyParser.parse(text, currencyCode: currency, allowNegative: false, allowZero: false)
        } catch {
            throw TxEditorError("\(label)金额格式有误：\(error.localizedDescription)")
        }
    }

    private static func defaultExpenseCategoryID(store: LedgerStore) -> UUID {
        let unclassified = LedgerBootstrap.expenseUnclassifiedCategoryID
        if let category = store.projection.categoriesByID[unclassified], !category.archived {
            return unclassified
        }
        return store.expenseCategories.first(where: { !$0.archived })?.id ?? unclassified
    }
}

// MARK: - Editor sheet

/// 新建 / 编辑周期规则：名称、收入/支出/转账快照、频率与间隔、锚点、固定时区、可选结束、自动/仅提醒。
/// 保存成功后立即调用 `store.processRecurringDue(ruleID:)` 并回报本次补算结果；修改只影响未来实例。
struct RecurringRuleEditorSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let ruleID: UUID?
    var onProcessed: ([RecurringRunSummary]) -> Void = { _ in }

    init(ruleID: UUID? = nil, onProcessed: @escaping ([RecurringRunSummary]) -> Void = { _ in }) {
        self.ruleID = ruleID
        self.onProcessed = onProcessed
    }

    @State private var form = RecurringEditorForm()
    @State private var initialForm: RecurringEditorForm?
    @State private var editingRule: RecurringRule?
    @State private var isPreparing = true
    @State private var didLoad = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var blockedMessage: String?
    @State private var showCancelConfirm = false
    @State private var loadedTemplateName: String?

    private let kinds: [TransactionKind] = [.expense, .income, .transfer]

    var body: some View {
        NavigationStack {
            Group {
                if isPreparing {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在准备规则…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let blockedMessage {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            TxErrorBanner(message: blockedMessage)
                            Button("关闭") { dismiss() }
                                .frame(maxWidth: .infinity)
                                .buttonStyle(.bordered)
                        }
                        .padding(16)
                    }
                } else {
                    formContent
                }
            }
            .navigationTitle(ruleID == nil ? "新建周期规则" : "编辑周期规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .alert(
                "未能保存",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("好", role: .cancel) { errorMessage = nil }
            } message: {
                Text(TxFormat.privacySafe(errorMessage ?? "", hidden: services.isAmountHidden))
            }
            .confirmationDialog("放弃未保存的修改？", isPresented: $showCancelConfirm, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            } message: {
                Text("关闭后本次修改不会保存。")
            }
            .interactiveDismissDisabled(hasChanges || isSaving)
            .task { loadIfNeeded() }
        }
    }

    private var hasChanges: Bool {
        guard let initialForm else { return false }
        return initialForm != form
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("取消") { requestCancel() }
                .disabled(isSaving)
                .accessibilityIdentifier("recurringEditor.cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
            if isSaving {
                ProgressView()
                    .accessibilityLabel("正在保存")
            } else {
                Button("保存") { save() }
                    .fontWeight(.semibold)
                    .disabled(isPreparing || blockedMessage != nil)
                    .accessibilityIdentifier("recurringEditor.save")
            }
        }
    }

    private var formContent: some View {
        Form {
            if let errorMessage {
                Section {
                    TxErrorBanner(message: errorMessage)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("recurringEditor.errorBanner")
                }
            }

            Section {
                TextField("规则名称（如：房租、工资）", text: $form.name)
                    .accessibilityIdentifier("recurringEditor.name")
                Toggle("启用规则", isOn: $form.isEnabled)
                    .accessibilityIdentifier("recurringEditor.enabled")
                Picker("生成模式", selection: $form.mode) {
                    ForEach(RecurrenceMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("recurringEditor.mode")
                Text(form.mode == .automatic
                     ? "自动生成：到期后补算时按快照直接生成交易，并记录结果事件防止重复。"
                     : "仅提醒确认：到期后只产生“待确认”实例，需你在待处理列表中确认才会入账。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("规则")
            } footer: {
                Text("修改规则只影响未来新实例；已生成交易与已到期待确认实例的快照不会改变。停用或删除规则会保留历史。")
            }

            templateSection

            Section {
                Picker("交易类型", selection: Binding(
                    get: { form.kind },
                    set: { setKind($0) }
                )) {
                    ForEach(kinds, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .accessibilityIdentifier("recurringEditor.kind")
            } header: {
                Text("交易内容类型")
            } footer: {
                Text("周期规则仅支持收入、支出与转账；金额、每个分类金额、转账两端金额均为必填。")
            }

            switch form.kind {
            case .expense, .income:
                expenseIncomeSections
            case .transfer:
                transferSections
            default:
                EmptyView()
            }

            scheduleSection

            Section {
                NavigationLink {
                    TxTagPickerView(selection: $form.tagIDs)
                } label: {
                    TxFormValueRow(title: "标签", value: tagSummary, placeholder: "未选择标签")
                }
                .accessibilityIdentifier("recurringEditor.tags")
                NavigationLink {
                    TxCounterpartyPickerView(selection: $form.counterpartyID, preferredKind: nil)
                } label: {
                    TxFormValueRow(
                        title: "商家 / 交易对象",
                        value: form.counterpartyID.map { TxPresentation.counterpartyName($0, store: store) },
                        placeholder: "未选择（可选）"
                    )
                }
                .accessibilityIdentifier("recurringEditor.counterparty")
                TextField("备注（可选）", text: $form.note, axis: .vertical)
                    .lineLimit(1...4)
                    .accessibilityIdentifier("recurringEditor.note")
            } header: {
                Text("标签、商家与备注")
            }

            Section {
                Button {
                    save()
                } label: {
                    HStack(spacing: 8) {
                        Spacer()
                        if isSaving {
                            ProgressView().tint(.white)
                            Text("保存并补算中…")
                        } else {
                            Label(ruleID == nil ? "保存规则" : "保存修改", systemImage: "checkmark.circle.fill")
                        }
                        Spacer()
                    }
                    .font(.headline)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving || isPreparing)
                .accessibilityIdentifier("recurringEditor.saveBottom")
                Text("保存成功后立即补算到期实例并展示本次补算范围/创建/待确认/跳过/错误/剩余；不会生成未来未到期的交易。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Template section

    private var templateSection: some View {
        Section {
            Menu {
                ForEach(templates) { template in
                    Button {
                        loadTemplate(template)
                    } label: {
                        Text("\(template.name) · \(template.defaultDraft.kind.title)")
                    }
                }
            } label: {
                TxFormValueRow(
                    title: "从模板载入快照",
                    value: loadedTemplateName,
                    placeholder: "不使用模板，直接配置"
                )
            }
            .disabled(templates.isEmpty)
            .accessibilityIdentifier("recurringEditor.template")
            if templates.isEmpty {
                Text("还没有可用的收入/支出/转账模板；可在账单 → 模板中创建，或直接在本页配置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("选择模板会把其字段作为规则快照的起点（金额可再补充）；之后修改模板不会影响本规则。引用失效时保存会报错，不会自动替换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("从模板载入（可选）")
        }
    }

    private var templates: [TransactionTemplate] {
        store.activeTemplates
            .filter { kinds.contains($0.defaultDraft.kind) }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                return lhs.name.localizedCompare(rhs.name) == .orderedAscending
            }
    }

    // MARK: - Expense / income sections

    @ViewBuilder
    private var expenseIncomeSections: some View {
        Section {
            requiredAmountField(
                title: "金额",
                text: amountBinding,
                currency: allocationCurrency,
                identifier: "recurringEditor.amount"
            )
            NavigationLink {
                TxAccountPickerView(selection: $form.accountID, title: "选择规则账户", currencyFilter: nil)
            } label: {
                TxFormValueRow(title: "账户", value: accountText(form.accountID), placeholder: "请选择账户")
            }
            .accessibilityIdentifier("recurringEditor.account")
        } header: {
            Text(form.kind == .income ? "收入金额与账户" : "支出金额与账户")
        } footer: {
            Text("周期金额必填且必须大于 0；按所选账户币种（\(allocationCurrency)）精确解析。引用已归档账户会报错并提示修复。")
        }

        Section {
            ForEach($form.categoryRows) { $row in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        NavigationLink {
                            TxCategoryPickerView(
                                selection: $row.categoryID,
                                direction: form.kind == .income ? .income : .expense,
                                title: "选择\(form.kind == .income ? "收入" : "支出")分类"
                            )
                        } label: {
                            TxFormValueRow(title: "分类", value: rowCategoryName(row), placeholder: "选择分类")
                        }
                        .accessibilityIdentifier("recurringEditor.allocation.category.\(row.id.uuidString)")
                        TextField("金额", text: Binding(
                            get: { row.amountText },
                            set: { setRowAmount(id: row.id, $0) }
                        ))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 96)
                        .accessibilityIdentifier("recurringEditor.allocation.amount.\(row.id.uuidString)")
                        if form.categoryRows.count > 1 {
                            Button(role: .destructive) {
                                removeCategoryRow(row.id)
                            } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("移除分类明细")
                            .accessibilityIdentifier("recurringEditor.removeAllocation.\(row.id.uuidString)")
                        }
                    }
                    TextField("分类备注（可选）", text: $row.note)
                        .font(.caption)
                        .accessibilityIdentifier("recurringEditor.allocation.note.\(row.id.uuidString)")
                    TxInlineFieldError(message: inlineRowError(row))
                }
                .padding(.vertical, 2)
            }
            Button {
                addCategoryRow()
            } label: {
                Label("添加分类明细（拆分）", systemImage: "plus.circle")
            }
            .accessibilityIdentifier("recurringEditor.addAllocation")
            allocationPreview
        } header: {
            Text("分类明细")
        } footer: {
            Text("周期规则要求每个分类都填写大于 0 的金额，且精确合计等于总金额（拆分不产生额外资金流水）。")
        }
    }

    @ViewBuilder
    private var allocationPreview: some View {
        let currency = allocationCurrency
        let total = TxEditorMath.parsedPositive(form.amountText, currency: currency)
        let calc = allocationSum(currency: currency)
        Divider()
        HStack {
            Text("已分配")
                .font(.subheadline)
            Spacer()
            TxAmountText(minor: calc.sum, currencyCode: currency, font: .subheadline)
        }
        if let total {
            HStack {
                Text("剩余待分配")
                    .font(.subheadline.weight(.medium))
                Spacer()
                TxAmountText(
                    minor: total &- calc.sum,
                    currencyCode: currency,
                    showSign: true,
                    font: .subheadline,
                    weight: .semibold,
                    color: total == calc.sum ? .secondary : .orange
                )
            }
            if total != calc.sum {
                Text(total > calc.sum
                     ? "还有 \(TxFormat.money(total &- calc.sum, currency, hidden: services.isAmountHidden)) 待分配，需精确合计后才能保存。"
                     : "已超出总额 \(TxFormat.money(calc.sum &- total, currency, hidden: services.isAmountHidden))，请调低明细金额。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        if calc.invalidRows > 0 {
            Text("有 \(calc.invalidRows) 条明细金额格式有误，请修正。")
                .font(.caption)
                .foregroundStyle(.red)
        }
        if calc.missingRows > 0 {
            Text("有 \(calc.missingRows) 条明细尚未填写金额（周期规则必填）。")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private struct AllocationSum {
        var sum: Int64 = 0
        var invalidRows: Int = 0
        var missingRows: Int = 0
    }

    private func allocationSum(currency: String) -> AllocationSum {
        var result = AllocationSum()
        for row in form.categoryRows {
            let text = TxFormat.trimmed(row.amountText)
            if text.isEmpty {
                result.missingRows += 1
                continue
            }
            if let value = TxEditorMath.parsedPositive(text, currency: currency) {
                result.sum = result.sum &+ value
            } else {
                result.invalidRows += 1
            }
        }
        return result
    }

    // MARK: - Transfer sections

    @ViewBuilder
    private var transferSections: some View {
        Section {
            requiredAmountField(
                title: "转出金额",
                text: amountBinding,
                currency: transferSourceCurrency ?? store.settings.defaultCurrencyCode,
                identifier: "recurringEditor.amount"
            )
            NavigationLink {
                TxAccountPickerView(selection: $form.accountID, title: "选择转出账户", currencyFilter: nil)
            } label: {
                TxFormValueRow(title: "转出账户", value: accountText(form.accountID), placeholder: "请选择账户")
            }
            .accessibilityIdentifier("recurringEditor.account")
            NavigationLink {
                TxAccountPickerView(selection: $form.targetAccountID, title: "选择转入账户", currencyFilter: nil)
            } label: {
                TxFormValueRow(title: "转入账户", value: accountText(form.targetAccountID), placeholder: "请选择账户")
            }
            .accessibilityIdentifier("recurringEditor.targetAccount")
            if form.accountID != nil, form.targetAccountID != nil {
                if isSameCurrencyTransfer {
                    Text("同币种转账：转入金额自动等于转出金额。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    requiredAmountField(
                        title: "转入金额",
                        text: $form.targetAmountText,
                        currency: transferTargetCurrency ?? store.settings.defaultCurrencyCode,
                        identifier: "recurringEditor.targetAmount"
                    )
                }
            } else {
                Text("请先选择转出与转入账户；同币种两端相等，跨币种两端分别填写。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("转账金额与账户")
        } footer: {
            Text("周期转账必须填写两端金额（同币种相等；跨币种分别填写）；本金不计收入支出与预算。")
        }

        Section {
            Toggle("手续费（可选）", isOn: $form.feeEnabled)
                .accessibilityIdentifier("recurringEditor.feeToggle")
            if form.feeEnabled {
                NavigationLink {
                    TxAccountPickerView(selection: $form.feeAccountID, title: "选择手续费账户", currencyFilter: nil)
                } label: {
                    TxFormValueRow(title: "手续费账户", value: accountText(form.feeAccountID), placeholder: "默认：转出账户")
                }
                .accessibilityIdentifier("recurringEditor.feeAccount")
                requiredAmountField(
                    title: "手续费金额",
                    text: $form.feeAmountText,
                    currency: feeCurrency,
                    identifier: "recurringEditor.feeAmount"
                )
                NavigationLink {
                    TxCategoryPickerView(selection: $form.feeCategoryID, direction: .expense, title: "选择手续费分类")
                } label: {
                    TxFormValueRow(title: "手续费分类", value: feeCategoryName, placeholder: "默认：支出 / 未分类")
                }
                .accessibilityIdentifier("recurringEditor.feeCategory")
                TextField("手续费备注（可选）", text: $form.feeNote)
                    .accessibilityIdentifier("recurringEditor.feeNote")
            }
        } header: {
            Text("手续费（可选）")
        } footer: {
            Text("开启手续费后金额必填；手续费作为独立支出分配计入支出与预算。")
        }
    }

    // MARK: - Schedule

    private var scheduleSection: some View {
        Section {
            Picker("频率", selection: $form.frequency) {
                ForEach(RecurrenceUnit.allCases, id: \.self) { unit in
                    Text("每\(unit.title)").tag(unit)
                }
            }
            .accessibilityIdentifier("recurringEditor.frequency")

            Stepper(value: $form.interval, in: 1...999) {
                HStack {
                    Text("间隔")
                    Spacer()
                    Text("每 \(form.interval) \(form.frequency.title)")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("recurringEditor.intervalValue")
                }
            }
            .accessibilityIdentifier("recurringEditor.interval")

            DatePicker(
                "首次 / 锚点时间",
                selection: $form.anchorDate,
                displayedComponents: [.date, .hourAndMinute]
            )
            .environment(\.timeZone, TimeZone(identifier: form.timeZoneID) ?? store.calendar.timeZone)
            .accessibilityIdentifier("recurringEditor.anchorDate")

            NavigationLink {
                TxTimeZonePickerView(timeZoneID: $form.timeZoneID)
            } label: {
                TxFormValueRow(
                    title: "固定时区",
                    value: TxFormat.timeZoneTitle(form.timeZoneID),
                    placeholder: "请选择时区"
                )
            }
            .accessibilityIdentifier("recurringEditor.timeZone")
            Text("锚点与下次日期按固定时区 \(form.timeZoneID) 的本地时刻计算；月末不足日夹取到该月最后一天，之后恢复原锚点日（如每月 31 日）。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("设置结束日期（含）", isOn: Binding(
                get: { form.hasEndDate },
                set: { newValue in
                    form.hasEndDate = newValue
                    if newValue && form.endDate < form.anchorDate { form.endDate = form.anchorDate }
                }
            ))
            .accessibilityIdentifier("recurringEditor.hasEndDate")

            if form.hasEndDate {
                DatePicker(
                    "结束时间（含）",
                    selection: Binding(
                        get: { max(form.endDate, form.anchorDate) },
                        set: { form.endDate = max($0, form.anchorDate) }
                    ),
                    in: form.anchorDate...,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .environment(\.timeZone, TimeZone(identifier: form.timeZoneID) ?? store.calendar.timeZone)
                .accessibilityIdentifier("recurringEditor.endDate")
                Text("结束时间不得早于锚点时间；该时刻之后不再产生新实例。留空表示长期有效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("周期与时间")
        } footer: {
            Text("仅当日历时间到达已到期实例时才会补算；不会生成未来未到期的交易。保存修改后旧 occurrence key 不再变化，新 key 从未来实例开始。")
        }
        .onChange(of: form.anchorDate) { _, newValue in
            if form.endDate < newValue { form.endDate = newValue }
        }
    }

    // MARK: - Fields & helpers

    private var allocationCurrency: String {
        TxEditorMath.accountCurrency(form.accountID, store: store) ?? store.settings.defaultCurrencyCode
    }

    private var transferSourceCurrency: String? {
        TxEditorMath.accountCurrency(form.accountID, store: store)
    }

    private var transferTargetCurrency: String? {
        TxEditorMath.accountCurrency(form.targetAccountID, store: store)
    }

    private var isSameCurrencyTransfer: Bool {
        guard let s = transferSourceCurrency, let t = transferTargetCurrency else { return false }
        return s == t
    }

    private var feeCurrency: String {
        TxEditorMath.accountCurrency(form.feeAccountID ?? form.accountID, store: store)
            ?? transferSourceCurrency
            ?? store.settings.defaultCurrencyCode
    }

    private var feeCategoryName: String? {
        guard let id = form.feeCategoryID, store.projection.categoriesByID[id] != nil else { return nil }
        return TxPresentation.categoryPath(id, store: store)
    }

    private var tagSummary: String? {
        let names = form.tagIDs.compactMap { store.projection.tagsByID[$0]?.name }
        guard !names.isEmpty else { return nil }
        return names.count <= 2 ? names.joined(separator: "、") : "\(names.count) 个标签"
    }

    private func accountText(_ id: UUID?) -> String? {
        guard let id, let account = store.projection.accountsByID[id] else { return nil }
        var parts = [account.name, account.currencyCode]
        if account.isArchived { parts.append("已归档") }
        return parts.joined(separator: " · ")
    }

    private func rowCategoryName(_ row: TxCategoryRow) -> String? {
        guard let id = row.categoryID else { return nil }
        guard store.projection.categoriesByID[id] != nil else { return "已不存在的分类" }
        return TxPresentation.categoryPath(id, store: store)
    }

    private var amountBinding: Binding<String> {
        Binding(
            get: { form.amountText },
            set: { setAmountText($0) }
        )
    }

    private func requiredAmountField(title: String, text: Binding<String>, currency: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                Spacer(minLength: 6)
                Text(currency)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("0.00", text: text)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .font(.title3.weight(.semibold))
                    .frame(minWidth: 104, maxWidth: 164)
                    .accessibilityIdentifier(identifier)
            }
            TxInlineFieldError(message: inlineAmountError(text: text.wrappedValue, currency: currency))
        }
    }

    private func inlineAmountError(text: String, currency: String) -> String? {
        let trimmed = TxFormat.trimmed(text)
        guard !trimmed.isEmpty else { return nil }
        do {
            _ = try MoneyParser.parse(trimmed, currencyCode: currency, allowNegative: false, allowZero: false)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func inlineRowError(_ row: TxCategoryRow) -> String? {
        if row.categoryID == nil, !TxFormat.trimmed(row.amountText).isEmpty {
            return "请为这条明细选择分类"
        }
        let trimmed = TxFormat.trimmed(row.amountText)
        guard !trimmed.isEmpty else { return nil }
        do {
            _ = try MoneyParser.parse(trimmed, currencyCode: allocationCurrency, allowNegative: false, allowZero: false)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Load

    private func loadIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        isPreparing = true
        defer { isPreparing = false }
        var next = RecurringEditorForm()
        next.anchorDate = store.now()
        next.endDate = store.now()
        next.timeZoneID = store.settings.reportingTimeZoneID
        next.accountID = store.selectableAccounts().first(where: { $0.currencyCode == store.settings.defaultCurrencyCode })?.id
            ?? store.selectableAccounts().first?.id
        next.categoryRows = [TxCategoryRow(categoryID: defaultCategoryID(kind: .expense), amountText: "", note: "")]

        if let ruleID {
            guard let rule = store.projection.recurringRules.first(where: { $0.id == ruleID }) else {
                blockedMessage = "找不到该周期规则，可能已被删除。"
                return
            }
            editingRule = rule
            next.name = rule.name
            next.isEnabled = rule.isEnabled
            next.mode = rule.mode
            next.frequency = rule.frequency
            next.interval = rule.interval
            next.anchorDate = rule.anchorDate
            next.timeZoneID = rule.timeZoneID
            next.hasEndDate = rule.endDate != nil
            next.endDate = rule.endDate ?? rule.anchorDate
            applyDraft(rule.templateSnapshot, to: &next)
        }
        form = next
        initialForm = next
    }

    private func applyDraft(_ draft: TransactionDraft, to form: inout RecurringEditorForm) {
        let safeKind: TransactionKind = kinds.contains(draft.kind) ? draft.kind : .expense
        form.kind = safeKind
        form.note = draft.note ?? ""
        form.tagIDs = draft.tagIDs
        form.counterpartyID = draft.counterpartyID
        form.accountID = draft.accountID
        form.targetAccountID = draft.targetAccountID
        let currency = draftCurrency(draft)
        form.amountText = draft.amountMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: currency) } ?? ""
        if let targetID = draft.targetAccountID, let targetCurrency = store.projection.accountsByID[targetID]?.currencyCode {
            form.targetAmountText = draft.targetAmountMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: targetCurrency) } ?? ""
        } else {
            form.targetAmountText = ""
        }
        if draft.allocations.isEmpty {
            form.categoryRows = [TxCategoryRow(categoryID: defaultCategoryID(kind: safeKind), amountText: "", note: "")]
        } else {
            form.categoryRows = draft.allocations.map { item in
                TxCategoryRow(
                    categoryID: item.categoryID,
                    amountText: item.amountMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: currency) } ?? "",
                    note: item.note ?? ""
                )
            }
        }
        if let fee = draft.fee {
            form.feeEnabled = true
            form.feeAccountID = fee.accountID
            form.feeCategoryID = fee.categoryID
            let feeCurrency = fee.accountID.flatMap { store.projection.accountsByID[$0]?.currencyCode } ?? currency
            form.feeAmountText = fee.amountMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: feeCurrency) } ?? ""
            form.feeNote = fee.note ?? ""
        } else {
            form.feeEnabled = false
            form.feeAmountText = ""
            form.feeAccountID = nil
            form.feeCategoryID = nil
            form.feeNote = ""
        }
        form.lastAutoAllocationText = form.categoryRows.count == 1 ? form.categoryRows[0].amountText : ""
    }

    private func draftCurrency(_ draft: TransactionDraft) -> String {
        if let id = draft.accountID, let account = store.projection.accountsByID[id] { return account.currencyCode }
        return store.settings.defaultCurrencyCode
    }

    private func defaultCategoryID(kind: TransactionKind) -> UUID? {
        let direction: CategoryDirection = kind == .income ? .income : .expense
        let system: UUID = kind == .income ? LedgerBootstrap.incomeUnclassifiedCategoryID : LedgerBootstrap.expenseUnclassifiedCategoryID
        if let category = store.projection.categoriesByID[system], !category.archived, category.direction == direction {
            return system
        }
        return store.projection.categories
            .filter { $0.direction == direction && !$0.archived }
            .sorted { $0.sortOrder < $1.sortOrder }
            .first?.id
    }

    private func loadTemplate(_ template: TransactionTemplate) {
        do {
            let draft = try store.draftForUsingTemplate(id: template.id)
            var next = form
            applyDraft(draft, to: &next)
            if TxFormat.trimmed(next.name).isEmpty { next.name = template.name }
            if next.kind == .transfer, next.targetAccountID == nil || next.targetAccountID == next.accountID {
                next.targetAccountID = store.selectableAccounts().first(where: { $0.id != next.accountID })?.id
            }
            if next.categoryRows.isEmpty {
                next.categoryRows = [TxCategoryRow(categoryID: defaultCategoryID(kind: next.kind), amountText: "", note: "")]
            }
            form = next
            loadedTemplateName = template.name
            errorMessage = nil
        } catch {
            errorMessage = "无法载入模板：\(error.localizedDescription)"
        }
    }

    // MARK: - Mutations

    private func setKind(_ newKind: TransactionKind) {
        guard newKind != form.kind else { return }
        form.kind = newKind
        switch newKind {
        case .expense, .income:
            let direction: CategoryDirection = newKind == .income ? .income : .expense
            let valid = form.categoryRows.compactMap(\.categoryID).first { id in
                guard let category = store.projection.categoriesByID[id] else { return false }
                return category.direction == direction && !category.archived
            }
            let keepAmount = form.categoryRows.first?.amountText ?? ""
            form.categoryRows = [TxCategoryRow(categoryID: valid ?? defaultCategoryID(kind: newKind), amountText: keepAmount, note: "")]
            form.lastAutoAllocationText = keepAmount
        case .transfer:
            if form.targetAccountID == nil || form.targetAccountID == form.accountID {
                form.targetAccountID = store.selectableAccounts().first(where: { $0.id != form.accountID })?.id
            }
            form.feeEnabled = false
        default:
            break
        }
    }

    private func setAmountText(_ newValue: String) {
        form.amountText = newValue
        if form.kind == .expense || form.kind == .income {
            if form.categoryRows.count == 1 {
                let current = TxFormat.trimmed(form.categoryRows[0].amountText)
                if current.isEmpty || current == form.lastAutoAllocationText || form.lastAutoAllocationText.isEmpty {
                    form.categoryRows[0].amountText = newValue
                }
                form.lastAutoAllocationText = newValue
            }
        }
    }

    private func setRowAmount(id: UUID, _ value: String) {
        guard let index = form.categoryRows.firstIndex(where: { $0.id == id }) else { return }
        form.categoryRows[index].amountText = value
    }

    private func addCategoryRow() {
        if form.categoryRows.count == 1 {
            let current = TxFormat.trimmed(form.categoryRows[0].amountText)
            if current.isEmpty || current == form.lastAutoAllocationText {
                let total = TxFormat.trimmed(form.amountText)
                form.categoryRows[0].amountText = total
                form.lastAutoAllocationText = total
            }
        }
        form.categoryRows.append(TxCategoryRow(categoryID: nil, amountText: "", note: ""))
    }

    private func removeCategoryRow(_ id: UUID) {
        guard form.categoryRows.count > 1 else { return }
        form.categoryRows.removeAll { $0.id == id }
        if form.categoryRows.count == 1 {
            let total = TxFormat.trimmed(form.amountText)
            if !total.isEmpty {
                form.categoryRows[0].amountText = total
                form.lastAutoAllocationText = total
            }
        }
    }

    // MARK: - Actions

    private func requestCancel() {
        if hasChanges {
            showCancelConfirm = true
        } else {
            dismiss()
        }
    }

    private func save() {
        guard !isSaving else { return }
        errorMessage = nil
        let name = TxFormat.trimmed(form.name)
        guard !name.isEmpty else {
            errorMessage = "请填写周期规则名称"
            return
        }
        guard form.interval >= 1 else {
            errorMessage = "周期间隔必须至少为 1"
            return
        }
        guard TimeZone(identifier: form.timeZoneID) != nil else {
            errorMessage = "无法识别所选固定时区，请重新选择"
            return
        }
        var endDate: Date?
        if form.hasEndDate {
            guard form.endDate >= form.anchorDate else {
                errorMessage = "周期结束时间不能早于锚点时间"
                return
            }
            endDate = form.endDate
        }
        let snapshot: TransactionDraft
        do {
            snapshot = try RecurringEditorBuilder.snapshot(from: form, store: store)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        isSaving = true
        Task {
            do {
                let saved: RecurringRule
                if let existing = editingRule {
                    var updated = existing
                    updated.name = name
                    updated.templateSnapshot = snapshot
                    updated.frequency = form.frequency
                    updated.interval = form.interval
                    updated.anchorDate = form.anchorDate
                    updated.timeZoneID = form.timeZoneID
                    updated.endDate = endDate
                    updated.mode = form.mode
                    updated.isEnabled = form.isEnabled
                    saved = try await store.updateRecurringRule(updated)
                } else {
                    let rule = RecurringRule(
                        name: name,
                        templateSnapshot: snapshot,
                        frequency: form.frequency,
                        interval: form.interval,
                        anchorDate: form.anchorDate,
                        timeZoneID: form.timeZoneID,
                        endDate: endDate,
                        mode: form.mode,
                        isEnabled: form.isEnabled
                    )
                    saved = try await store.createRecurringRule(rule)
                }
                var summaries: [RecurringRunSummary] = []
                do {
                    summaries = try await store.processRecurringDue(ruleID: saved.id)
                } catch {
                    summaries = [
                        RecurringRunSummary(
                            ruleID: saved.id,
                            ruleName: saved.name,
                            errorCount: 1,
                            messages: ["规则已保存，但立即补算失败：\(error.localizedDescription)"]
                        )
                    ]
                }
                isSaving = false
                onProcessed(summaries)
                dismiss()
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Time zone picker

struct TxTimeZonePickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var timeZoneID: String
    @State private var searchText = ""

    private var allIdentifiers: [String] {
        TimeZone.knownTimeZoneIdentifiers.sorted()
    }

    private var filtered: [String] {
        let query = TxFormat.trimmed(searchText).lowercased()
        guard !query.isEmpty else { return allIdentifiers }
        return allIdentifiers.filter { id in
            id.lowercased().contains(query)
                || (TimeZone(identifier: id)?.localizedName(for: .standard, locale: Locale(identifier: "zh_CN")) ?? "").lowercased().contains(query)
        }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("搜索时区（如 Asia/Shanghai、上海）", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("timeZonePicker.search")
                }
            }
            Section {
                if filtered.isEmpty {
                    Text("没有匹配的时区")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filtered.prefix(120), id: \.self) { id in
                        Button {
                            timeZoneID = id
                            dismiss()
                        } label: {
                            TxSelectionRow(
                                title: id,
                                subtitle: TxFormat.timeZoneTitle(id),
                                selected: timeZoneID == id
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("timeZonePicker.row.\(id)")
                    }
                }
            } footer: {
                if filtered.count > 120 {
                    Text("共 \(filtered.count) 个时区，仅显示前 120 个；请输入关键词缩小范围。")
                } else {
                    Text("周期规则会按固定时区计算锚点与下次日期，不受设备时区变化影响。")
                }
            }
        }
        .navigationTitle("选择固定时区")
        .navigationBarTitleDisplayMode(.inline)
    }
}
