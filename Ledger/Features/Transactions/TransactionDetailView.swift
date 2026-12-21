import SwiftUI
import LedgerCore

/// 交易详情：展示主金额、各账户变动、分类明细、标签、商家、备注、来源、关联退款/结算、分账与周期来源。
/// 不自带 NavigationStack（由 BillsView push 或根视图包在 NavigationStack 中展示）。
struct TransactionDetailView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let transactionID: UUID

    @State private var isEditPresented = false
    @State private var isRefundPresented = false
    @State private var isSettlementPresented = false
    @State private var showDeleteConfirm = false
    @State private var deleteRequestID: UUID?
    @State private var undoRequestID: UUID?
    @State private var errorMessage: String?
    @State private var isWorking = false

    /// 与 `TransactionValidator` 的可退/可结算上限口径一致：只统计有效（已通过完整性审计）的交易。
    /// 非法退款/结算不参与上限与展示；删除等依赖保护仍由 store 自己按非删除聚合校验。
    private var validTransactions: [TransactionAggregate] {
        store.projection.transactions
    }

    private var transaction: TransactionAggregate? {
        store.projection.transactionWinners[transactionID]
    }

    private var invalidIssues: [ProjectionIntegrityIssue] {
        store.projection.issues.filter { $0.logicalID == transactionID }
    }

    private var isInvalid: Bool {
        store.projection.invalidTransactionIDs.contains(transactionID)
    }

    var body: some View {
        Group {
            if let tx = transaction {
                if tx.deletedAt != nil {
                    deletedState(tx)
                } else {
                    detailContent(tx)
                }
            } else {
                notFoundState
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("交易详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { detailToolbar }
        .sheet(isPresented: $isEditPresented) {
            TransactionEditorSheet(existingTransactionID: transactionID)
        }
        .sheet(isPresented: $isRefundPresented) {
            RefundEditorSheet(originalTransactionID: transactionID)
        }
        .sheet(isPresented: $isSettlementPresented) {
            SettlementEditorSheet(originalTransactionID: transactionID)
        }
        .confirmationDialog(
            "删除这笔交易？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除交易", role: .destructive) {
                performDelete()
            }
            .accessibilityIdentifier("transactionDetail.confirmDelete")
            Button("取消", role: .cancel) {
                deleteRequestID = nil
            }
        } message: {
            Text("删除会使该交易的全部账户变动、分类分配与统计同时失效；如存在关联退款或分账结算会被阻止并说明原因。删除后可在本页撤销恢复。")
        }
        .alert(
            "操作未完成",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(TxFormat.privacySafe(errorMessage ?? "", hidden: services.isAmountHidden))
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        if let tx = transaction, tx.deletedAt == nil {
            if canEdit(tx) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isInvalid ? "编辑修复" : "编辑") {
                        isEditPresented = true
                    }
                    .accessibilityIdentifier("transactionDetail.edit")
                }
            }
        }
    }

    private func canEdit(_ tx: TransactionAggregate) -> Bool {
        guard tx.deletedAt == nil else { return false }
        guard tx.kind.isManuallyCreatable else { return false }
        return editBlockedReason(tx) == nil
    }

    private func editBlockedReason(_ tx: TransactionAggregate) -> String? {
        if tx.kind == .expense || tx.kind == .income {
            let refunds = TransactionValidator.linkedRefunds(for: tx.logicalID, in: validTransactions, excluding: tx.logicalID)
            if !refunds.isEmpty {
                return "该交易有 \(refunds.count) 笔关联退款/冲回，需先删除关联退款后才能编辑。"
            }
        }
        if tx.kind == .sharedExpense {
            let settlements = TransactionValidator.linkedSettlements(for: tx.logicalID, in: validTransactions, excluding: tx.logicalID)
            if !settlements.isEmpty {
                return "该分账有 \(settlements.count) 笔关联结算，需先删除关联结算后才能编辑。"
            }
        }
        return nil
    }

    // MARK: - States

    private var notFoundState: some View {
        ScrollView {
            VStack(spacing: 16) {
                TxEmptyStateView(
                    systemImage: "questionmark.folder",
                    title: "找不到这笔交易",
                    message: "它可能来自已失效的数据集、尚未同步完成的记录，或当前数据已被恢复替换。",
                    actionTitle: "返回",
                    action: { dismiss() }
                )
                .accessibilityIdentifier("transactionDetail.notFound")
            }
            .padding(16)
        }
    }

    private func deletedState(_ tx: TransactionAggregate) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TxSectionCard(title: nil) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "trash.circle.fill")
                                .font(.system(size: 38))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("交易已删除")
                                    .font(.headline)
                                    .accessibilityIdentifier("transactionDetail.deleted")
                                Text("删除于 \(TxFormat.dateTime(tx.deletedAt ?? tx.updatedAt, calendar: store.calendar))")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text("该交易的全部账户变动、分类分配、退款与分账关联均已失效，不再计入余额、统计、预算与导出。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("摘要：\(TxPresentation.title(tx, store: store)) · \(tx.kind.title) · \(TxFormat.dateTime(tx.occurredAt, calendar: store.calendar))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if isWorking {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("正在处理…")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 10) {
                            Button {
                                undoDelete()
                            } label: {
                                Label("撤销删除", systemImage: "arrow.uturn.backward")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isWorking)
                            .accessibilityIdentifier("transactionDetail.undoDelete")

                            Button("返回") { dismiss() }
                                .buttonStyle(.bordered)
                        }
                    }
                }
                if isInvalid {
                    let messages = invalidIssues.map(\.message)
                    TxErrorBanner(
                        message: "该交易当前存在数据问题（撤销后仍需修复）：\n" + TxFormat.privacySafe(messages.isEmpty ? "数据完整性校验未通过" : messages.joined(separator: "\n"), hidden: services.isAmountHidden)
                    )
                }
            }
            .padding(16)
        }
    }

    // MARK: - Main content

    @ViewBuilder
    private func detailContent(_ tx: TransactionAggregate) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if isInvalid {
                    invalidSection(tx)
                }
                heroCard(tx)
                if let reason = editBlockedReason(tx) {
                    TxInfoBanner(message: reason, systemImage: "lock.fill", tint: .secondary)
                        .accessibilityIdentifier("transactionDetail.editBlocked")
                }
                sourceSection(tx)
                accountChangesSection(tx)
                amountDetailsSection(tx)
                allocationSection(tx)
                if tx.kind == .expense || tx.kind == .income {
                    refundSection(tx)
                }
                if tx.kind == .sharedExpense {
                    sharedSection(tx)
                }
                if let key = tx.occurrenceKey {
                    recurringSourceSection(tx, occurrenceKey: key)
                }
                actionSection(tx)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    // MARK: Invalid banner

    private func invalidSection(_ tx: TransactionAggregate) -> some View {
        let messages = invalidIssues.map(\.message)
        let detail = messages.isEmpty ? "数据完整性校验未通过，本交易不参与余额、统计、预算与导出。" : messages.joined(separator: "\n")
        return VStack(alignment: .leading, spacing: 8) {
            TxErrorBanner(message: "该交易存在数据问题，未计入余额与统计：\n" + TxFormat.privacySafe(detail, hidden: services.isAmountHidden))
                .accessibilityIdentifier("transactionDetail.invalid")
            if canEdit(tx) {
                Button {
                    isEditPresented = true
                } label: {
                    Label("编辑修复", systemImage: "wrench.and.screwdriver")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("transactionDetail.fix")
            } else if !tx.kind.isManuallyCreatable {
                Text("退款/分账结算由专用流程维护，不支持常规编辑；可删除后通过原交易重新发起。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if let reason = editBlockedReason(tx) {
                Text("\(reason) 请先处理上方关联项后再修复。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Hero

    private func heroCard(_ tx: TransactionAggregate) -> some View {
        let lines = TxPresentation.amountLines(tx, store: store)
        return TxSectionCard(title: nil) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(TxPresentation.kindTint(tx.kind).opacity(0.16))
                            .frame(width: 46, height: 46)
                        Image(systemName: TxPresentation.kindSymbol(tx.kind))
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(TxPresentation.kindTint(tx.kind))
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(TxPresentation.title(tx, store: store))
                            .font(.title3.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(tx.kind.title) · \(TxFormat.dateTime(tx.occurredAt, calendar: store.calendar))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if isInvalid {
                            Label("未计入余额与统计", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                    }
                    Spacer(minLength: 0)
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("主金额")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(lines) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let label = line.label {
                                Text(label)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 6)
                            TxAmountText(
                                minor: line.minor,
                                currencyCode: line.currencyCode,
                                showSign: true,
                                font: .title3,
                                weight: .bold,
                                color: line.minor > 0 ? .green : .primary
                            )
                        }
                        .accessibilityIdentifier("transactionDetail.amount.\(line.id)")
                    }
                }
            }
        }
        .accessibilityIdentifier("transactionDetail.hero")
    }

    // MARK: Source / metadata

    private func sourceSection(_ tx: TransactionAggregate) -> some View {
        TxSectionCard(title: "基本信息") {
            VStack(alignment: .leading, spacing: 8) {
                detailRow("类型") {
                    Text(tx.kind.title)
                        .font(.subheadline)
                }
                detailRow("时间") {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(TxFormat.dateTime(tx.occurredAt, calendar: store.calendar))
                            .font(.subheadline)
                        Text("报表时区 \(store.settings.reportingTimeZoneID) · 记录时区 \(tx.eventTimeZoneID)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                detailRow("来源") {
                    Text(sourceDescription(tx))
                        .font(.subheadline)
                }
                detailRow("商家 / 交易对象") {
                    Text(tx.counterpartyID.map { TxPresentation.counterpartyName($0, store: store) } ?? "未指定")
                        .font(.subheadline)
                        .foregroundStyle(tx.counterpartyID == nil ? .secondary : .primary)
                }
                detailRow("标签") {
                    if tx.tagIDs.isEmpty {
                        Text("无标签")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(TxPresentation.tagNames(tx, store: store).enumerated()), id: \.offset) { _, name in
                                TxTagChip(text: name)
                            }
                        }
                    }
                }
                detailRow("备注") {
                    let note = tx.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if note.isEmpty {
                        Text("无备注")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(note)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                if let templateID = tx.templateID {
                    detailRow("模板") {
                        Text(store.projection.templates.first(where: { $0.id == templateID })?.name ?? "已删除的模板")
                            .font(.subheadline)
                    }
                }
            }
        }
    }

    private func sourceDescription(_ tx: TransactionAggregate) -> String {
        switch tx.source {
        case .manual:
            return "手动记账"
        case .template:
            return "快速记账模板"
        case .recurring:
            return "周期规则自动生成"
        case .importFile:
            if let batchID = tx.importBatchID, let batch = store.projection.importBatches.first(where: { $0.id == batchID }) {
                return "导入 · \(batch.sourceName ?? batch.format)"
            }
            return "文件导入"
        case .shortcut:
            return "快捷指令"
        }
    }

    // MARK: Accounts

    private func accountChangesSection(_ tx: TransactionAggregate) -> some View {
        TxSectionCard(title: "账户变动（\(tx.postings.count) 项）") {
            if tx.postings.isEmpty {
                Text("没有账户变动记录（数据可能不完整）。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(tx.postings) { posting in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(TxPresentation.accountName(posting.accountID, store: store))
                                        .font(.subheadline.weight(.medium))
                                    if store.projection.accountsByID[posting.accountID]?.isSystem == true {
                                        Text("系统分账")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color(.tertiarySystemFill), in: Capsule())
                                    }
                                }
                                Text(posting.role.title + " · 该账户一端金额")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 6)
                            TxAmountText(
                                minor: posting.signedAmountMinor,
                                currencyCode: posting.currencyCode,
                                showSign: true,
                                font: .subheadline,
                                weight: .semibold,
                                color: posting.signedAmountMinor > 0 ? .green : .primary
                            )
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("transactionDetail.posting.\(posting.id.uuidString)")
                        if posting.id != tx.postings.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    // MARK: Kind-specific details

    @ViewBuilder
    private func amountDetailsSection(_ tx: TransactionAggregate) -> some View {
        switch tx.kind {
        case .transfer:
            transferDetailsSection(tx)
        case .adjustment:
            adjustmentDetailsSection(tx)
        case .sharedExpense:
            sharedExpenseFactsSection(tx)
        case .refund:
            refundFactsSection(tx)
        case .sharedSettlement:
            settlementFactsSection(tx)
        case .expense, .income:
            EmptyView()
        }
    }

    private func transferDetailsSection(_ tx: TransactionAggregate) -> some View {
        TxSectionCard(title: "转账明细") {
            if let details = tx.transferDetails {
                VStack(alignment: .leading, spacing: 8) {
                    detailRow("转出账户") {
                        Text(TxPresentation.accountName(details.sourceAccountID, store: store))
                            .font(.subheadline)
                    }
                    detailRow("转出金额") {
                        TxAmountText(minor: details.sourceAmountMinor, currencyCode: details.sourceCurrencyCode, showSign: true, font: .subheadline, weight: .semibold)
                    }
                    detailRow("转入账户") {
                        Text(TxPresentation.accountName(details.targetAccountID, store: store))
                            .font(.subheadline)
                    }
                    detailRow("转入金额") {
                        TxAmountText(minor: details.targetAmountMinor, currencyCode: details.targetCurrencyCode, showSign: true, font: .subheadline, weight: .semibold)
                    }
                    if details.sourceCurrencyCode == details.targetCurrencyCode {
                        Text("同币种转账：两端金额相等；转账本金不计收入支出。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !services.isAmountHidden, let rate = exchangeRateText(details) {
                        Text(rate)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("transactionDetail.exchangeRate")
                    } else if services.isAmountHidden {
                        Text("跨币种转账：汇率辅助已随金额一并隐藏；最终以两端确认金额为准。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let fee = details.fee {
                        Divider()
                        detailRow("手续费账户") {
                            Text(TxPresentation.accountName(fee.accountID, store: store))
                                .font(.subheadline)
                        }
                        detailRow("手续费") {
                            TxAmountText(minor: fee.amountMinor, currencyCode: fee.currencyCode, showSign: true, font: .subheadline, weight: .semibold)
                        }
                        detailRow("手续费分类") {
                            Text(TxPresentation.categoryPath(fee.categoryID, store: store))
                                .font(.subheadline)
                        }
                        if let note = fee.note, !note.isEmpty {
                            detailRow("手续费备注") {
                                Text(note).font(.subheadline)
                            }
                        }
                        Text("手续费作为独立支出计入分类统计，不计入转账本金。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("无手续费。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("缺少转账明细（数据可能不完整）。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func exchangeRateText(_ details: TransferDetails) -> String? {
        guard details.sourceCurrencyCode != details.targetCurrencyCode else { return nil }
        let sourceText = CurrencyCatalog.decimalString(minor: details.sourceAmountMinor, currencyCode: details.sourceCurrencyCode)
        let targetText = CurrencyCatalog.decimalString(minor: details.targetAmountMinor, currencyCode: details.targetCurrencyCode)
        guard let source = Decimal(string: sourceText), source > 0, let target = Decimal(string: targetText) else { return nil }
        let rate = target / source
        let formatted = MoneyParser.formatRate(rate, maxFractionDigits: 6)
        return "参考汇率：1 \(details.sourceCurrencyCode) ≈ \(formatted) \(details.targetCurrencyCode)（仅展示辅助，最终以两端确认金额为准）"
    }

    private func adjustmentDetailsSection(_ tx: TransactionAggregate) -> some View {
        TxSectionCard(title: "余额校准明细") {
            if let details = tx.adjustmentDetails {
                VStack(alignment: .leading, spacing: 8) {
                    detailRow("校准账户") {
                        Text(TxPresentation.accountName(details.accountID, store: store))
                            .font(.subheadline)
                    }
                    detailRow("账面余额") {
                        TxAmountText(minor: details.bookBalanceMinor, currencyCode: postingCurrency(tx), font: .subheadline)
                    }
                    detailRow("实际余额") {
                        TxAmountText(minor: details.actualBalanceMinor, currencyCode: postingCurrency(tx), font: .subheadline)
                    }
                    detailRow("校准差额") {
                        TxAmountText(minor: details.differenceMinor, currencyCode: postingCurrency(tx), showSign: true, font: .subheadline, weight: .semibold)
                    }
                    if let reason = details.reason, !reason.isEmpty {
                        detailRow("原因") {
                            Text(reason).font(.subheadline)
                        }
                    }
                    Text("账面余额为保存时的快照（不含本次校准）；校准差额直接计入账户余额，不计收入支出与预算。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("缺少校准明细（数据可能不完整）。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func postingCurrency(_ tx: TransactionAggregate) -> String {
        tx.postings.first?.currencyCode ?? tx.primaryCurrencyCode
    }

    private func sharedExpenseFactsSection(_ tx: TransactionAggregate) -> some View {
        TxSectionCard(title: "分账信息") {
            if let shared = tx.sharedExpenseDetails {
                VStack(alignment: .leading, spacing: 8) {
                    detailRow("模式") {
                        Text(shared.payerKind.title)
                            .font(.subheadline)
                    }
                    detailRow("币种") {
                        Text(shared.currencyCode)
                            .font(.subheadline)
                    }
                    if shared.payerKind == .iPaid {
                        detailRow("付款账户") {
                            Text(TxPresentation.accountName(shared.payerAccountID, store: store))
                                .font(.subheadline)
                        }
                    } else {
                        detailRow("垫付联系人") {
                            Text(TxPresentation.counterpartyName(shared.payerCounterpartyID, store: store))
                                .font(.subheadline)
                        }
                    }
                    detailRow("分账总额") {
                        TxAmountText(minor: shared.totalMinor, currencyCode: shared.currencyCode, font: .subheadline, weight: .semibold)
                    }
                    detailRow("本人份额") {
                        TxAmountText(minor: shared.ownMinor, currencyCode: shared.currencyCode, font: .subheadline, weight: .semibold)
                    }
                    Text(shared.payerKind == .iPaid ? "我先付：付款账户减少总额，系统应收增加他人份额，仅本人份额计入支出。" : "别人先付：仅本人份额计入支出，应付增加本人份额；不记录他人份额为本人资产负债。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("缺少分账信息（数据可能不完整）。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func refundFactsSection(_ tx: TransactionAggregate) -> some View {
        TxSectionCard(title: "退款 / 冲回明细") {
            if let details = tx.refundDetails {
                VStack(alignment: .leading, spacing: 8) {
                    detailRow("类型") {
                        Text(details.originalKind == .income ? "收入冲回（减少收入）" : "支出退款（减少支出）")
                            .font(.subheadline)
                    }
                    detailRow("原交易") {
                        NavigationLink {
                            TransactionDetailView(transactionID: details.originalTransactionID)
                        } label: {
                            HStack(spacing: 4) {
                                Text("查看原交易")
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                            }
                            .font(.subheadline.weight(.medium))
                        }
                        .accessibilityIdentifier("transactionDetail.original")
                    }
                    detailRow("到账账户") {
                        Text(TxPresentation.accountName(tx.postings.first(where: { $0.role == .account })?.accountID, store: store))
                            .font(.subheadline)
                    }
                    Text("退款/冲回按原分类逐项抵扣，不覆盖原交易时间；列表与统计按本交易发生日期计入。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("缺少退款明细（数据可能不完整）。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func settlementFactsSection(_ tx: TransactionAggregate) -> some View {
        TxSectionCard(title: "结算明细") {
            if let details = tx.settlementDetails {
                VStack(alignment: .leading, spacing: 8) {
                    detailRow("方向") {
                        Text(details.direction == .receive ? "收款（应收到账）" : "还款（偿还垫付）")
                            .font(.subheadline)
                    }
                    detailRow("对象") {
                        Text(TxPresentation.counterpartyName(details.counterpartyID, store: store))
                            .font(.subheadline)
                    }
                    detailRow("金额") {
                        TxAmountText(minor: details.amountMinor, currencyCode: details.currencyCode, showSign: true, font: .subheadline, weight: .semibold)
                    }
                    detailRow("现金账户") {
                        Text(TxPresentation.accountName(tx.postings.first(where: { $0.role == .account })?.accountID, store: store))
                            .font(.subheadline)
                    }
                    detailRow("原分账") {
                        NavigationLink {
                            TransactionDetailView(transactionID: details.originalTransactionID)
                        } label: {
                            HStack(spacing: 4) {
                                Text("查看原分账")
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                            }
                            .font(.subheadline.weight(.medium))
                        }
                        .accessibilityIdentifier("transactionDetail.originalShared")
                    }
                    Text("分账结算不计收入支出与预算：应收到账使现金增加、应收减少；偿还可使现金减少、应付增加（向零）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("缺少结算明细（数据可能不完整）。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Allocations

    @ViewBuilder
    private func allocationSection(_ tx: TransactionAggregate) -> some View {
        if !tx.allocations.isEmpty {
            let title: String = {
                switch tx.kind {
                case .refund: return "退款 / 冲回分类明细"
                case .sharedExpense: return "本人份额分类明细"
                case .transfer: return "手续费支出分配"
                default: return tx.allocations.count > 1 ? "分类明细 · 拆分 \(tx.allocations.count) 项" : "分类明细"
                }
            }()
            TxSectionCard(title: title) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(tx.allocations) { allocation in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(TxPresentation.categoryPath(allocation.categoryID, store: store))
                                    .font(.subheadline.weight(.medium))
                                Text(allocation.direction.title + (allocation.originalAllocationID == nil ? "" : " · 对应原分配"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let note = allocation.note, !note.isEmpty {
                                    Text(note)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 6)
                            TxAmountText(
                                minor: allocation.signedAmountMinor,
                                currencyCode: allocation.currencyCode,
                                font: .subheadline,
                                weight: .semibold,
                                color: allocation.signedAmountMinor < 0 ? .green : .primary
                            )
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("transactionDetail.allocation.\(allocation.id.uuidString)")
                        if allocation.id != tx.allocations.last?.id {
                            Divider()
                        }
                    }
                    if tx.allocations.count > 1 {
                        Text("拆分仅分配分类金额，账户资金只变动一次；各明细精确合计等于主金额。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: Refunds

    private func refundSection(_ tx: TransactionAggregate) -> some View {
        let remainingLines = TxRefundMath.remaining(for: tx, in: validTransactions)
        let linked = TxRefundMath.linkedRefunds(for: tx.logicalID, in: validTransactions)
        let totalOriginal = remainingLines.reduce(Int64(0)) { $0 &+ $1.originalMinor }
        let totalRefunded = remainingLines.reduce(Int64(0)) { $0 &+ $1.refundedMinor }
        let totalRemaining = remainingLines.reduce(Int64(0)) { $0 &+ $1.remainingMinor }
        let currency = tx.allocations.first?.currencyCode ?? tx.primaryCurrencyCode
        return TxSectionCard(title: tx.kind == .income ? "冲回记录" : "退款记录") {
            VStack(alignment: .leading, spacing: 10) {
                if remainingLines.isEmpty {
                    Text("该交易没有可退款的正向分类分配。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(alignment: .top, spacing: 14) {
                        refundStat("原始金额", totalOriginal, currency)
                        refundStat("已退 / 已冲回", totalRefunded, currency)
                        refundStat("剩余可退", totalRemaining, currency)
                    }
                    ForEach(remainingLines) { line in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(TxPresentation.categoryPath(line.categoryID, store: store))
                                    .font(.caption.weight(.medium))
                                Text("原 \(TxFormat.money(line.originalMinor, currency, hidden: services.isAmountHidden)) · 已退 \(TxFormat.money(line.refundedMinor, currency, hidden: services.isAmountHidden))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Text("可退 \(TxFormat.money(line.remainingMinor, currency, hidden: services.isAmountHidden))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if !linked.isEmpty {
                    Divider()
                    ForEach(linked) { item in
                        linkedTransactionRow(
                            item,
                            title: item.kind == .refund ? "退款" : "冲回",
                            identifier: "transactionDetail.linkedRefund.\(item.logicalID.uuidString)"
                        )
                    }
                }
                if totalRemaining > 0 {
                    Button {
                        isRefundPresented = true
                    } label: {
                        Label(tx.kind == .income ? "发起收入冲回" : "发起退款 / 冲回", systemImage: "arrow.uturn.backward.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isInvalid)
                    .accessibilityIdentifier("transactionDetail.refund")
                    if isInvalid {
                        Text("该交易数据存在问题，暂不能发起退款/冲回；请先修复。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if !remainingLines.isEmpty {
                    Label("已全额\(tx.kind == .income ? "冲回" : "退款")", systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("transactionDetail.fullyRefunded")
                }
            }
        }
    }

    private func refundStat(_ label: String, _ minor: Int64, _ currency: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            TxAmountText(minor: minor, currencyCode: currency, font: .subheadline, weight: .semibold)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func linkedTransactionRow(_ item: TransactionAggregate, title: String, identifier: String) -> some View {
        let lines = TxPresentation.amountLines(item, store: store)
        let totalMinor = item.refundDetails?.lines.reduce(Int64(0)) { $0 &+ $1.amountMinor } ?? item.settlementDetails?.amountMinor ?? 0
        let currency = item.refundDetails?.lines.first.flatMap { _ in item.allocations.first?.currencyCode } ?? item.primaryCurrencyCode
        return NavigationLink {
            TransactionDetailView(transactionID: item.logicalID)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: TxPresentation.kindSymbol(item.kind))
                    .foregroundStyle(TxPresentation.kindTint(item.kind))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(TxFormat.dateTime(item.occurredAt, calendar: store.calendar))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                TxAmountText(
                    minor: totalMinor,
                    currencyCode: currency,
                    font: .subheadline,
                    weight: .semibold,
                    color: .primary
                )
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                if lines.isEmpty { EmptyView() }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Shared settlements

    private func sharedSection(_ tx: TransactionAggregate) -> some View {
        let shared = tx.sharedExpenseDetails
        let outstanding = TxShareMath.participantOutstanding(for: tx, in: validTransactions)
        let otherPaidOutstanding = TxShareMath.otherPaidOutstanding(for: tx, in: validTransactions)
        let totalOutstanding = TxShareMath.totalOutstanding(for: tx, in: validTransactions)
        let settlements = TxShareMath.linkedSettlements(for: tx.logicalID, in: validTransactions)
        let currency = shared?.currencyCode ?? tx.primaryCurrencyCode
        return TxSectionCard(title: "分账参与人与结算") {
            VStack(alignment: .leading, spacing: 10) {
                if let shared {
                    if shared.payerKind == .iPaid {
                        ForEach(outstanding) { item in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(TxPresentation.counterpartyName(item.participant.counterpartyID, store: store))
                                        .font(.subheadline.weight(.medium))
                                    Text("分摊 \(TxFormat.money(item.participant.allocatedMinor, currency, hidden: services.isAmountHidden)) · 已收 \(TxFormat.money(item.settledMinor, currency, hidden: services.isAmountHidden))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 6)
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(item.outstandingMinor == 0 ? "已结清" : "未结")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(item.outstandingMinor == 0 ? Color.secondary : Color.orange)
                                    TxAmountText(minor: item.outstandingMinor, currencyCode: currency, font: .subheadline, weight: .semibold)
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("transactionDetail.participant.\(item.participant.id.uuidString)")
                            if item.id != outstanding.last?.id { Divider() }
                        }
                    } else {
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
                                Text(otherPaidOutstanding == 0 ? "已结清" : "未结")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(otherPaidOutstanding == 0 ? Color.secondary : Color.orange)
                                TxAmountText(minor: otherPaidOutstanding, currencyCode: currency, font: .subheadline, weight: .semibold)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("transactionDetail.payerOutstanding")
                    }
                    if !settlements.isEmpty {
                        Divider()
                        Text("结算记录（\(settlements.count) 笔）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(settlements) { item in
                            linkedTransactionRow(
                                item,
                                title: item.settlementDetails?.direction == .receive ? "收款" : "还款",
                                identifier: "transactionDetail.linkedSettlement.\(item.logicalID.uuidString)"
                            )
                        }
                    }
                    if totalOutstanding > 0 {
                        Button {
                            isSettlementPresented = true
                        } label: {
                            Label("分账结算", systemImage: "checkmark.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isInvalid)
                        .accessibilityIdentifier("transactionDetail.settle")
                        if isInvalid {
                            Text("该分账数据存在问题，暂不能结算；请先修复。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Label("该分账已全部结清", systemImage: "checkmark.seal.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("transactionDetail.settled")
                    }
                } else {
                    Text("缺少分账信息（数据可能不完整）。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Recurring source

    private func recurringSourceSection(_ tx: TransactionAggregate, occurrenceKey: String) -> some View {
        let ruleID = tx.recurringRuleID ?? RecurringEngine.ruleID(fromOccurrenceKey: occurrenceKey)
        let rule = ruleID.flatMap { id in store.projection.recurringRules.first(where: { $0.id == id }) }
        let scheduledAt = RecurringEngine.scheduledAt(fromOccurrenceKey: occurrenceKey) ?? tx.occurredAt
        return TxSectionCard(title: "周期来源") {
            VStack(alignment: .leading, spacing: 8) {
                detailRow("规则") {
                    Text(rule?.name ?? "已删除的周期规则")
                        .font(.subheadline)
                }
                detailRow("计划时间") {
                    Text(TxFormat.dateTime(scheduledAt, calendar: store.calendar))
                        .font(.subheadline)
                }
                detailRow("实例标识") {
                    Text(occurrenceKey)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if rule != nil {
                    Text("该交易由周期规则按计划时间生成；修改规则只影响未来实例，本交易独立保留。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let ruleID {
                    NavigationLink {
                        RecurringOccurrencesView(ruleID: ruleID, title: rule?.name ?? "已删除的周期规则")
                    } label: {
                        Label("查看周期记录与已生成历史", systemImage: "repeat")
                            .font(.subheadline.weight(.medium))
                    }
                    .accessibilityIdentifier("transactionDetail.recurringHistory")
                }
            }
        }
    }

    // MARK: Actions

    private func actionSection(_ tx: TransactionAggregate) -> some View {
        VStack(spacing: 10) {
            if canEdit(tx) {
                Button {
                    isEditPresented = true
                } label: {
                    Label(isInvalid ? "编辑修复" : "编辑交易", systemImage: "pencil")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("transactionDetail.editBottom")
            }
            if tx.kind == .refund || tx.kind == .sharedSettlement {
                Text("退款/冲回与分账结算由专用流程维护，不支持常规编辑；可删除后从原交易重新发起。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(role: .destructive) {
                if deleteRequestID == nil { deleteRequestID = UUID() }
                showDeleteConfirm = true
            } label: {
                if isWorking {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在删除…")
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    Label("删除交易", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .disabled(isWorking)
            .accessibilityIdentifier("transactionDetail.delete")
            Text("删除前会校验关联退款与分账结算；删除成功后可撤销恢复。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 2)
    }

    // MARK: Helpers

    private func detailRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        TxDetailRow(title: title, content: content)
    }

    // MARK: Actions

    private func performDelete() {
        guard let requestID = deleteRequestID else { return }
        isWorking = true
        Task {
            do {
                try await store.deleteTransaction(id: transactionID, requestID: requestID)
                deleteRequestID = nil
                undoRequestID = UUID()
                showDeleteConfirm = false
            } catch {
                errorMessage = error.localizedDescription
            }
            isWorking = false
        }
    }

    private func undoDelete() {
        guard let requestID = undoRequestID else { return }
        isWorking = true
        Task {
            do {
                _ = try await store.restoreDeletedTransaction(id: transactionID, requestID: requestID)
                undoRequestID = nil
            } catch {
                errorMessage = "撤销删除失败：\(error.localizedDescription)"
            }
            isWorking = false
        }
    }
}
