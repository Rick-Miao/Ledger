import SwiftUI
import LedgerCore

/// 分账结算专用 sheet：我先付按参与人未结额收款，别人先付向垫付联系人还款；方向由原分账自动决定。
struct SettlementEditorSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let originalTransactionID: UUID

    init(originalTransactionID: UUID) {
        self.originalTransactionID = originalTransactionID
    }

    @State private var didLoad = false
    @State private var loadMessage: String?
    @State private var participantID: UUID?
    @State private var amountText = ""
    @State private var accountID: UUID?
    @State private var occurredAt = Date()
    @State private var note = ""
    @State private var requestID = UUID()
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var original: TransactionAggregate? {
        store.projection.transactionWinners[originalTransactionID]
    }

    private var shared: SharedExpenseDetails? {
        original?.sharedExpenseDetails
    }

    private var outstandingEntries: [TxShareOutstanding] {
        guard let original else { return [] }
        return TxShareMath.participantOutstanding(for: original, in: store.projection.transactions)
    }

    private var otherPaidOutstanding: Int64 {
        guard let original else { return 0 }
        return TxShareMath.otherPaidOutstanding(for: original, in: store.projection.transactions)
    }

    private var totalOutstanding: Int64 {
        guard let original else { return 0 }
        return TxShareMath.totalOutstanding(for: original, in: store.projection.transactions)
    }

    private var currency: String {
        shared?.currencyCode ?? store.settings.defaultCurrencyCode
    }

    private var accounts: [Account] {
        store.selectableAccounts(currencyCode: currency, includeHidden: true)
    }

    private var isReceive: Bool { shared?.payerKind == .iPaid }

    private var selectedOutstanding: Int64 {
        guard let shared else { return 0 }
        if shared.payerKind == .iPaid {
            return outstandingEntries.first(where: { $0.participant.id == participantID })?.outstandingMinor ?? 0
        }
        return otherPaidOutstanding
    }

    private var parsedAmount: Int64? {
        let text = TxFormat.trimmed(amountText)
        guard !text.isEmpty else { return nil }
        return try? MoneyParser.parse(text, currencyCode: currency, allowNegative: false, allowZero: false)
    }

    private var amountError: String? {
        let text = TxFormat.trimmed(amountText)
        guard !text.isEmpty else { return nil }
        let value: Int64
        do {
            value = try MoneyParser.parse(text, currencyCode: currency, allowNegative: false, allowZero: false)
        } catch {
            return error.localizedDescription
        }
        if value > selectedOutstanding {
            return "本次结算金额超过剩余未结额 \(TxFormat.money(selectedOutstanding, currency, hidden: services.isAmountHidden))"
        }
        return nil
    }

    private var disabledReason: String? {
        guard shared != nil else { return "找不到原分账" }
        if totalOutstanding == 0 { return "该分账已全部结清" }
        if shared?.payerKind == .iPaid {
            if participantID == nil { return "请选择要结算的参与人" }
            if selectedOutstanding == 0 { return "所选参与人已结清，请选择其他参与人" }
        }
        let text = TxFormat.trimmed(amountText)
        if text.isEmpty { return "请填写结算金额" }
        if let amountError { return amountError }
        if accountID == nil { return "请选择同币种现金账户" }
        if occurredAt > store.now() { return "结算时间不能晚于当前时间" }
        return nil
    }

    var body: some View {
        NavigationStack {
            Group {
                if let loadMessage {
                    blockedState(loadMessage)
                } else if original == nil {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载原分账…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if totalOutstanding == 0 {
                    settledState
                } else {
                    content
                }
            }
            .navigationTitle("分账结算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .alert(
                "未能保存",
                isPresented: Binding(
                    get: { errorMessage != nil && loadMessage == nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("好", role: .cancel) { errorMessage = nil }
            } message: {
                Text(TxFormat.privacySafe(errorMessage ?? "", hidden: services.isAmountHidden))
            }
            .interactiveDismissDisabled(isSaving)
            .task { loadIfNeeded() }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("取消") { dismiss() }
                .disabled(isSaving)
                .accessibilityIdentifier("settlement.cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
            if isSaving {
                ProgressView()
                    .accessibilityLabel("正在保存")
            } else {
                Button("保存") { save() }
                    .fontWeight(.semibold)
                    .disabled(loadMessage != nil || disabledReason != nil)
                    .accessibilityIdentifier("settlement.save")
            }
        }
    }

    private func blockedState(_ message: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TxErrorBanner(message: message)
                    .accessibilityIdentifier("settlement.blocked")
                Button("关闭") { dismiss() }
                    .frame(maxWidth: .infinity)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("settlement.close")
            }
            .padding(16)
        }
    }

    private var settledState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TxEmptyStateView(
                    systemImage: "checkmark.seal.fill",
                    title: "该分账已全部结清",
                    message: "所有参与人未结额（或本人应还垫付）均为 0；如需调整，请先删除对应结算记录。",
                    actionTitle: "关闭",
                    action: { dismiss() }
                )
                .accessibilityIdentifier("settlement.settled")
                if let shared, let original {
                    TxSectionCard(title: "原分账") {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(TxPresentation.title(original, store: store))
                                .font(.subheadline.weight(.semibold))
                            Text("\(shared.payerKind.title) · 分账总额 \(TxFormat.money(shared.totalMinor, shared.currencyCode, hidden: services.isAmountHidden)) · 本人份额 \(TxFormat.money(shared.ownMinor, shared.currencyCode, hidden: services.isAmountHidden))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private var content: some View {
        Form {
            if let errorMessage {
                Section {
                    TxErrorBanner(message: errorMessage)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("settlement.errorBanner")
                }
            }

            if let original, let shared {
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(TxPresentation.title(original, store: store))
                            .font(.subheadline.weight(.semibold))
                        Text("\(shared.payerKind.title) · \(TxFormat.dateTime(original.occurredAt, calendar: store.calendar))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("分账总额 \(TxFormat.money(shared.totalMinor, shared.currencyCode, hidden: services.isAmountHidden)) · 本人份额 \(TxFormat.money(shared.ownMinor, shared.currencyCode, hidden: services.isAmountHidden))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(isReceive
                         ? "方向：收款（应收到账）— 现金账户增加、系统应收减少；不计收入支出与预算。"
                         : "方向：还款（偿还垫付）— 现金账户减少、系统应付增加（向零）；不计收入支出与预算。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settlement.directionHint")
                } header: {
                    Text("原分账")
                }
            }

            if let shared {
                if shared.payerKind == .iPaid {
                    Section {
                        ForEach(outstandingEntries) { entry in
                            Button {
                                selectParticipant(entry)
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: participantID == entry.participant.id ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(participantID == entry.participant.id ? Color.accentColor : Color.secondary)
                                        .padding(.top, 2)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(TxPresentation.counterpartyName(entry.participant.counterpartyID, store: store))
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text("分摊 \(TxFormat.money(entry.participant.allocatedMinor, currency, hidden: services.isAmountHidden)) · 已收 \(TxFormat.money(entry.settledMinor, currency, hidden: services.isAmountHidden))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 6)
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text(entry.outstandingMinor == 0 ? "已结清" : "未结")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(entry.outstandingMinor == 0 ? Color.secondary : Color.orange)
                                        TxAmountText(minor: entry.outstandingMinor, currencyCode: currency, font: .subheadline, weight: .semibold)
                                    }
                                }
                                .contentShape(Rectangle())
                                .opacity(entry.outstandingMinor == 0 ? 0.6 : 1)
                            }
                            .buttonStyle(.plain)
                            .disabled(entry.outstandingMinor == 0)
                            .accessibilityAddTraits(participantID == entry.participant.id ? .isSelected : [])
                            .accessibilityIdentifier("settlement.participant.\(entry.participant.id.uuidString)")
                        }
                    } header: {
                        Text("选择结算参与人")
                    } footer: {
                        Text("仅可结算未结额大于 0 的参与人；累计结算不得超过其分摊金额。")
                    }
                } else {
                    Section {
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(TxPresentation.counterpartyName(shared.payerCounterpartyID, store: store))
                                    .font(.subheadline.weight(.medium))
                                Text("垫付联系人 · 本人应还 \(TxFormat.money(shared.ownMinor, currency, hidden: services.isAmountHidden))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 6)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("未结")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                TxAmountText(minor: otherPaidOutstanding, currencyCode: currency, font: .subheadline, weight: .semibold)
                            }
                        }
                        Text("已还 \(TxFormat.money(max(0, shared.ownMinor - otherPaidOutstanding), currency, hidden: services.isAmountHidden)) · 本次方向固定为还款，无需选择参与人。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } header: {
                        Text("垫付联系人")
                    }
                }
            }

            Section {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("结算金额")
                    Spacer(minLength: 6)
                    Text(currency)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    TextField("0.00", text: $amountText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .font(.title3.weight(.semibold))
                        .frame(minWidth: 104, maxWidth: 164)
                        .accessibilityIdentifier("settlement.amount")
                }
                TxInlineFieldError(message: amountError)
                HStack {
                    Text("最多可结算 \(TxFormat.money(selectedOutstanding, currency, hidden: services.isAmountHidden))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settlement.remaining")
                    Spacer()
                    Button("填入全部剩余") {
                        amountText = CurrencyCatalog.decimalString(minor: selectedOutstanding, currencyCode: currency)
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(selectedOutstanding <= 0)
                    .accessibilityIdentifier("settlement.fillRemaining")
                }
                if let parsedAmount, parsedAmount > 0, amountError == nil {
                    HStack {
                        Text("本次结算")
                            .font(.subheadline)
                        Spacer()
                        TxAmountText(minor: parsedAmount, currencyCode: currency, showSign: true, font: .subheadline, weight: .semibold)
                    }
                }
            } header: {
                Text("结算金额")
            } footer: {
                Text("支持多次部分结算，但单次与累计均不能超过剩余未结额；最终由账本校验并给出明确错误。")
            }

            Section {
                NavigationLink {
                    TxAccountPickerView(
                        selection: $accountID,
                        title: "选择结算现金账户",
                        currencyFilter: currency
                    )
                } label: {
                    TxFormValueRow(
                        title: isReceive ? "收款账户" : "还款账户",
                        value: selectedAccountText,
                        placeholder: accounts.isEmpty ? "没有同币种可用账户" : "请选择同币种账户"
                    )
                }
                .accessibilityIdentifier("settlement.account")
                if accounts.isEmpty {
                    Text("没有 \(currency) 币种的未归档普通账户；请先创建或恢复账户（不支持跨币种结算，跨币种请分别录入转账）。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text("仅可选择 \(currency) 币种未归档普通账户；系统分账往来账户由系统管理，不出现在选择中。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("现金账户")
            }

            Section {
                DatePicker(
                    "结算时间",
                    selection: $occurredAt,
                    in: ...Date(),
                    displayedComponents: [.date, .hourAndMinute]
                )
                .environment(\.timeZone, store.calendar.timeZone)
                .accessibilityIdentifier("settlement.date")
                TextField("备注（可选）", text: $note, axis: .vertical)
                    .lineLimit(1...3)
                    .accessibilityIdentifier("settlement.note")
            } header: {
                Text("时间与备注")
            }

            Section {
                if let reason = disabledReason {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settlement.disabledReason")
                }
                Button {
                    save()
                } label: {
                    HStack(spacing: 8) {
                        Spacer()
                        if isSaving {
                            ProgressView().tint(.white)
                            Text("保存中…")
                        } else {
                            Label("保存结算", systemImage: "checkmark.circle.fill")
                        }
                        Spacer()
                    }
                    .font(.headline)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving || disabledReason != nil)
                .accessibilityIdentifier("settlement.saveBottom")
                Text("保存使用本次打开表单时的稳定 requestID：失败重试或重复点击不会生成重复结算。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var selectedAccountText: String? {
        guard let accountID, let account = store.projection.accountsByID[accountID] else { return nil }
        return "\(account.name) · \(account.currencyCode)"
    }

    // MARK: - Actions

    private func selectParticipant(_ entry: TxShareOutstanding) {
        guard entry.outstandingMinor > 0 else { return }
        let previous = selectedOutstanding
        participantID = entry.participant.id
        let current = TxFormat.trimmed(amountText)
        if current.isEmpty || current == CurrencyCatalog.decimalString(minor: previous, currencyCode: currency) {
            amountText = CurrencyCatalog.decimalString(minor: entry.outstandingMinor, currencyCode: currency)
        }
    }

    private func loadIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        guard let tx = store.projection.transactionWinners[originalTransactionID], tx.deletedAt == nil else {
            loadMessage = "找不到原分账交易，可能已被删除或尚未同步完成。"
            return
        }
        guard tx.kind == .sharedExpense, let shared = tx.sharedExpenseDetails else {
            loadMessage = "仅个人分账交易可以发起结算。"
            return
        }
        if store.projection.invalidTransactionIDs.contains(originalTransactionID) {
            loadMessage = "原分账数据存在问题（未计入余额与统计），暂不能结算；请先修复原分账。"
            return
        }
        let code = shared.currencyCode
        let candidates = store.selectableAccounts(currencyCode: code, includeHidden: true)
        if let payer = shared.payerAccountID, candidates.contains(where: { $0.id == payer }) {
            accountID = payer
        } else {
            accountID = candidates.first?.id
        }
        occurredAt = store.now()
        let entries = TxShareMath.participantOutstanding(for: tx, in: store.projection.transactions)
        if shared.payerKind == .iPaid {
            if let first = entries.first(where: { $0.outstandingMinor > 0 }) {
                participantID = first.participant.id
                amountText = CurrencyCatalog.decimalString(minor: first.outstandingMinor, currencyCode: code)
            }
        } else {
            let outstanding = TxShareMath.otherPaidOutstanding(for: tx, in: store.projection.transactions)
            if outstanding > 0 {
                amountText = CurrencyCatalog.decimalString(minor: outstanding, currencyCode: code)
            }
        }
    }

    private func save() {
        guard !isSaving, let original, let shared else { return }
        errorMessage = nil
        do {
            let text = TxFormat.trimmed(amountText)
            guard !text.isEmpty else { throw TxEditorError("请填写结算金额") }
            let amount: Int64
            do {
                amount = try MoneyParser.parse(text, currencyCode: currency, allowNegative: false, allowZero: false)
            } catch {
                throw TxEditorError("结算金额格式有误：\(error.localizedDescription)")
            }
            if shared.payerKind == .iPaid {
                guard participantID != nil else { throw TxEditorError("请选择要结算的参与人") }
                guard amount <= selectedOutstanding else {
                    throw TxEditorError("剩余未结 \(TxFormat.money(selectedOutstanding, currency, hidden: services.isAmountHidden))，本次结算 \(TxFormat.money(amount, currency, hidden: services.isAmountHidden))，超出未结金额")
                }
            } else {
                guard amount <= otherPaidOutstanding else {
                    throw TxEditorError("剩余未结 \(TxFormat.money(otherPaidOutstanding, currency, hidden: services.isAmountHidden))，本次结算 \(TxFormat.money(amount, currency, hidden: services.isAmountHidden))，超出未结金额")
                }
            }
            guard let accountID else { throw TxEditorError("请选择同币种现金账户") }
            guard occurredAt <= store.now() else { throw TxEditorError("结算时间不能晚于当前时间") }
            var draft = TransactionDraft(kind: .sharedSettlement, occurredAt: occurredAt)
            draft.eventTimeZoneID = store.settings.reportingTimeZoneID
            let trimmedNote = TxFormat.trimmed(note)
            draft.note = trimmedNote.isEmpty ? nil : trimmedNote
            draft.source = .manual
            draft.amountMinor = amount
            draft.accountID = accountID
            draft.settlement = SharedSettlementDraft(
                originalTransactionID: original.logicalID,
                participantID: shared.payerKind == .iPaid ? participantID : nil
            )
            isSaving = true
            Task {
                do {
                    _ = try await store.createTransaction(draft, requestID: requestID)
                    isSaving = false
                    dismiss()
                } catch {
                    isSaving = false
                    errorMessage = error.localizedDescription
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
