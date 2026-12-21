import SwiftUI
import LedgerCore

struct SharedSettlementTarget: Identifiable {
    let id: UUID
}

/// 分账结算总览：按联系人 + 币种汇总应收/应付未结，列出相关分账与结算记录，可进详情或发起结算。
/// 无自身 NavigationStack（从 BillsView push）。
struct SharedExpensesView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    @State private var settlementTarget: SharedSettlementTarget?
    @State private var errorMessage: String?
    @State private var showSettled = false

    private var summary: SharedExpenseSummaryResult {
        SharedExpenseSummaryBuilder.build(from: store.projection.transactions)
    }

    var body: some View {
        let result = summary
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if store.isLoading && !store.isReady {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载分账记录…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 40)
                } else if let loadError = store.loadError, !store.isReady {
                    TxErrorBanner(message: "加载账本失败：\(loadError)", retryTitle: "重试") {
                        Task { await store.refresh() }
                    }
                } else if !result.hasAnyRecords {
                    emptyState
                } else {
                    overviewBanner
                    if !result.currencyTotals.isEmpty {
                        currencyTotalsSection(result.currencyTotals, bucketCount: result.buckets.count)
                    }
                    if result.buckets.isEmpty {
                        TxInfoBanner(
                            message: "当前没有未结的分账应收/应付；下方“已结清记录”保留历史，不计入未结金额。",
                            systemImage: "checkmark.seal.fill",
                            tint: .green
                        )
                        .accessibilityIdentifier("sharedExpenses.allSettled")
                    } else {
                        bucketsSection(result.buckets)
                    }
                    if !result.settledEntries.isEmpty {
                        settledSection(result.settledEntries)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("分账结算")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    // 若本页由根视图以 sheet 呈现，先关闭它再打开全局记账表单，避免根级 sheet 相互阻塞。
                    router.isSharedExpensesPresented = false
                    router.openQuickAdd(kind: .sharedExpense)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新建个人分账")
                .accessibilityIdentifier("sharedExpenses.add")
            }
        }
        .sheet(item: $settlementTarget) { target in
            SettlementEditorSheet(originalTransactionID: target.id)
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

    // MARK: - States

    private var emptyState: some View {
        TxEmptyStateView(
            systemImage: "person.2.circle",
            title: "还没有分账记录",
            message: "记一笔时选择“个人分账”，填写我先付/别人先付与参与人分摊；未结应收/应付会按联系人和币种汇总在这里，结算后可查看历史。",
            actionTitle: "新建个人分账",
            action: {
                router.isSharedExpensesPresented = false
                router.openQuickAdd(kind: .sharedExpense)
            }
        )
        .accessibilityIdentifier("sharedExpenses.empty")
    }

    private var overviewBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "person.2")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("未结口径 · 按联系人 + 币种")
                        .font(.footnote.weight(.semibold))
                    Text("应收未结 = 我先付中该联系人分摊额 − 已收结算；应付未结 = 别人先付中本人份额 − 已还结算。各币种分别列示、绝不混算；已结清不进入未结金额。结算不计收入支出与预算。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("sharedExpenses.overview")
    }

    // MARK: - Currency totals

    private func currencyTotalsSection(_ totals: [SharedExpenseCurrencyTotals], bucketCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("各币种未结合计（绝不跨币种相加）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(totals) { total in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(total.currencyCode)
                                    .font(.subheadline.weight(.semibold))
                                Text(CurrencyCatalog.displayCurrency(for: total.currencyCode).name)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                            }
                            HStack(alignment: .top, spacing: 16) {
                                totalsColumn("应收未结", total.receivableMinor, total.currencyCode, tint: .green)
                                totalsColumn("应付未结", total.payableMinor, total.currencyCode, tint: .orange)
                            }
                        }
                        .padding(12)
                        .frame(width: 250, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("sharedExpenses.currencyTotals.\(total.currencyCode)")
                    }
                }
                .padding(.vertical, 2)
            }
            Text("共 \(bucketCount) 个联系人+币种未结分组；同一联系人不同币种分别列示，不合并。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
        }
    }

    private func totalsColumn(_ label: String, _ minor: Int64, _ currency: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            TxAmountText(minor: minor, currencyCode: currency, font: .headline, weight: .bold, color: minor > 0 ? tint : .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Buckets

    private func bucketsSection(_ buckets: [SharedExpenseBucket]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("未结联系人（\(buckets.count)）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            ForEach(buckets) { bucket in
                bucketCard(bucket)
            }
        }
    }

    private func bucketCard(_ bucket: SharedExpenseBucket) -> some View {
        let counterparty = store.projection.counterpartiesByID[bucket.counterpartyID]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 36, height: 36)
                    Image(systemName: counterparty?.kind == .person ? "person.fill" : "person.2.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(TxPresentation.counterpartyName(bucket.counterpartyID, store: store))
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text(bucket.currencyCode)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                        if counterparty?.archived == true {
                            Text("已归档")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("\(bucket.entries.count) 笔未结分账")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
            }

            HStack(alignment: .top, spacing: 14) {
                if bucket.receivableMinor > 0 {
                    bucketAmountColumn("应收未结", bucket.receivableMinor, bucket.currencyCode, tint: .green)
                }
                if bucket.payableMinor > 0 {
                    bucketAmountColumn("应付未结", bucket.payableMinor, bucket.currencyCode, tint: .orange)
                }
            }

            Divider()

            ForEach(bucket.entries) { entry in
                entryRow(entry)
            }

            if !bucket.settlementIDs.isEmpty {
                let settlements = bucket.settlementIDs.compactMap { store.projection.transactionWinners[$0] }.filter { $0.deletedAt == nil }
                if !settlements.isEmpty {
                    Divider()
                    Text("相关结算记录（\(settlements.count) 笔，均不计收支）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(settlements.sorted { $0.occurredAt > $1.occurredAt }) { settlement in
                        settlementRow(settlement)
                    }
                }
            }

            Text("未结金额按账本有效分账与结算记录派生；部分结算显示“部分结算”，全部结清后移入“已结清记录”。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func bucketAmountColumn(_ label: String, _ minor: Int64, _ currency: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            TxAmountText(minor: minor, currencyCode: currency, font: .title3, weight: .bold, color: tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func entryRow(_ entry: SharedExpenseLedgerEntry) -> some View {
        let hidden = services.isAmountHidden
        let transaction = store.projection.transactionWinners[entry.transactionID]
        let statusText = entry.isPartiallySettled ? "部分结算" : "未结清"
        return HStack(alignment: .center, spacing: 8) {
            NavigationLink {
                TransactionDetailView(transactionID: entry.transactionID)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(entry.payerKind == .iPaid ? "我先付" : "别人先付")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(statusText)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(entry.isPartiallySettled ? Color.orange : Color.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background((entry.isPartiallySettled ? Color.orange : Color.secondary).opacity(0.12), in: Capsule())
                    }
                    Text(entry.payerKind == .iPaid
                         ? "分摊 \(TxFormat.money(entry.allocatedMinor ?? 0, entry.currencyCode, hidden: hidden)) · 已收 \(TxFormat.money(entry.settledMinor, entry.currencyCode, hidden: hidden))"
                         : "本人应还 \(TxFormat.money(entry.ownMinor, entry.currencyCode, hidden: hidden)) · 已还 \(TxFormat.money(entry.settledMinor, entry.currencyCode, hidden: hidden))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if let transaction {
                        HStack(spacing: 4) {
                            Text("分账总额 \(TxFormat.money(entry.totalMinor, entry.currencyCode, hidden: hidden)) · 本人份额 \(TxFormat.money(entry.ownMinor, entry.currencyCode, hidden: hidden))")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text("· \(TxFormat.shortDate(entry.occurredAt, calendar: store.calendar))")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            if transaction.kind == .sharedExpense {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(entryAccessibilityLabel(entry, statusText: statusText, hidden: hidden))
            .accessibilityIdentifier("sharedExpenses.entry.\(entry.id)")

            VStack(alignment: .trailing, spacing: 3) {
                Text("未结")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                TxAmountText(minor: entry.outstandingMinor, currencyCode: entry.currencyCode, font: .subheadline, weight: .bold, color: entry.payerKind == .iPaid ? .green : .orange)
                Button("结算") {
                    settlementTarget = SharedSettlementTarget(id: entry.transactionID)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityLabel("结算 \(TxPresentation.counterpartyName(entry.counterpartyID, store: store)) 的未结金额")
                .accessibilityIdentifier("sharedExpenses.settle.\(entry.id)")
            }
        }
        .padding(.vertical, 2)
    }

    private func entryAccessibilityLabel(_ entry: SharedExpenseLedgerEntry, statusText: String, hidden: Bool) -> String {
        let name = TxPresentation.counterpartyName(entry.counterpartyID, store: store)
        let mode = entry.payerKind == .iPaid ? "我先付" : "别人先付"
        let amounts: String
        if hidden {
            amounts = "金额已隐藏，未结金额已隐藏"
        } else {
            let outstanding = CurrencyCatalog.accessibilityText(minor: entry.outstandingMinor, currencyCode: entry.currencyCode)
            let settled = CurrencyCatalog.accessibilityText(minor: entry.settledMinor, currencyCode: entry.currencyCode)
            amounts = entry.payerKind == .iPaid
                ? "分摊 \(CurrencyCatalog.accessibilityText(minor: entry.allocatedMinor ?? 0, currencyCode: entry.currencyCode))，已收 \(settled)，未结 \(outstanding)"
                : "本人应还 \(CurrencyCatalog.accessibilityText(minor: entry.ownMinor, currencyCode: entry.currencyCode))，已还 \(settled)，未结 \(outstanding)"
        }
        return "\(name)，\(mode)，\(statusText)，\(amounts)，轻点查看详情"
    }

    private func settlementRow(_ settlement: TransactionAggregate) -> some View {
        let direction = settlement.settlementDetails?.direction
        return NavigationLink {
            TransactionDetailView(transactionID: settlement.logicalID)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: direction == .receive ? "arrow.down.left.circle.fill" : "arrow.up.right.circle.fill")
                    .foregroundStyle(direction == .receive ? Color.green : Color.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(direction == .receive ? "收款结算" : "还款结算")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(TxFormat.dateTime(settlement.occurredAt, calendar: store.calendar))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if let details = settlement.settlementDetails {
                    TxAmountText(
                        minor: details.direction == .receive ? details.amountMinor : -details.amountMinor,
                        currencyCode: details.currencyCode,
                        showSign: true,
                        font: .caption,
                        weight: .semibold,
                        color: details.direction == .receive ? .green : .primary
                    )
                }
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sharedExpenses.settlement.\(settlement.logicalID.uuidString)")
    }

    // MARK: - Settled

    private func settledSection(_ entries: [SharedExpenseLedgerEntry]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showSettled.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text("已结清记录（\(entries.count)）· 不计入未结")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: showSettled ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sharedExpenses.settled.toggle")

            if showSettled {
                ForEach(entries) { entry in
                    NavigationLink {
                        TransactionDetailView(transactionID: entry.transactionID)
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(TxPresentation.counterpartyName(entry.counterpartyID, store: store))
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(entry.payerKind.title)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text("已结清")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.green.opacity(0.12), in: Capsule())
                                }
                                Text("\(entry.currencyCode) · 分摊 \(TxFormat.money(entry.allocatedMinor ?? entry.ownMinor, entry.currencyCode, hidden: services.isAmountHidden)) · 已结 \(TxFormat.money(entry.settledMinor, entry.currencyCode, hidden: services.isAmountHidden)) · \(TxFormat.shortDate(entry.occurredAt, calendar: store.calendar))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(10)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sharedExpenses.settled.\(entry.id)")
                }
            }
        }
        .padding(.top, 2)
    }
}
