import SwiftUI
import LedgerCore

// MARK: - Form + builder

struct TemplateEditorForm: Equatable {
    var name: String = ""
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
    var lastAutoAllocationText: String = ""
}

@MainActor
enum TemplateEditorBuilder {
    static func draft(from form: TemplateEditorForm, store: LedgerStore, existing: TransactionTemplate?) throws -> TransactionDraft {
        let kinds: [TransactionKind] = [.expense, .income, .transfer]
        guard kinds.contains(form.kind) else { throw TxEditorError("模板仅支持收入、支出与转账") }
        var draft = TransactionDraft(kind: form.kind, occurredAt: store.now())
        draft.eventTimeZoneID = store.settings.reportingTimeZoneID
        let trimmedNote = TxFormat.trimmed(form.note)
        draft.note = trimmedNote.isEmpty ? nil : trimmedNote
        draft.tagIDs = form.tagIDs
        draft.counterpartyID = form.counterpartyID
        draft.source = .manual
        draft.templateID = nil

        switch form.kind {
        case .expense, .income:
            guard let accountID = form.accountID else { throw TxEditorError("请选择模板账户") }
            let currency = store.projection.accountsByID[accountID]?.currencyCode ?? store.settings.defaultCurrencyCode
            let total = try parseOptionalPositive(form.amountText, currency: currency, label: "模板")
            let direction: CategoryDirection = form.kind == .income ? .income : .expense
            let rows = form.categoryRows
            guard !rows.isEmpty else { throw TxEditorError("请至少添加一条\(direction.title)分类明细") }
            var allocations: [AllocationDraft] = []
            var sum: Int64 = 0
            var allAmountsPresent = true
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
                let amount = try parseOptionalPositive(row.amountText, currency: currency, label: "分类“\(category.name)”的")
                if let amount {
                    do { sum = try MoneyMath.add(sum, amount) } catch { throw TxEditorError("分类明细金额合计超出可表示范围") }
                } else {
                    allAmountsPresent = false
                }
                let trimmedRowNote = TxFormat.trimmed(row.note)
                allocations.append(AllocationDraft(categoryID: categoryID, amountMinor: amount, note: trimmedRowNote.isEmpty ? nil : trimmedRowNote))
            }
            if let total, allAmountsPresent, sum != total {
                throw TxEditorError("分类明细金额合计与模板金额不一致；请调整至精确相等，或将模板金额留空由使用时填写")
            }
            draft.amountMinor = total
            draft.accountID = accountID
            draft.allocations = allocations

        case .transfer:
            guard let sourceID = form.accountID else { throw TxEditorError("请选择转出账户") }
            guard let targetID = form.targetAccountID else { throw TxEditorError("请选择转入账户") }
            guard sourceID != targetID else { throw TxEditorError("转出账户与转入账户不能相同") }
            let sourceCurrency = store.projection.accountsByID[sourceID]?.currencyCode ?? store.settings.defaultCurrencyCode
            let targetCurrency = store.projection.accountsByID[targetID]?.currencyCode ?? store.settings.defaultCurrencyCode
            let sourceAmount = try parseOptionalPositive(form.amountText, currency: sourceCurrency, label: "转出")
            let targetAmount: Int64?
            if sourceCurrency == targetCurrency {
                targetAmount = sourceAmount
            } else {
                targetAmount = try parseOptionalPositive(form.targetAmountText, currency: targetCurrency, label: "转入")
            }
            draft.amountMinor = sourceAmount
            draft.accountID = sourceID
            draft.targetAccountID = targetID
            draft.targetAmountMinor = targetAmount
            if form.feeEnabled {
                let feeAccountID = form.feeAccountID ?? sourceID
                let feeCurrency = store.projection.accountsByID[feeAccountID]?.currencyCode ?? sourceCurrency
                let feeAmount = try parseOptionalPositive(form.feeAmountText, currency: feeCurrency, label: "手续费")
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
            throw TxEditorError("模板仅支持收入、支出与转账")
        }
        return draft
    }

