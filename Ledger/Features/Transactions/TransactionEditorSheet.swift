import SwiftUI
import LedgerCore

/// 新增 / 编辑普通交易（支出、收入、转账、余额校准、个人分账）。
/// 自带 NavigationStack，作为 sheet 使用；保存成功 dismiss，失败保留全部输入并复用同一 requestID。
struct TransactionEditorSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let templateID: UUID?
    let existingTransactionID: UUID?
    let initialKind: TransactionKind?
    let initialAccountID: UUID?

    init(
        templateID: UUID? = nil,
        existingTransactionID: UUID? = nil,
        initialKind: TransactionKind? = nil,
        initialAccountID: UUID? = nil
    ) {
        self.templateID = templateID
        self.existingTransactionID = existingTransactionID
        self.initialKind = initialKind
        self.initialAccountID = initialAccountID
    }

    @State private var form = TxEditorForm()
    @State private var initialForm: TxEditorForm?
    @State private var requestID = UUID()
    @State private var isSaving = false
    @State private var isPreparing = true
    @State private var didLoad = false
    @State private var errorMessage: String?
    @State private var blockedMessage: String?
    @State private var blockedShowsTemplateButton = false
    @State private var editingExisting: TransactionAggregate?
    @State private var editableTemplateID: UUID?
    @State private var templateName: String?
    @State private var showCancelConfirm = false
    @State private var isTemplateManagerPresented = false
    @State private var showEqualSplit = false

    private let manualKinds: [TransactionKind] = [.expense, .income, .transfer, .adjustment, .sharedExpense]

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Group {
                if isPreparing {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在准备表单…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if blockedMessage != nil {
                    blockedState
                } else {
                    editorForm
                }
            }
            .navigationTitle(titleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { editorToolbar }
            .alert(
                "未能保存",
                isPresented: Binding(
                    get: { errorMessage != nil && blockedMessage == nil && isPreparing == false },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("好", role: .cancel) { errorMessage = nil }
            } message: {
                Text(TxFormat.privacySafe(errorMessage ?? "", hidden: services.isAmountHidden))
            }
            .confirmationDialog(
                "放弃未保存的修改？",
                isPresented: $showCancelConfirm,
                titleVisibility: .visible
            ) {
                Button("放弃修改", role: .destructive) { dismiss() }
                    .accessibilityIdentifier("transactionEditor.confirmDiscard")
                Button("继续编辑", role: .cancel) {}
            } message: {
                Text("关闭后本次填写的内容不会保存。")
            }
            .sheet(isPresented: $isTemplateManagerPresented) {
                templateManagerSheet
            }
            .sheet(isPresented: $showEqualSplit) {
                equalSplitSheet
            }
            .interactiveDismissDisabled(hasChanges || isSaving)
            .task { loadIfNeeded() }
        }
    }

    private var titleText: String {
        if existingTransactionID != nil { return "编辑交易" }
        if templateID != nil { return "模板记账" }
        return "记一笔"
    }

    private var hasChanges: Bool {
        guard let initialForm else { return false }
        return initialForm != form
    }

    private var templateManagerSheet: some View {
        NavigationStack {
            TemplatesView(allowsUse: false)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { isTemplateManagerPresented = false }
                            .accessibilityIdentifier("transactionEditor.templateManagerClose")
                    }
                }
        }
    }

    @ViewBuilder
    private var equalSplitSheet: some View {
        if let total = TxEditorMath.parsedPositive(form.amountText, currency: allocationCurrencyNow) {
            TxEqualSplitSheet(
                totalMinor: total,
                currency: allocationCurrencyNow,
                participantNames: participantNamesForSplit,
                payerKind: form.sharePayerKind
            ) { result in
                applyEqualSplit(result)
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("取消") { requestCancel() }
                .disabled(isSaving)
                .accessibilityIdentifier("transactionEditor.cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
            if isSaving {
                ProgressView()
                    .accessibilityLabel("正在保存")
            } else {
                Button("保存") { save() }
                    .fontWeight(.semibold)
                    .disabled(isPreparing || blockedMessage != nil)
                    .accessibilityIdentifier("transactionEditor.save")
            }
        }
    }

    // MARK: - Blocked state

    private var blockedState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TxErrorBanner(message: blockedMessage ?? "无法打开表单")
                    .accessibilityIdentifier("transactionEditor.blocked")
                Text(blockedShowsTemplateButton
                     ? "模板中的账户、分类、标签或商家可能已归档/删除。为避免错误替换，本次不会使用其他对象替代；请先在模板管理中修复模板，再回来重新使用。"
                     : "请返回账单或总览后重试。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if blockedShowsTemplateButton {
                    Button {
                        isTemplateManagerPresented = true
                    } label: {
                        Label("打开模板管理", systemImage: "square.on.square")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("transactionEditor.openTemplates")

                    Button {
                        retryLoad()
                    } label: {
                        Label("修复后重试", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("transactionEditor.retryTemplate")
                } else {
                    Button {
                        retryLoad()
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("transactionEditor.retryTemplate")
                }
                Button("关闭") { dismiss() }
                    .frame(maxWidth: .infinity)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("transactionEditor.close")
            }
            .padding(16)
        }
    }

    // MARK: - Form

    private var editorForm: some View {
        Form {
            errorSection
            kindSection
            amountAndAccountSections
            allocationSection
            transferFeeSection
            shareParticipantsSection
            dateSection
            metaSection
            footerSection
        }
    }

    @ViewBuilder
    private var errorSection: some View {
        if let errorMessage {
            Section {
                TxErrorBanner(message: errorMessage)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("transactionEditor.errorBanner")
            }
        }
    }

    @ViewBuilder
    private var kindSection: some View {
        Section {
            if editingExisting != nil {
                LabeledContent("交易类型") {
                    Text(form.kind.title)
                }
                Text("编辑时不可变更交易类型；如需更换类型，请删除后重新录入。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if editableTemplateID != nil {
                LabeledContent("交易类型") {
                    Text(form.kind.title)
                }
                if let templateName {
                    Text("来自模板“\(templateName)”：以下字段仅为预填，仍须你确认后保存；模板不会自动入账。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Picker("交易类型", selection: Binding(
                    get: { form.kind },
                    set: { setKind($0) }
                )) {
                    ForEach(manualKinds, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .accessibilityIdentifier("transactionEditor.kind")
            }
        } header: {
            Text("类型")
        }
    }

    @ViewBuilder
    private var amountAndAccountSections: some View {
        switch form.kind {
        case .expense, .income:
            expenseIncomeAmountSection
        case .transfer:
            transferAmountSection
        case .adjustment:
            adjustmentSection
        case .sharedExpense:
            sharedAmountSection
        default:
            EmptyView()
        }
    }

    private var expenseIncomeAmountSection: some View {
        Section {
            amountField(
                title: "金额",
                text: amountBinding,
                currency: allocationCurrencyNow,
                identifier: "transactionEditor.amount",
                allowNegative: false,
                allowZero: false
            )
            accountLink(
                title: "账户",
                selection: $form.accountID,
                pickerTitle: "选择账户",
                identifier: "transactionEditor.account"
            )
        } header: {
            Text(form.kind == .income ? "收入金额与账户" : "支出金额与账户")
        } footer: {
            Text("金额按所选账户币种（\(allocationCurrencyNow)）严格解析，不静默舍入；账户列表排除系统分账账户与已归档账户，隐藏账户仍可使用。")
        }
    }

    private var transferAmountSection: some View {
        Section {
            amountField(
                title: "转出金额",
                text: amountBinding,
                currency: transferSourceCurrency ?? store.settings.defaultCurrencyCode,
                identifier: "transactionEditor.amount",
                allowNegative: false,
                allowZero: false
            )
            accountLink(
                title: "转出账户",
                selection: $form.accountID,
                pickerTitle: "选择转出账户",
                identifier: "transactionEditor.account"
            )
            accountLink(
                title: "转入账户",
                selection: $form.targetAccountID,
                pickerTitle: "选择转入账户",
                identifier: "transactionEditor.targetAccount"
            )
            if form.accountID != nil, form.targetAccountID != nil {
                if isSameCurrencyTransfer {
                    HStack {
                        Text("转入金额")
                        Spacer()
                        Text("同币种，自动等于转出金额")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("transactionEditor.sameCurrencyHint")
                } else {
                    amountField(
                        title: "转入金额",
                        text: $form.targetAmountText,
                        currency: transferTargetCurrency ?? store.settings.defaultCurrencyCode,
                        identifier: "transactionEditor.targetAmount",
                        allowNegative: false,
                        allowZero: false
                    )
                    if !services.isAmountHidden,
                       let source = transferSourceCurrency, let target = transferTargetCurrency,
                       let sourceAmount = TxEditorMath.parsedPositive(form.amountText, currency: source),
                       let targetAmount = TxEditorMath.parsedPositive(form.targetAmountText, currency: target),
                       let rate = rateText(sourceAmount: sourceAmount, targetAmount: targetAmount, source: source, target: target) {
                        Text("参考汇率：1 \(source) ≈ \(rate) \(target)（仅展示辅助，最终以两端确认金额为准）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("transactionEditor.exchangeRate")
                    } else if services.isAmountHidden {
                        Text("跨币种转账：汇率辅助随金额一并隐藏；最终以两端确认金额为准。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("请先选择转出与转入账户；同币种两端金额必须相等，跨币种需分别确认两端金额。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("转账金额与账户")
        } footer: {
            Text("转账本金不计收入支出与预算；转出与转入账户不能相同，同币种两端必须相等。")
        }
    }

    private var adjustmentSection: some View {
        Section {
            accountLink(
                title: "校准账户",
                selection: $form.accountID,
                pickerTitle: "选择校准账户",
                identifier: "transactionEditor.adjustmentAccount"
            )
            amountField(
                title: "实际余额",
                text: $form.actualBalanceText,
                currency: adjustmentCurrency,
                identifier: "transactionEditor.actualBalance",
                allowNegative: true,
                allowZero: true
            )
            TextField("校准原因（可选）", text: $form.adjustmentReason)
                .accessibilityIdentifier("transactionEditor.adjustmentReason")
            if let preview = TxEditorMath.adjustmentPreview(form: form, store: store, existingID: existingTransactionID) {
                Divider()
                HStack {
                    Text("账面余额")
                    Spacer()
                    TxAmountText(minor: preview.bookMinor, currencyCode: adjustmentCurrency, font: .subheadline)
                }
                if let actual = preview.actualMinor {
                    HStack {
                        Text("实际余额")
                        Spacer()
                        TxAmountText(minor: actual, currencyCode: adjustmentCurrency, font: .subheadline)
                    }
                }
                if let difference = preview.differenceMinor {
                    HStack {
                        Text("校准差额")
                        Spacer()
                        TxAmountText(
                            minor: difference,
                            currencyCode: adjustmentCurrency,
                            showSign: true,
                            font: .subheadline,
                            weight: .semibold,
                            color: difference > 0 ? .green : (difference < 0 ? .orange : .secondary)
                        )
                    }
                    Text(difference == 0
                         ? "账面余额与实际余额一致，无需校准；保存会被拒绝，不会生成零金额校准记录。"
                         : "差额 = 实际余额 − 账面余额（不含本次校准）；保存时由账本重新计算并校验。")
                        .font(.caption)
                        .foregroundStyle(difference == 0 ? Color.orange : Color.secondary)
                }
                Text("账面余额按所选时间点计算：含该时刻及之前的有效交易，并排除本次校准。实际余额可负、可为零。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("请选择校准账户与时间；选择后将显示该时刻的账面余额与差额预览。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("余额校准")
        } footer: {
            Text("余额校准直接记入账户余额，不计收入支出与预算；重复保存由同一 requestID 幂等，不会重复校准。")
        }
    }

    private var sharedAmountSection: some View {
        let preview = TxEditorMath.sharePreview(form: form, store: store)
        return Section {
            Picker("付款方式", selection: Binding(
                get: { form.sharePayerKind },
                set: { setSharePayerKind($0) }
            )) {
                Text(SharePayerKind.iPaid.title).tag(SharePayerKind.iPaid)
                Text(SharePayerKind.otherPaid.title).tag(SharePayerKind.otherPaid)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("transactionEditor.sharePayerKind")

            if form.sharePayerKind == .iPaid {
                accountLink(
                    title: "付款账户",
                    selection: $form.accountID,
                    pickerTitle: "选择付款账户",
                    identifier: "transactionEditor.payerAccount"
                )
            } else {
                NavigationLink {
                    TxCurrencyPickerView(currencyCode: $form.shareCurrencyCode, title: "选择分账币种")
                } label: {
                    TxFormValueRow(title: "分账币种", value: form.shareCurrencyCode, placeholder: "请选择币种")
                }
                .accessibilityIdentifier("transactionEditor.shareCurrency")

                NavigationLink {
                    TxCounterpartyPickerView(selection: $form.sharePayerCounterpartyID, preferredKind: .person)
                } label: {
                    TxFormValueRow(
                        title: "垫付联系人",
                        value: form.sharePayerCounterpartyID.map { TxPresentation.counterpartyName($0, store: store) },
                        placeholder: "选择垫付联系人"
                    )
                }
                .accessibilityIdentifier("transactionEditor.sharePayer")
            }

            amountField(
                title: "分账总额",
                text: amountBinding,
                currency: allocationCurrencyNow,
                identifier: "transactionEditor.amount",
                allowNegative: false,
                allowZero: false
            )

            Divider()
            sharePreviewRow("分账总额", preview.totalMinor)
            sharePreviewRow("他人分摊合计", preview.othersMinor)
            sharePreviewRow("本人份额（计入支出）", preview.ownMinor)
            if let own = preview.ownMinor, own < 0 {
                Text("他人分摊合计已超过分账总额，请调低参与人分摊或提高总额；保存会被拒绝。")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if form.sharePayerKind == .otherPaid, let own = preview.ownMinor, own == 0 {
                Text("“别人先付”时本人份额必须大于 0，请调低参与人分摊。")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if preview.invalidParticipantRows {
                Text("有参与人的分摊金额格式有误，请检查下方参与人列表。")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("分账方式与金额")
        } footer: {
            Text(form.sharePayerKind == .iPaid
                 ? "我先付：付款账户减少总额，系统应收增加他人份额，仅本人份额计入支出。需选择付款账户。"
                 : "别人先付：不选择本人付款账户；只把本人应承担份额计入支出，并形成对垫付联系人的应付。")
        }
    }

    private func sharePreviewRow(_ label: String, _ minor: Int64?) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
            Spacer()
            if let minor {
                TxAmountText(minor: minor, currencyCode: allocationCurrencyNow, showSign: true, font: .subheadline, weight: .semibold)
            } else {
                Text("待填写")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Allocation rows

    @ViewBuilder
    private var allocationSection: some View {
        if form.kind == .expense || form.kind == .income {
            allocationRowsSection(title: "分类明细", targetDescription: "金额")
        } else if form.kind == .sharedExpense {
            let own = TxEditorMath.sharePreview(form: form, store: store).ownMinor
            if let own, own < 0 {
                Section {
                    Text("他人分摊合计已超过分账总额，请返回上方调整；本人份额为负时无法保存。")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                } header: {
                    Text("本人份额分类明细")
                }
            } else if let own, own == 0 {
                Section {
                    Text("本人份额为 0，无需填写本人支出分类（其他参与人分摊已等于分账总额）。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("本人份额分类明细")
                }
            } else {
                allocationRowsSection(title: "本人份额分类明细", targetDescription: "本人份额")
            }
        }
    }

    @ViewBuilder
    private func allocationRowsSection(title: String, targetDescription: String) -> some View {
        Section {
            ForEach($form.categoryRows) { $row in
                let index = (form.categoryRows.firstIndex(where: { $0.id == row.id }) ?? 0) + 1
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        NavigationLink {
                            TxCategoryPickerView(
                                selection: $row.categoryID,
                                direction: categoryDirection,
                                title: "选择\(categoryDirection.title)分类"
                            )
                        } label: {
                            TxFormValueRow(
                                title: "分类 \(index)",
                                value: rowCategoryName(row),
                                placeholder: "选择分类"
                            )
                        }
                        .accessibilityIdentifier("transactionEditor.allocation.category.\(row.id.uuidString)")

                        TextField("金额", text: Binding(
                            get: { row.amountText },
                            set: { setRowAmount(id: row.id, $0) }
                        ))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 96)
                        .accessibilityIdentifier("transactionEditor.allocation.amount.\(row.id.uuidString)")

                        if form.categoryRows.count > 1 {
                            Button(role: .destructive) {
                                removeCategoryRow(row.id)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("移除第 \(index) 条分类明细")
                            .accessibilityIdentifier("transactionEditor.removeAllocation.\(row.id.uuidString)")
                        }
                    }
                    TextField("分类备注（可选）", text: $row.note)
                        .font(.caption)
                        .accessibilityIdentifier("transactionEditor.allocation.note.\(row.id.uuidString)")
                    TxInlineFieldError(message: inlineAllocationRowError(row))
                }
                .padding(.vertical, 2)
            }

            Button {
                addCategoryRow()
            } label: {
                Label("添加分类明细（拆分）", systemImage: "plus.circle")
            }
            .accessibilityIdentifier("transactionEditor.addAllocation")

            let preview = TxEditorMath.allocationPreview(form: form, store: store)
            Divider()
            allocationPreviewView(preview, targetDescription: targetDescription)
        } header: {
            Text(title)
        } footer: {
            Text("每行选择一个\(categoryDirection.title)分类并精确合计至\(targetDescription)；账户资金只变动一次，拆分不会产生第二笔资金流水。单行明细金额留空时视为等于\(targetDescription)。")
        }
    }

    private func allocationPreviewView(_ preview: TxAllocationPreview, targetDescription: String) -> some View {
        let currency = allocationCurrencyNow
        let hidden = services.isAmountHidden
        return VStack(alignment: .leading, spacing: 4) {
            if let target = preview.targetMinor {
                HStack {
                    Text("目标（\(targetDescription)）")
                        .font(.subheadline)
                    Spacer()
                    TxAmountText(minor: target, currencyCode: currency, font: .subheadline)
                }
                HStack {
                    Text("已分配")
                        .font(.subheadline)
                    Spacer()
                    TxAmountText(minor: preview.allocatedMinor, currencyCode: currency, font: .subheadline)
                }
                if let remaining = preview.remainingMinor {
                    HStack {
                        Text("剩余待分配")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        TxAmountText(
                            minor: remaining,
                            currencyCode: currency,
                            showSign: true,
                            font: .subheadline,
                            weight: .semibold,
                            color: remaining == 0 ? .secondary : .orange
                        )
                    }
                    if remaining != 0 && preview.invalidRowCount == 0 {
                        Text(remaining > 0
                             ? "还有 \(TxFormat.money(remaining, currency, hidden: hidden)) 待分配；必须精确合计后才能保存。"
                             : "已超出目标 \(TxFormat.money(-remaining, currency, hidden: hidden))，请调低明细金额后再保存。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            } else {
                HStack {
                    Text("已分配")
                        .font(.subheadline)
                    Spacer()
                    TxAmountText(minor: preview.allocatedMinor, currencyCode: currency, font: .subheadline)
                }
                Text("填写\(targetDescription)后可查看剩余待分配金额。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if preview.invalidRowCount > 0 {
                Text("有 \(preview.invalidRowCount) 条明细金额格式有误，请修正。")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("transactionEditor.allocationPreview")
    }

    // MARK: Transfer fee

    @ViewBuilder
    private var transferFeeSection: some View {
        if form.kind == .transfer {
            Section {
                Toggle("收取手续费", isOn: $form.feeEnabled)
                    .accessibilityIdentifier("transactionEditor.feeToggle")
                if form.feeEnabled {
                    accountLink(
                        title: "手续费账户",
                        selection: $form.feeAccountID,
                        pickerTitle: "选择手续费账户",
                        identifier: "transactionEditor.feeAccount"
                    )
                    Text("留空时默认从转出账户扣除；也可选择其他账户。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    amountField(
                        title: "手续费金额",
                        text: $form.feeAmountText,
                        currency: feeCurrency,
                        identifier: "transactionEditor.feeAmount",
                        allowNegative: false,
                        allowZero: false
                    )
                    NavigationLink {
                        TxCategoryPickerView(selection: $form.feeCategoryID, direction: .expense, title: "选择手续费分类")
                    } label: {
                        TxFormValueRow(title: "手续费分类", value: feeCategoryName, placeholder: "默认：支出 / 未分类")
                    }
                    .accessibilityIdentifier("transactionEditor.feeCategory")
                    TextField("手续费备注（可选）", text: $form.feeNote)
                        .accessibilityIdentifier("transactionEditor.feeNote")
                    Text("手续费作为同一笔转账中的独立支出分配：付款账户同时扣手续费，仅手续费计入支出与预算。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("手续费（可选）")
            }
        }
    }

    // MARK: Share participants

    @ViewBuilder
    private var shareParticipantsSection: some View {
        if form.kind == .sharedExpense {
            Section {
                ForEach($form.shareParticipants) { $row in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            NavigationLink {
                                TxCounterpartyPickerView(selection: $row.counterpartyID, preferredKind: .person)
                            } label: {
                                TxFormValueRow(
                                    title: "参与人",
                                    value: row.counterpartyID.map { TxPresentation.counterpartyName($0, store: store) },
                                    placeholder: "选择联系人"
                                )
                                .font(.subheadline)
                            }
                            .accessibilityIdentifier("transactionEditor.participant.contact.\(row.id.uuidString)")

                            TextField("分摊金额", text: Binding(
                                get: { row.amountText },
                                set: { updateParticipantAmount(id: row.id, $0) }
                            ))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 96)
                            .accessibilityIdentifier("transactionEditor.participant.amount.\(row.id.uuidString)")

                            Button(role: .destructive) {
                                removeParticipant(row.id)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("移除参与人")
                            .accessibilityIdentifier("transactionEditor.removeParticipant.\(row.id.uuidString)")
                        }
                        TxInlineFieldError(message: inlineParticipantRowError(row))
                    }
                    .padding(.vertical, 2)
                }

                Button {
                    addParticipant()
                } label: {
                    Label("添加参与人", systemImage: "plus.circle")
                }
                .accessibilityIdentifier("transactionEditor.addParticipant")

                Button {
                    openEqualSplit()
                } label: {
                    Label("等额分摊辅助（含余数预览）", systemImage: "divide.circle")
                }
                .accessibilityIdentifier("transactionEditor.equalSplit")
                .disabled(form.shareParticipants.isEmpty || TxEditorMath.parsedPositive(form.amountText, currency: allocationCurrencyNow) == nil)

                Text("按金额明确分摊，支持多人；每位参与人的分摊金额必须大于 0，且他人分摊合计不能超过分账总额。可使用等额辅助预览余数分配后再应用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("参与人（其他分摊人）")
            } footer: {
                Text("本人份额 = 分账总额 − 其他参与人分摊合计；本人份额的分类明细在上方填写。")
            }
        }
    }

    // MARK: Date

    private var dateSection: some View {
        Section {
            DatePicker(
                "交易时间",
                selection: $form.date,
                in: ...Date(),
                displayedComponents: [.date, .hourAndMinute]
            )
            .environment(\.timeZone, store.calendar.timeZone)
            .accessibilityIdentifier("transactionEditor.date")
            Text("按报表时区 \(store.settings.reportingTimeZoneID) 记录；不能选择未来时间（未来收支请使用周期规则）。历史时间不得早于所选账户开户日，由保存校验。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("时间")
        }
    }

    // MARK: Meta

    private var metaSection: some View {
        Section {
            NavigationLink {
                TxTagPickerView(selection: $form.tagIDs)
            } label: {
                TxFormValueRow(title: "标签", value: tagSummary, placeholder: "未选择标签")
            }
            .accessibilityIdentifier("transactionEditor.tags")

            if !form.tagIDs.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(form.tagIDs, id: \.self) { id in
                        if let tag = store.projection.tagsByID[id] {
                            TxTagChip(text: tag.name, tint: TxColor.from(hex: tag.colorHex))
                        }
                    }
                }
            }

            NavigationLink {
                TxCounterpartyPickerView(selection: $form.counterpartyID, preferredKind: nil)
            } label: {
                TxFormValueRow(
                    title: "商家 / 交易对象",
                    value: form.counterpartyID.map { TxPresentation.counterpartyName($0, store: store) },
                    placeholder: "未选择（可选）"
                )
            }
            .accessibilityIdentifier("transactionEditor.counterparty")

            TextField("备注（可选）", text: $form.note, axis: .vertical)
                .lineLimit(1...4)
                .accessibilityIdentifier("transactionEditor.note")
        } header: {
            Text("标签、商家与备注")
        } footer: {
            if let cp = form.counterpartyID, let item = store.projection.counterpartiesByID[cp], item.archived {
                Text("所选交易对象“\(item.name)”已归档，保存将被拒绝；请重新选择有效对象。")
                    .foregroundStyle(.red)
            } else if let templateID = editableTemplateID, editingExisting == nil, let template = store.projection.templates.first(where: { $0.id == templateID }), template.archived {
                Text("模板“\(template.name)”已停用；请先启用或编辑模板。")
                    .foregroundStyle(.red)
            }
        }
    }

    private var footerSection: some View {
        Section {
            if editingExisting?.occurrenceKey != nil {
                Text("该交易由周期规则生成：编辑只影响本笔交易，不会修改周期规则或其它实例。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if editingExisting != nil {
                Text("保存会生成新的不可变修订并重算余额与统计；失败不改动原数据，本次填写内容会保留。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("保存使用本次打开表单时生成的稳定 requestID：失败重试或重复点击不会生成重复交易；保存成功后自动关闭。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                save()
            } label: {
                HStack(spacing: 8) {
                    Spacer()
                    if isSaving {
                        ProgressView()
                            .tint(.white)
                        Text("保存中…")
                    } else {
                        Label(editingExisting == nil ? "保存交易" : "保存修改", systemImage: "checkmark.circle.fill")
                    }
                    Spacer()
                }
                .font(.headline)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSaving || isPreparing)
            .accessibilityIdentifier("transactionEditor.saveBottom")
        }
    }

    // MARK: - Bindings & derived values

    private var amountBinding: Binding<String> {
        Binding(
            get: { form.amountText },
            set: { setAmountText($0) }
        )
    }

    private var allocationCurrencyNow: String {
        TxEditorMath.allocationCurrency(form: form, store: store)
    }

    private var adjustmentCurrency: String {
        TxEditorMath.accountCurrency(form.accountID, store: store) ?? store.settings.defaultCurrencyCode
    }

    private var categoryDirection: CategoryDirection {
        form.kind == .income ? .income : .expense
    }

    private var transferSourceCurrency: String? {
        TxEditorMath.accountCurrency(form.accountID, store: store)
    }

    private var transferTargetCurrency: String? {
        TxEditorMath.accountCurrency(form.targetAccountID, store: store)
    }

    private var isSameCurrencyTransfer: Bool {
        guard let source = transferSourceCurrency, let target = transferTargetCurrency else { return false }
        return source == target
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
        if names.count <= 2 { return names.joined(separator: "、") }
        return "\(names.count) 个标签"
    }

    private var participantNamesForSplit: [String] {
        form.shareParticipants.enumerated().map { index, row in
            if let id = row.counterpartyID, let name = store.projection.counterpartiesByID[id]?.name { return name }
            return "参与人 \(index + 1)"
        }
    }

    /// 单行分类明细应自动跟随的目标金额文本。
    private var allocationTargetText: String? {
        switch form.kind {
        case .expense, .income:
            let text = TxFormat.trimmed(form.amountText)
            return text.isEmpty ? nil : text
        case .sharedExpense:
            guard let own = TxEditorMath.sharePreview(form: form, store: store).ownMinor else { return nil }
            return CurrencyCatalog.decimalString(minor: own, currencyCode: allocationCurrencyNow)
        default:
            return nil
        }
    }

    private func rowCategoryName(_ row: TxCategoryRow) -> String? {
        guard let id = row.categoryID else { return nil }
        guard store.projection.categoriesByID[id] != nil else { return "已不存在的分类" }
        return TxPresentation.categoryPath(id, store: store)
    }

    // MARK: - Load

    private func retryLoad() {
        blockedMessage = nil
        blockedShowsTemplateButton = false
        didLoad = false
        loadIfNeeded()
    }

    private func loadIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        isPreparing = true
        defer { isPreparing = false }
        let now = store.now()
        var next = TxEditorForm()
        next.date = now
        next.shareCurrencyCode = store.settings.defaultCurrencyCode
        let requestedKind: TransactionKind = {
            if let initialKind, initialKind.isManuallyCreatable { return initialKind }
            return .expense
        }()
        next.kind = requestedKind

        if let existingTransactionID {
            guard let tx = store.projection.transactionWinners[existingTransactionID], tx.deletedAt == nil else {
                blockedMessage = "找不到要编辑的交易，可能已被删除或尚未同步完成。"
                blockedShowsTemplateButton = false
                form = next
                initialForm = nil
                return
            }
            guard tx.kind.isManuallyCreatable else {
                blockedMessage = tx.kind == .refund
                    ? "退款/冲回由专用流程维护，不支持常规编辑；可删除后从原交易重新发起。"
                    : "分账结算由专用流程维护，不支持常规编辑；可删除后从原分账重新发起。"
                blockedShowsTemplateButton = false
                form = next
                initialForm = nil
                return
            }
            applyDraft(tx.editDraft(), to: &next)
            editingExisting = tx
            editableTemplateID = tx.templateID
        } else if let templateID {
            do {
                let draft = try store.draftForUsingTemplate(id: templateID)
                applyDraft(draft, to: &next)
                next.date = now
                editableTemplateID = templateID
                templateName = store.projection.templates.first(where: { $0.id == templateID })?.name
            } catch {
                blockedMessage = "模板不可用：\(error.localizedDescription)"
                blockedShowsTemplateButton = true
                form = next
                initialForm = nil
                return
            }
        } else {
            applyNewDefaults(to: &next, requestedKind: requestedKind)
        }

        normalizeForm(&next)
        form = next
        initialForm = next
    }

    private func applyNewDefaults(to form: inout TxEditorForm, requestedKind: TransactionKind) {
        var preferredAccount: UUID?
        if let initialAccountID, let account = store.projection.accountsByID[initialAccountID],
           !account.isArchived, !account.isSystem {
            preferredAccount = initialAccountID
        }
        form.accountID = preferredAccount ?? defaultAccountID()
        form.kind = requestedKind
        switch requestedKind {
        case .transfer:
            form.targetAccountID = defaultTargetAccount(avoiding: form.accountID)
        case .expense, .income:
            form.categoryRows = [TxCategoryRow(categoryID: defaultCategoryID(kind: requestedKind), amountText: "")]
            form.lastAutoAllocationText = ""
        case .adjustment:
            break
        case .sharedExpense:
            form.categoryRows = [TxCategoryRow(categoryID: defaultCategoryID(kind: .expense), amountText: "")]
            form.shareParticipants = [TxShareParticipantRow()]
            form.lastAutoAllocationText = ""
        default:
            break
        }
    }

    private func applyDraft(_ draft: TransactionDraft, to form: inout TxEditorForm) {
        form.kind = draft.kind
        form.date = draft.occurredAt
        form.note = draft.note ?? ""
        form.tagIDs = draft.tagIDs
        form.counterpartyID = draft.counterpartyID
        form.accountID = draft.accountID
        form.targetAccountID = draft.targetAccountID
        let currency = currencyForDraft(draft)
        form.amountText = draft.amountMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: currency) } ?? ""
        if let targetID = draft.targetAccountID, let targetCurrency = TxEditorMath.accountCurrency(targetID, store: store) {
            form.targetAmountText = draft.targetAmountMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: targetCurrency) } ?? ""
        } else {
            form.targetAmountText = ""
        }
        if draft.allocations.isEmpty {
            if draft.kind == .expense || draft.kind == .income || draft.kind == .sharedExpense {
                let direction: CategoryDirection = draft.kind == .income ? .income : .expense
                form.categoryRows = [TxCategoryRow(categoryID: defaultCategoryID(kind: draft.kind == .income ? .income : .expense), amountText: "")]
                _ = direction
            } else {
                form.categoryRows = []
            }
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
            form.feeAmountText = fee.amountMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: feeAccountCurrency(fee.accountID, fallback: currency)) } ?? ""
            form.feeAccountID = fee.accountID
            form.feeCategoryID = fee.categoryID
            form.feeNote = fee.note ?? ""
        } else {
            form.feeEnabled = false
            form.feeAmountText = ""
            form.feeAccountID = nil
            form.feeCategoryID = nil
            form.feeNote = ""
        }
        if let adjustment = draft.adjustment {
            form.actualBalanceText = adjustment.actualBalanceMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: currency) } ?? ""
            form.adjustmentReason = adjustment.reason ?? ""
        } else {
            form.actualBalanceText = ""
            form.adjustmentReason = ""
        }
        if let shared = draft.sharedExpense {
            form.sharePayerKind = shared.payerKind
            form.shareCurrencyCode = shared.currencyCode ?? currency
            form.sharePayerCounterpartyID = shared.payerCounterpartyID
            let shareCurrency = shared.currencyCode ?? currency
            let rows = shared.participants.map { item in
                TxShareParticipantRow(
                    participantID: item.id,
                    counterpartyID: item.counterpartyID,
                    amountText: item.allocatedMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: shareCurrency) } ?? ""
                )
            }
            form.shareParticipants = rows.isEmpty ? [TxShareParticipantRow()] : rows
        } else {
            form.sharePayerKind = .iPaid
            form.shareCurrencyCode = currency
            form.sharePayerCounterpartyID = nil
            form.shareParticipants = []
        }
        form.lastAutoAllocationText = form.categoryRows.count == 1 ? form.categoryRows[0].amountText : ""
    }

    private func feeAccountCurrency(_ id: UUID?, fallback: String) -> String {
        TxEditorMath.accountCurrency(id, store: store) ?? fallback
    }

    private func currencyForDraft(_ draft: TransactionDraft) -> String {
        switch draft.kind {
        case .expense, .income, .adjustment, .transfer:
            if let id = draft.accountID, let account = store.projection.accountsByID[id] { return account.currencyCode }
        case .sharedExpense:
            if let shared = draft.sharedExpense, shared.payerKind == .otherPaid,
               let code = shared.currencyCode, !code.isEmpty { return code }
            if let id = draft.accountID, let account = store.projection.accountsByID[id] { return account.currencyCode }
            if let code = draft.sharedExpense?.currencyCode, !code.isEmpty { return code }
        default:
            break
        }
        return store.settings.defaultCurrencyCode
    }

    private func normalizeForm(_ form: inout TxEditorForm) {
        if form.kind == .expense || form.kind == .income {
            if form.categoryRows.isEmpty {
                form.categoryRows = [TxCategoryRow(categoryID: defaultCategoryID(kind: form.kind), amountText: form.amountText)]
            }
        }
        if form.kind == .sharedExpense {
            if form.shareParticipants.isEmpty { form.shareParticipants = [TxShareParticipantRow()] }
            if form.categoryRows.isEmpty {
                form.categoryRows = [TxCategoryRow(categoryID: defaultCategoryID(kind: .expense), amountText: "")]
            }
            if form.shareCurrencyCode.isEmpty { form.shareCurrencyCode = allocationCurrencyNowFor(form) }
            if form.sharePayerKind == .iPaid, form.accountID == nil {
                form.accountID = defaultAccountID()
            }
            if form.categoryRows.count == 1 {
                // 载入时若该行金额等于本人份额，则视为自动跟随。
                let share = TxEditorMath.sharePreview(form: form, store: store)
                let currency = allocationCurrencyNowFor(form)
                let ownText = share.ownMinor.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: currency) } ?? ""
                if TxFormat.trimmed(form.categoryRows[0].amountText) == ownText {
                    form.lastAutoAllocationText = ownText
                }
            }
        }
        if form.kind == .transfer, form.targetAccountID == nil {
            form.targetAccountID = defaultTargetAccount(avoiding: form.accountID)
        }
    }

    private func allocationCurrencyNowFor(_ candidate: TxEditorForm) -> String {
        TxEditorMath.allocationCurrency(form: candidate, store: store)
    }

    private func defaultAccountID() -> UUID? {
        let accounts = store.selectableAccounts()
        if let preferred = accounts.first(where: { $0.currencyCode == store.settings.defaultCurrencyCode }) {
            return preferred.id
        }
        return accounts.first?.id
    }

    private func defaultTargetAccount(avoiding sourceID: UUID?) -> UUID? {
        let accounts = store.selectableAccounts().filter { $0.id != sourceID }
        if let source = sourceID, let sourceAccount = store.projection.accountsByID[source] {
            if let sameCurrency = accounts.first(where: { $0.currencyCode == sourceAccount.currencyCode }) {
                return sameCurrency.id
            }
        }
        return accounts.first?.id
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
        guard newKind != form.kind, editingExisting == nil, editableTemplateID == nil else { return }
        errorMessage = nil
        let previousKind = form.kind
        form.kind = newKind
        switch newKind {
        case .expense, .income:
            if form.accountID == nil { form.accountID = defaultAccountID() }
            let direction: CategoryDirection = newKind == .income ? .income : .expense
            let keepAmount = form.categoryRows.first?.amountText ?? ""
            let validCategory = form.categoryRows.compactMap(\.categoryID).first { id in
                guard let category = store.projection.categoriesByID[id] else { return false }
                return category.direction == direction && !category.archived
            }
            form.categoryRows = [TxCategoryRow(categoryID: validCategory ?? defaultCategoryID(kind: newKind), amountText: keepAmount)]
            form.lastAutoAllocationText = keepAmount
        case .transfer:
            if form.accountID == nil { form.accountID = defaultAccountID() }
            if form.targetAccountID == nil || form.targetAccountID == form.accountID {
                form.targetAccountID = defaultTargetAccount(avoiding: form.accountID)
            }
            form.feeEnabled = false
        case .adjustment:
            if form.accountID == nil { form.accountID = defaultAccountID() }
        case .sharedExpense:
            if form.accountID == nil { form.accountID = defaultAccountID() }
            if form.shareCurrencyCode.isEmpty { form.shareCurrencyCode = store.settings.defaultCurrencyCode }
            if form.shareParticipants.isEmpty { form.shareParticipants = [TxShareParticipantRow()] }
            let keepAmount = form.categoryRows.first?.amountText ?? ""
            let validCategory = form.categoryRows.compactMap(\.categoryID).first { id in
                guard let category = store.projection.categoriesByID[id] else { return false }
                return category.direction == .expense && !category.archived
            }
            form.categoryRows = [TxCategoryRow(categoryID: validCategory ?? defaultCategoryID(kind: .expense), amountText: keepAmount)]
            form.lastAutoAllocationText = keepAmount
            syncShareAllocation(&form)
        default:
            break
        }
        if previousKind == .sharedExpense && newKind != .sharedExpense {
            // 保留已填数据以便切回；不删除用户输入。
        }
    }

    private func setSharePayerKind(_ kind: SharePayerKind) {
        guard kind != form.sharePayerKind else { return }
        form.sharePayerKind = kind
        if kind == .iPaid {
            if form.accountID == nil { form.accountID = defaultAccountID() }
        } else {
            if form.shareCurrencyCode.isEmpty {
                form.shareCurrencyCode = TxEditorMath.accountCurrency(form.accountID, store: store) ?? store.settings.defaultCurrencyCode
            }
        }
        syncShareAllocation(&form)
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
        } else if form.kind == .sharedExpense {
            syncShareAllocation(&form)
        }
    }

    /// 单行本人份额明细自动跟随“本人份额”；多行或用户已手动改金额时不覆盖。
    private func syncShareAllocation(_ target: inout TxEditorForm) {
        guard target.kind == .sharedExpense, target.categoryRows.count == 1 else { return }
        let currency = TxEditorMath.allocationCurrency(form: target, store: store)
        let own = TxEditorMath.sharePreview(form: target, store: store).ownMinor
        let targetText = own.map { CurrencyCatalog.decimalString(minor: $0, currencyCode: currency) } ?? ""
        let current = TxFormat.trimmed(target.categoryRows[0].amountText)
        if current.isEmpty || current == target.lastAutoAllocationText {
            target.categoryRows[0].amountText = own != nil && own! > 0 ? targetText : ""
        }
        target.lastAutoAllocationText = own != nil && own! > 0 ? targetText : ""
    }

    private func setRowAmount(id: UUID, _ value: String) {
        guard let index = form.categoryRows.firstIndex(where: { $0.id == id }) else { return }
        form.categoryRows[index].amountText = value
    }

    private func addCategoryRow() {
        let target = allocationTargetText
        if form.categoryRows.count == 1, let target {
            let current = TxFormat.trimmed(form.categoryRows[0].amountText)
            if current.isEmpty || current == form.lastAutoAllocationText {
                form.categoryRows[0].amountText = target
            }
        }
        form.categoryRows.append(TxCategoryRow(categoryID: nil, amountText: "", note: ""))
    }

    private func removeCategoryRow(_ id: UUID) {
        guard form.categoryRows.count > 1 else { return }
        form.categoryRows.removeAll { $0.id == id }
        if form.categoryRows.count == 1, let target = allocationTargetText {
            form.categoryRows[0].amountText = target
            form.lastAutoAllocationText = target
        }
    }

    private func updateParticipantAmount(id: UUID, _ value: String) {
        guard let index = form.shareParticipants.firstIndex(where: { $0.id == id }) else { return }
        form.shareParticipants[index].amountText = value
        syncShareAllocation(&form)
    }

    private func addParticipant() {
        form.shareParticipants.append(TxShareParticipantRow())
        syncShareAllocation(&form)
    }

    private func removeParticipant(_ id: UUID) {
        guard form.shareParticipants.count > 1 else { return }
        form.shareParticipants.removeAll { $0.id == id }
        syncShareAllocation(&form)
    }

    private func openEqualSplit() {
        let currency = allocationCurrencyNow
        guard TxEditorMath.parsedPositive(form.amountText, currency: currency) != nil else {
            errorMessage = "请先填写有效的分账总额，再使用等额分摊辅助。"
            return
        }
        guard !form.shareParticipants.isEmpty else {
            errorMessage = "请先添加至少一位参与人，再使用等额分摊辅助。"
            return
        }
        showEqualSplit = true
    }

    private func applyEqualSplit(_ result: TxEqualSplitResult) {
        let currency = allocationCurrencyNow
        for index in form.shareParticipants.indices {
            guard index < result.participantMinors.count else { continue }
            form.shareParticipants[index].amountText = CurrencyCatalog.decimalString(minor: result.participantMinors[index], currencyCode: currency)
        }
        let existingCategory = form.categoryRows.first?.categoryID ?? defaultCategoryID(kind: .expense)
        if result.ownMinor > 0 {
            let text = CurrencyCatalog.decimalString(minor: result.ownMinor, currencyCode: currency)
            form.categoryRows = [TxCategoryRow(categoryID: existingCategory, amountText: text)]
            form.lastAutoAllocationText = text
        } else {
            form.categoryRows = [TxCategoryRow(categoryID: existingCategory, amountText: "")]
            form.lastAutoAllocationText = ""
        }
    }

    // MARK: - Inline validation messages

    private func inlineAmountError(text: String, currency: String, allowNegative: Bool, allowZero: Bool) -> String? {
        let trimmed = TxFormat.trimmed(text)
        if trimmed.isEmpty { return nil }
        do {
            _ = try MoneyParser.parse(trimmed, currencyCode: currency, allowNegative: allowNegative, allowZero: allowZero)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func inlineAllocationRowError(_ row: TxCategoryRow) -> String? {
        let currency = allocationCurrencyNow
        if row.categoryID == nil && !TxFormat.trimmed(row.amountText).isEmpty {
            return "请为这条明细选择分类"
        }
        let trimmed = TxFormat.trimmed(row.amountText)
        if trimmed.isEmpty { return nil }
        if TxEditorMath.parsedPositive(trimmed, currency: currency) == nil {
            do {
                _ = try MoneyParser.parse(trimmed, currencyCode: currency, allowNegative: false, allowZero: false)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        return nil
    }

    private func inlineParticipantRowError(_ row: TxShareParticipantRow) -> String? {
        let currency = allocationCurrencyNow
        let trimmed = TxFormat.trimmed(row.amountText)
        if row.counterpartyID == nil && !trimmed.isEmpty {
            return "请为这位参与人选择联系人"
        }
        if trimmed.isEmpty { return nil }
        if TxEditorMath.parsedPositive(trimmed, currency: currency) == nil {
            do {
                _ = try MoneyParser.parse(trimmed, currencyCode: currency, allowNegative: false, allowZero: false)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        return nil
    }

    // MARK: - Amount field helper

    private func amountField(
        title: String,
        text: Binding<String>,
        currency: String,
        identifier: String,
        allowNegative: Bool,
        allowZero: Bool
    ) -> some View {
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
            TxInlineFieldError(message: inlineAmountError(text: text.wrappedValue, currency: currency, allowNegative: allowNegative, allowZero: allowZero))
        }
    }

    private func accountLink(
        title: String,
        selection: Binding<UUID?>,
        pickerTitle: String,
        identifier: String
    ) -> some View {
        NavigationLink {
            TxAccountPickerView(selection: selection, title: pickerTitle, currencyFilter: nil)
        } label: {
            TxFormValueRow(
                title: title,
                value: selectedAccountText(selection.wrappedValue),
                placeholder: "请选择账户"
            )
        }
        .accessibilityIdentifier(identifier)
    }

    private func selectedAccountText(_ id: UUID?) -> String? {
        guard let id, let account = store.projection.accountsByID[id] else { return nil }
        var parts = [account.name, account.currencyCode]
        if account.isHidden { parts.append("隐藏") }
        return parts.joined(separator: " · ")
    }

    private func rateText(sourceAmount: Int64, targetAmount: Int64, source: String, target: String) -> String? {
        let sourceText = CurrencyCatalog.decimalString(minor: sourceAmount, currencyCode: source)
        let targetText = CurrencyCatalog.decimalString(minor: targetAmount, currencyCode: target)
        guard let s = Decimal(string: sourceText), s > 0, let t = Decimal(string: targetText) else { return nil }
        return MoneyParser.formatRate(t / s, maxFractionDigits: 6)
    }

    // MARK: - Actions

    private func requestCancel() {
        guard !isSaving else { return }
        if hasChanges {
            showCancelConfirm = true
        } else {
            dismiss()
        }
    }

    private func save() {
        guard !isSaving else { return }
        errorMessage = nil
        let draft: TransactionDraft
        do {
            draft = try TxEditorBuilder.draft(
                from: form,
                store: store,
                existing: editingExisting,
                templateID: editableTemplateID,
                hidden: services.isAmountHidden
            )
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        isSaving = true
        Task {
            do {
                if let existing = editingExisting {
                    _ = try await store.updateTransaction(id: existing.logicalID, draft: draft, requestID: requestID)
                } else {
                    _ = try await store.createTransaction(draft, requestID: requestID)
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

// MARK: - Equal split preview sheet

struct TxEqualSplitSheet: View {
    @Environment(\.dismiss) private var dismiss

    let totalMinor: Int64
    let currency: String
    let participantNames: [String]
    let payerKind: SharePayerKind
    let onApply: (TxEqualSplitResult) -> Void

    private var result: TxEqualSplitResult {
        TxEditorMath.equalSplit(totalMinor: totalMinor, participantCount: participantNames.count)
    }

    private var isValid: Bool {
        let value = result
        guard value.isValid else { return false }
        if payerKind == .otherPaid && value.ownMinor <= 0 { return false }
        return true
    }

    var body: some View {
        let value = result
        NavigationStack {
            List {
                Section {
                    HStack {
                        Text("分账总额")
                        Spacer()
                        TxAmountText(minor: totalMinor, currencyCode: currency, font: .subheadline, weight: .semibold)
                    }
                    HStack {
                        Text("参与人数（含本人）")
                        Spacer()
                        Text("\(participantNames.count + 1) 人")
                            .foregroundStyle(.secondary)
                    }
                    Text("按“我 + 参与人”顺序均分；除不尽的最小货币单位余数依次分给前几位（我优先），每人相差不超过 1 个最小单位，合计精确等于总额。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("等额分摊预览")
                }

                Section("每人分摊") {
                    HStack {
                        Text("我（本人份额）")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        TxAmountText(minor: value.ownMinor, currencyCode: currency, font: .subheadline, weight: .semibold)
                    }
                    .accessibilityIdentifier("transactionEditor.equalSplit.own")
                    ForEach(Array(participantNames.enumerated()), id: \.offset) { index, name in
                        HStack {
                            Text(name)
                                .font(.subheadline)
                            Spacer()
                            TxAmountText(
                                minor: index < value.participantMinors.count ? value.participantMinors[index] : 0,
                                currencyCode: currency,
                                font: .subheadline,
                                weight: .semibold
                            )
                        }
                        .accessibilityIdentifier("transactionEditor.equalSplit.participant.\(index)")
                    }
                    let allShares = [value.ownMinor] + value.participantMinors
                    let minimumShare = allShares.min() ?? 0
                    let higherCount = allShares.filter { $0 > minimumShare }.count
                    if minimumShare > 0, higherCount > 0 {
                        Text("余数分配：按“我 + 参与人”顺序，前 \(higherCount) 人各多 1 个最小货币单位。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !isValid {
                    Section {
                        TxErrorBanner(message: invalidMessage(value))
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .navigationTitle("等额分摊辅助")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("transactionEditor.equalSplit.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用到分摊") {
                        guard isValid else { return }
                        onApply(value)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!isValid)
                    .accessibilityIdentifier("transactionEditor.equalSplit.apply")
                }
            }
        }
    }

    private func invalidMessage(_ value: TxEqualSplitResult) -> String {
        if payerKind == .otherPaid && value.ownMinor <= 0 {
            return "“别人先付”时本人份额必须大于 0；当前总额均分后本人份额为 0，请提高总额或减少参与人数。"
        }
        if value.participantMinors.contains(where: { $0 <= 0 }) {
            return "分账总额过小，无法保证每位参与人至少分到 1 个最小货币单位；请提高总额或减少参与人数。"
        }
        return "当前金额无法等额分摊，请调整总额或参与人数。"
    }
}
