import SwiftUI
import LedgerCore

/// 退款 / 收入冲回专用编辑 sheet：按原分类分配填写退款金额、同币种到账账户、日期与备注。
struct RefundEditorSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let originalTransactionID: UUID

    init(originalTransactionID: UUID) {
        self.originalTransactionID = originalTransactionID
    }

    @State private var original: TransactionAggregate?
    @State private var loadMessage: String?
    @State private var lineAmounts: [UUID: String] = [:]
    @State private var accountID: UUID?
    @State private var occurredAt = Date()
    @State private var note = ""
    @State private var requestID = UUID()
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var didLoad = false

    private var remainingLines: [TxRefundRemaining] {
        guard let original, original.kind == .expense || original.kind == .income else { return [] }
        return TxRefundMath.remaining(for: original, in: store.projection.transactions)
    }

    private var currency: String {
        original?.allocations.first?.currencyCode ?? original?.postings.first?.currencyCode ?? store.settings.defaultCurrencyCode
    }

    private var accounts: [Account] {
        store.selectableAccounts(currencyCode: currency, includeHidden: true)
    }

    private var isExpenseRefund: Bool { original?.kind == .expense }

    private var actionTitle: String { isExpenseRefund ? "退款" : "冲回" }

    private var hasAnyAmount: Bool {
        remainingLines.contains { !TxFormat.trimmed(lineAmounts[$0.allocationID] ?? "").isEmpty }
    }

    private var derivedTotal: Int64 {
        var total: Int64 = 0
        for line in remainingLines {
            if let value = parsedValue(line) { total = total &+ value }
        }
        return total
    }

    private var disabledReason: String? {
        guard let original else { return "找不到原交易" }
        if remainingLines.isEmpty { return "原交易没有可退款的正向分类分配" }
        if remainingLines.allSatisfy({ $0.remainingMinor == 0 }) { return "已全额\(actionTitle)" }
        for line in remainingLines {
            if let message = lineError(line) { return message }
        }
        if !hasAnyAmount { return "请填写至少一条分类\(actionTitle)金额" }
        if accountID == nil { return isExpenseRefund ? "请选择退款到账账户" : "请选择冲回扣款账户" }
        if occurredAt < original.occurredAt { return "\(actionTitle)发生时间不能早于原交易时间" }
        if occurredAt > store.now() { return "\(actionTitle)发生时间不能晚于当前时间" }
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
                        Text("正在加载原交易…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if remainingLines.allSatisfy({ $0.remainingMinor == 0 }) {
                    alreadyRefundedState
                } else {
                    content
                }
            }
            .navigationTitle(isExpenseRefund ? "发起退款" : "发起收入冲回")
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
                .accessibilityIdentifier("refund.cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
            if isSaving {
                ProgressView()
                    .accessibilityLabel("正在保存")
            } else {
                Button("保存") { save() }
                    .fontWeight(.semibold)
                    .disabled(loadMessage != nil || disabledReason != nil)
                    .accessibilityIdentifier("refund.save")
            }
        }
    }

    private func blockedState(_ message: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TxErrorBanner(message: message)
                    .accessibilityIdentifier("refund.blocked")
                if original?.kind == .sharedExpense {
                    Text("个人分账涉及其他参与人的权益：首版不支持自动退款。请先撤销相关结算、删除该分账，再按实际收付款重新录入；系统不会把他人退款自动算作你的收入。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Button("关闭") { dismiss() }
                    .frame(maxWidth: .infinity)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("refund.close")
            }
            .padding(16)
        }
    }

    private var alreadyRefundedState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TxEmptyStateView(
                    systemImage: "checkmark.seal.fill",
                    title: "该交易已全额\(actionTitle)",
                    message: "所有原分类分配的剩余可退金额均为 0；如需再次处理，请先删除对应\(actionTitle)记录。",
                    actionTitle: "关闭",
                    action: { dismiss() }
                )
                .accessibilityIdentifier("refund.fullyRefunded")
                if let original {
                    TxSectionCard(title: "原交易") {
                        originalSummary(original)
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
                        .accessibilityIdentifier("refund.errorBanner")
                }
            }

            if let original {
                Section {
                    originalSummary(original)
                    Text(isExpenseRefund
                         ? "支出退款是独立交易：链接原交易与原分类分配，增加所选同币种账户余额、冲减支出；不覆盖原交易发生时间。"
                         : "收入冲回是独立交易：链接原交易与原分类分配，减少所选同币种账户余额、冲减收入；不覆盖原交易发生时间。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("原交易")
                }
            }

            Section {
                ForEach(remainingLines) { line in
                    lineEditor(line)
                }
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Text("本次\(actionTitle)总额（派生）")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    TxAmountText(
                        minor: derivedTotal,
                        currencyCode: currency,
                        font: .headline,
                        weight: .bold,
                        color: hasAnyAmount ? .primary : .secondary
                    )
                }
                .accessibilityIdentifier("refund.total")
                Text("总额由各分类金额自动合计，不需手填；每行不能超过该分类剩余可退额，最终累计上限由账本按已退记录再次校验。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("\(actionTitle)分类明细")
            } footer: {
                Text("可退额 = 原分类分配金额 − 该分配已退/已冲回累计。支持多次部分\(actionTitle)，累计不得超过原始金额。")
            }

            Section {
                NavigationLink {
                    TxAccountPickerView(
                        selection: $accountID,
                        title: isExpenseRefund ? "选择退款到账账户" : "选择冲回扣款账户",
                        currencyFilter: currency
                    )
                } label: {
                    TxFormValueRow(
                        title: isExpenseRefund ? "到账账户" : "扣款账户",
                        value: selectedAccountText,
                        placeholder: accounts.isEmpty ? "没有同币种可用账户" : "请选择账户"
                    )
                }
                .accessibilityIdentifier("refund.account")
                if accounts.isEmpty {
                    Text("没有 \(currency) 币种的未归档普通账户；请先创建或恢复账户（不支持跨币种退款/冲回，跨币种请分别录入结算与转账）。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text("仅可选择 \(currency) 币种未归档账户；隐藏账户仍可用。跨币种退款/冲回请分别录入结算与转账。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(isExpenseRefund ? "退款到账账户" : "冲回扣款账户")
            }

            Section {
                DatePicker(
                    "\(actionTitle)时间",
                    selection: $occurredAt,
                    in: dateRange,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .environment(\.timeZone, store.calendar.timeZone)
                .accessibilityIdentifier("refund.date")
                Text("不得早于原交易时间，也不得晚于当前时间；\(actionTitle)按发生日期计入当期统计。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("备注（可选）", text: $note, axis: .vertical)
                    .lineLimit(1...3)
                    .accessibilityIdentifier("refund.note")
            } header: {
                Text("时间与备注")
            }

            Section {
                if let reason = disabledReason {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("refund.disabledReason")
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
                            Label("保存\(actionTitle)", systemImage: "checkmark.circle.fill")
                        }
                        Spacer()
                    }
                    .font(.headline)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving || disabledReason != nil)
                .accessibilityIdentifier("refund.saveBottom")
                Text("保存使用本次打开表单时的稳定 requestID：失败重试或重复点击不会生成重复\(actionTitle)。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var dateRange: ClosedRange<Date> {
        let now = store.now()
        let originalDate = original?.occurredAt ?? now
        let upper = max(now, originalDate)
        let lower = min(originalDate, upper)
        return lower...upper
    }

    private var selectedAccountText: String? {
        guard let accountID, let account = store.projection.accountsByID[accountID] else { return nil }
        return "\(account.name) · \(account.currencyCode)"
    }

    private func originalSummary(_ original: TransactionAggregate) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(TxPresentation.title(original, store: store))
                .font(.subheadline.weight(.semibold))
            Text("\(original.kind.title) · \(TxFormat.dateTime(original.occurredAt, calendar: store.calendar))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("原分类：\(TxPresentation.allocationCategories(original, store: store).joined(separator: "、"))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func lineEditor(_ line: TxRefundRemaining) -> some View {
        let hidden = services.isAmountHidden
        let categoryName = TxPresentation.categoryPath(line.categoryID, store: store)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(categoryName)
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 6)
                Text("可退 \(TxFormat.money(line.remainingMinor, currency, hidden: hidden))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(line.remainingMinor == 0 ? Color.secondary : Color.orange)
            }
            Text("原 \(TxFormat.money(line.originalMinor, currency, hidden: hidden)) · 已\(actionTitle) \(TxFormat.money(line.refundedMinor, currency, hidden: hidden)) · 剩余可退 \(TxFormat.money(line.remainingMinor, currency, hidden: hidden))")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if line.remainingMinor > 0 {
                HStack(spacing: 8) {
                    TextField("本次\(actionTitle)金额", text: Binding(
                        get: { lineAmounts[line.allocationID] ?? "" },
                        set: { lineAmounts[line.allocationID] = $0 }
                    ))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("refund.amount.\(line.allocationID.uuidString)")
                    Text(currency)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Button("填入剩余") {
                        lineAmounts[line.allocationID] = CurrencyCatalog.decimalString(minor: line.remainingMinor, currencyCode: currency)
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("refund.fill.\(line.allocationID.uuidString)")
                }
                TxInlineFieldError(message: lineError(line))
            } else {
                Text("该分类已\(actionTitle)完")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Parsing

    private func parsedValue(_ line: TxRefundRemaining) -> Int64? {
        let text = TxFormat.trimmed(lineAmounts[line.allocationID] ?? "")
        guard !text.isEmpty else { return nil }
        return try? MoneyParser.parse(text, currencyCode: currency, allowNegative: false, allowZero: false)
    }

    private func lineError(_ line: TxRefundRemaining) -> String? {
        let text = TxFormat.trimmed(lineAmounts[line.allocationID] ?? "")
        guard !text.isEmpty else { return nil }
        let value: Int64
        do {
            value = try MoneyParser.parse(text, currencyCode: currency, allowNegative: false, allowZero: false)
        } catch {
            return error.localizedDescription
        }
        if value > line.remainingMinor {
            return "超出剩余可退额 \(TxFormat.money(line.remainingMinor, currency, hidden: services.isAmountHidden))"
        }
        return nil
    }

    // MARK: - Load / Save

    private func loadIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        guard let tx = store.projection.transactionWinners[originalTransactionID], tx.deletedAt == nil else {
            loadMessage = "找不到原交易，可能已被删除或尚未同步完成。"
            return
        }
        if tx.kind == .sharedExpense {
            loadMessage = "分账交易首版不支持自动退款：请先撤销相关结算，再删除该分账并按实际收付款重新录入。"
            return
        }
        guard tx.kind == .expense || tx.kind == .income else {
            loadMessage = "仅支出或收入交易可退款/冲回；转账、校准、退款与结算不能再次退款。"
            return
        }
        if store.projection.invalidTransactionIDs.contains(originalTransactionID) {
            loadMessage = "原交易数据存在问题（未计入余额与统计），暂不能退款/冲回；请先修复原交易。"
            return
        }
        original = tx
        let code = tx.allocations.first?.currencyCode ?? tx.postings.first?.currencyCode ?? store.settings.defaultCurrencyCode
        let candidates = store.selectableAccounts(currencyCode: code, includeHidden: true)
        if let postingAccount = tx.postings.first(where: { $0.role == .account })?.accountID,
           candidates.contains(where: { $0.id == postingAccount }) {
            accountID = postingAccount
        } else {
            accountID = candidates.first?.id
        }
        let now = store.now()
        occurredAt = min(max(now, tx.occurredAt), max(now, tx.occurredAt))
    }

    private func save() {
        guard !isSaving, let original else { return }
        errorMessage = nil
        var lines: [RefundLineDraft] = []
        var total: Int64 = 0
        do {
            for line in remainingLines {
                let text = TxFormat.trimmed(lineAmounts[line.allocationID] ?? "")
                if text.isEmpty { continue }
                let name = TxPresentation.categoryPath(line.categoryID, store: store)
                let amount: Int64
                do {
                    amount = try MoneyParser.parse(text, currencyCode: currency, allowNegative: false, allowZero: false)
                } catch {
                    throw TxEditorError("分类“\(name)”的\(actionTitle)金额格式有误：\(error.localizedDescription)")
                }
                if amount > line.remainingMinor {
                    throw TxEditorError("分类“\(name)”剩余可退 \(TxFormat.money(line.remainingMinor, currency, hidden: services.isAmountHidden))，本次填写 \(TxFormat.money(amount, currency, hidden: services.isAmountHidden))，超出可退金额")
                }
                do {
                    total = try MoneyMath.add(total, amount)
                } catch {
                    throw TxEditorError("\(actionTitle)总额超出可精确表示的范围")
                }
                lines.append(RefundLineDraft(originalAllocationID: line.allocationID, amountMinor: amount, note: nil))
            }
            guard !lines.isEmpty else { throw TxEditorError("请填写至少一条分类\(actionTitle)金额") }
            guard let accountID else { throw TxEditorError(isExpenseRefund ? "请选择退款到账账户" : "请选择冲回扣款账户") }
            let now = store.now()
            guard occurredAt >= original.occurredAt else { throw TxEditorError("\(actionTitle)发生时间不能早于原交易时间") }
            guard occurredAt <= now else { throw TxEditorError("\(actionTitle)发生时间不能晚于当前时间") }
            var draft = TransactionDraft(kind: .refund, occurredAt: occurredAt)
            draft.eventTimeZoneID = store.settings.reportingTimeZoneID
            let trimmedNote = TxFormat.trimmed(note)
            draft.note = trimmedNote.isEmpty ? nil : trimmedNote
            draft.source = .manual
            draft.amountMinor = total
            draft.accountID = accountID
            draft.refundOriginalTransactionID = original.logicalID
            draft.refundLines = lines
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