    private static func parseOptionalPositive(_ raw: String, currency: String, label: String) throws -> Int64? {
        let text = TxFormat.trimmed(raw)
        guard !text.isEmpty else { return nil }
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

// MARK: - Editor view

struct TemplateEditorSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let templateID: UUID?

    init(templateID: UUID? = nil) {
        self.templateID = templateID
    }

    @State private var form = TemplateEditorForm()
    @State private var initialForm: TemplateEditorForm?
    @State private var editingTemplate: TransactionTemplate?
    @State private var isPreparing = true
    @State private var didLoad = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var blockedMessage: String?
    @State private var showCancelConfirm = false

    private let kinds: [TransactionKind] = [.expense, .income, .transfer]

    var body: some View {
        NavigationStack {
            Group {
                if isPreparing {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在准备模板…")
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
            .navigationTitle(templateID == nil ? "新建模板" : "编辑模板")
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
                .accessibilityIdentifier("templateEditor.cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
            if isSaving {
                ProgressView()
                    .accessibilityLabel("正在保存")
            } else {
                Button("保存") { save() }
                    .fontWeight(.semibold)
                    .disabled(isPreparing || blockedMessage != nil)
                    .accessibilityIdentifier("templateEditor.save")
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
                        .accessibilityIdentifier("templateEditor.errorBanner")
                }
            }

            Section {
                TextField("模板名称（如：午餐、房租）", text: $form.name)
                    .accessibilityIdentifier("templateEditor.name")
                if let existing = editingTemplate, existing.archived {
                    Text("该模板当前已停用；保存后仍保持停用状态，可在模板列表重新启用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("名称")
            } footer: {
                Text("名称必填且不能与其它模板重复（忽略大小写）。模板仅保存预填字段，使用时仍须用户在表单中确认保存，不会自动入账。")
            }

            Section {
                Picker("交易类型", selection: Binding(
                    get: { form.kind },
                    set: { setKind($0) }
                )) {
                    ForEach(kinds, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .accessibilityIdentifier("templateEditor.kind")
            } header: {
                Text("类型")
            } footer: {
                Text("快速记账模板仅支持收入、支出与转账；周期规则、分账、校准等请使用对应入口。")
            }

            switch form.kind {
            case .expense, .income:
                expenseIncomeSections
            case .transfer:
                transferSections
            default:
                EmptyView()
            }

            Section {
                NavigationLink {
                    TxTagPickerView(selection: $form.tagIDs)
                } label: {
                    TxFormValueRow(title: "标签", value: tagSummary, placeholder: "未选择标签")
                }
                .accessibilityIdentifier("templateEditor.tags")
                NavigationLink {
                    TxCounterpartyPickerView(selection: $form.counterpartyID, preferredKind: nil)
                } label: {
                    TxFormValueRow(
                        title: "商家 / 交易对象",
                        value: form.counterpartyID.map { TxPresentation.counterpartyName($0, store: store) },
                        placeholder: "未选择（可选）"
                    )
                }
                .accessibilityIdentifier("templateEditor.counterparty")
                TextField("备注（可选）", text: $form.note, axis: .vertical)
                    .lineLimit(1...4)
                    .accessibilityIdentifier("templateEditor.note")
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
                            Text("保存中…")
                        } else {
                            Label(templateID == nil ? "保存模板" : "保存修改", systemImage: "checkmark.circle.fill")
                        }
                        Spacer()
                    }
                    .font(.headline)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving || isPreparing)
                .accessibilityIdentifier("templateEditor.saveBottom")
                Text("金额、分类金额与转入金额均可留空，使用时由表单提示补充；引用已归档/不存在的账户、分类、标签或商家时保存会被拒绝并说明原因，绝不静默替换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var expenseIncomeSections: some View {
        Section {
            optionalAmountField(
                title: "金额（可留空）",
                text: $form.amountText,
                currency: allocationCurrency,
                identifier: "templateEditor.amount"
            )
            NavigationLink {
                TxAccountPickerView(selection: $form.accountID, title: "选择模板账户", currencyFilter: nil)
            } label: {
                TxFormValueRow(title: "账户", value: accountText(form.accountID), placeholder: "请选择账户")
            }
            .accessibilityIdentifier("templateEditor.account")
        } header: {
            Text(form.kind == .income ? "收入金额与账户" : "支出金额与账户")
        } footer: {
            Text("金额留空表示使用时再填写；填写金额时必须是大于 0 的 \(allocationCurrency) 金额。")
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
                            TxFormValueRow(
                                title: "分类",
                                value: rowCategoryName(row),
                                placeholder: "选择分类"
                            )
                        }
                        .accessibilityIdentifier("templateEditor.allocation.category.\(row.id.uuidString)")
                        TextField("金额（可空）", text: Binding(
                            get: { row.amountText },
                            set: { setRowAmount(id: row.id, $0) }
                        ))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 100)
                        .accessibilityIdentifier("templateEditor.allocation.amount.\(row.id.uuidString)")
                        if form.categoryRows.count > 1 {
                            Button(role: .destructive) {
                                removeCategoryRow(row.id)
                            } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("移除分类明细")
                            .accessibilityIdentifier("templateEditor.removeAllocation.\(row.id.uuidString)")
                        }
                    }
                    TextField("分类备注（可选）", text: $row.note)
                        .font(.caption)
                        .accessibilityIdentifier("templateEditor.allocation.note.\(row.id.uuidString)")
                    TxInlineFieldError(message: inlineRowError(row))
                }
                .padding(.vertical, 2)
            }
            Button {
                form.categoryRows.append(TxCategoryRow(categoryID: nil, amountText: "", note: ""))
            } label: {
                Label("添加分类明细", systemImage: "plus.circle")
            }
            .accessibilityIdentifier("templateEditor.addAllocation")
            allocationHint
        } header: {
            Text("分类明细")
        } footer: {
            Text("至少选择一个\(form.kind == .income ? "收入" : "支出")分类；分类金额可留空，全部填写且模板金额也填写时必须精确合计相等。")
        }
    }

    @ViewBuilder
    private var allocationHint: some View {
        let calc = allocationCalculation
        if let error = calc.error {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
        } else if let total = calc.total, calc.allAmountsPresent {
            HStack {
                Text("分类合计")
                Spacer()
                TxAmountText(minor: calc.sum, currencyCode: allocationCurrency, font: .subheadline, weight: .semibold)
            }
            HStack {
                Text(calc.matches ? "与模板金额一致" : "与模板金额不一致")
                    .font(.caption)
                    .foregroundStyle(calc.matches ? Color.secondary : Color.orange)
                Spacer()
                if !calc.matches {
                    Text("差额 \(TxFormat.money(calc.sum - total, allocationCurrency, hidden: services.isAmountHidden, showSign: true))")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } else if calc.amountRows > 0 {
            Text("模板金额或部分分类金额留空：使用时由表单提示补全，并校验精确合计。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var transferSections: some View {
        Section {
            optionalAmountField(
                title: "转出金额（可留空）",
                text: $form.amountText,
                currency: transferSourceCurrency ?? store.settings.defaultCurrencyCode,
                identifier: "templateEditor.amount"
            )
            NavigationLink {
                TxAccountPickerView(selection: $form.accountID, title: "选择转出账户", currencyFilter: nil)
            } label: {
                TxFormValueRow(title: "转出账户", value: accountText(form.accountID), placeholder: "请选择账户")
            }
            .accessibilityIdentifier("templateEditor.account")
            NavigationLink {
                TxAccountPickerView(selection: $form.targetAccountID, title: "选择转入账户", currencyFilter: nil)
            } label: {
                TxFormValueRow(title: "转入账户", value: accountText(form.targetAccountID), placeholder: "请选择账户")
            }
            .accessibilityIdentifier("templateEditor.targetAccount")
            if form.accountID != nil, form.targetAccountID != nil {
                if isSameCurrencyTransfer {
                    Text("同币种转账：转入金额与转出金额相等（可留空，使用时填写）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    optionalAmountField(
                        title: "转入金额（可留空）",
                        text: $form.targetAmountText,
                        currency: transferTargetCurrency ?? store.settings.defaultCurrencyCode,
                        identifier: "templateEditor.targetAmount"
                    )
                }
            }
        } header: {
            Text("转账金额与账户")
        } footer: {
            Text("转出与转入账户不能相同；同币种两端金额必须相等，跨币种两端分别填写。金额留空表示使用时填写。")
        }

        Section {
            Toggle("手续费（可选）", isOn: $form.feeEnabled)
                .accessibilityIdentifier("templateEditor.feeToggle")
            if form.feeEnabled {
                NavigationLink {
                    TxAccountPickerView(selection: $form.feeAccountID, title: "选择手续费账户", currencyFilter: nil)
                } label: {
                    TxFormValueRow(title: "手续费账户", value: accountText(form.feeAccountID), placeholder: "默认：转出账户")
                }
                .accessibilityIdentifier("templateEditor.feeAccount")
                optionalAmountField(
                    title: "手续费金额（可留空）",
                    text: $form.feeAmountText,
                    currency: feeCurrency,
                    identifier: "templateEditor.feeAmount"
                )
                NavigationLink {
                    TxCategoryPickerView(selection: $form.feeCategoryID, direction: .expense, title: "选择手续费分类")
                } label: {
                    TxFormValueRow(title: "手续费分类", value: feeCategoryName, placeholder: "默认：支出 / 未分类")
                }
                .accessibilityIdentifier("templateEditor.feeCategory")
                TextField("手续费备注（可选）", text: $form.feeNote)
                    .accessibilityIdentifier("templateEditor.feeNote")
            }
        } header: {
            Text("手续费（可选）")
        } footer: {
            Text("手续费是同一笔转账中的独立支出分配，仅手续费计入支出与预算。")
        }
    }

    // MARK: - Fields & derived values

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

    private func optionalAmountField(title: String, text: Binding<String>, currency: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                Spacer(minLength: 6)
                Text(currency)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("留空", text: text)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .font(.title3.weight(.semibold))
                    .frame(minWidth: 104, maxWidth: 164)
                    .accessibilityIdentifier(identifier)
            }
            TxInlineFieldError(message: inlineAmountError(text.wrappedValue, currency: currency))
        }
    }

    private func inlineAmountError(_ text: String, currency: String) -> String? {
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

    private struct AllocationCalculation {
        var total: Int64?
        var sum: Int64 = 0
        var amountRows: Int = 0
        var allAmountsPresent: Bool = true
        var matches: Bool = false
        var error: String?
    }

    private var allocationCalculation: AllocationCalculation {
        var calc = AllocationCalculation()
        let currency = allocationCurrency
        if let total = try? MoneyParser.parse(TxFormat.trimmed(form.amountText), currencyCode: currency, allowNegative: false, allowZero: false) {
            calc.total = total
        } else if !TxFormat.trimmed(form.amountText).isEmpty {
            calc.error = "模板金额格式有误：\(inlineAmountError(form.amountText, currency: currency) ?? "无法解析")"
        }
        for row in form.categoryRows {
            let trimmed = TxFormat.trimmed(row.amountText)
            guard !trimmed.isEmpty else {
                calc.allAmountsPresent = false
                continue
            }
            do {
                let value = try MoneyParser.parse(trimmed, currencyCode: currency, allowNegative: false, allowZero: false)
                calc.sum = calc.sum &+ value
                calc.amountRows += 1
            } catch {
                calc.error = "分类金额格式有误：\(error.localizedDescription)"
                return calc
            }
        }
        if let total = calc.total {
            calc.matches = calc.allAmountsPresent && calc.sum == total
        }
        return calc
    }

    // MARK: - Load

    private func loadIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        isPreparing = true
        defer { isPreparing = false }
        var next = TemplateEditorForm()
        next.kind = .expense
        if let templateID {
            guard let template = store.projection.templates.first(where: { $0.id == templateID }) else {
                blockedMessage = "找不到该模板，可能已被删除。"
                return
            }
            editingTemplate = template
            next = form(from: template)
        } else {
            next.accountID = store.selectableAccounts().first(where: { $0.currencyCode == store.settings.defaultCurrencyCode })?.id
                ?? store.selectableAccounts().first?.id
            next.categoryRows = [TxCategoryRow(categoryID: defaultCategoryID(kind: .expense), amountText: "", note: "")]
        }
        form = next
        initialForm = next
    }

    private func form(from template: TransactionTemplate) -> TemplateEditorForm {
        var result = TemplateEditorForm()
        result.name = template.name
        let draft = template.defaultDraft
        result.kind = [.expense, .income, .transfer].contains(draft.kind) ? draft.kind : .expense
        result.accountID = draft.accountID
        result.targetAccountID = draft.targetAccountID
        result.tagIDs = draft.tagIDs
        result.counterpartyID = draft.counterpartyID
        result.note = draft.note ?? ""
        let currency = draftCurrency(draft)
        result.amountText = draft.amountMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: currency) } ?? ""
        if let targetID = draft.targetAccountID, let targetCurrency = store.projection.accountsByID[targetID]?.currencyCode {
            result.targetAmountText = draft.targetAmountMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: targetCurrency) } ?? ""
        }
        if draft.allocations.isEmpty {
            result.categoryRows = [TxCategoryRow(categoryID: defaultCategoryID(kind: result.kind), amountText: "", note: "")]
        } else {
            result.categoryRows = draft.allocations.map { item in
                TxCategoryRow(
                    categoryID: item.categoryID,
                    amountText: item.amountMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: currency) } ?? "",
                    note: item.note ?? ""
                )
            }
        }
        if let fee = draft.fee {
            result.feeEnabled = true
            result.feeAccountID = fee.accountID
            result.feeCategoryID = fee.categoryID
            let feeCurrency = fee.accountID.flatMap { store.projection.accountsByID[$0]?.currencyCode } ?? currency
            result.feeAmountText = fee.amountMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: feeCurrency) } ?? ""
            result.feeNote = fee.note ?? ""
        }
        return result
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

    // MARK: - Mutations

    private func setKind(_ newKind: TransactionKind) {
        guard newKind != form.kind else { return }
        form.kind = newKind
        if form.accountID == nil {
            form.accountID = store.selectableAccounts().first(where: { $0.currencyCode == store.settings.defaultCurrencyCode })?.id
                ?? store.selectableAccounts().first?.id
        }
        switch newKind {
        case .transfer:
            if form.targetAccountID == nil || form.targetAccountID == form.accountID {
                form.targetAccountID = store.selectableAccounts().first(where: { $0.id != form.accountID })?.id
            }
            form.feeEnabled = false
        case .expense, .income:
            let direction: CategoryDirection = newKind == .income ? .income : .expense
            let valid = form.categoryRows.compactMap(\.categoryID).first { id in
                guard let category = store.projection.categoriesByID[id] else { return false }
                return category.direction == direction && !category.archived
            }
            let keepAmount = form.categoryRows.first?.amountText ?? ""
            form.categoryRows = [TxCategoryRow(categoryID: valid ?? defaultCategoryID(kind: newKind), amountText: keepAmount, note: "")]
        default:
            break
        }
    }

    private func setRowAmount(id: UUID, _ value: String) {
        guard let index = form.categoryRows.firstIndex(where: { $0.id == id }) else { return }
        form.categoryRows[index].amountText = value
    }

    private func removeCategoryRow(_ id: UUID) {
        guard form.categoryRows.count > 1 else { return }
        form.categoryRows.removeAll { $0.id == id }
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
            errorMessage = "请填写模板名称"
            return
        }
        let draft: TransactionDraft
        do {
            draft = try TemplateEditorBuilder.draft(from: form, store: store, existing: editingTemplate)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        isSaving = true
        Task {
            do {
                if let existing = editingTemplate {
                    var updated = existing
                    updated.name = name
                    updated.defaultDraft = draft
                    _ = try await store.updateTemplate(updated)
                } else {
                    let template = TransactionTemplate(name: name, defaultDraft: draft)
                    _ = try await store.createTemplate(template)
                }
                isSaving = false
                dismiss()
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
