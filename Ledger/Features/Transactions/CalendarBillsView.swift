import SwiftUI
import LedgerCore

/// 账单页内的日历视图：按报表时区自然月展示每日净收入/净支出，转账与校准单独标识、不计收支。
/// 金额遮罩开启时所有日历格数字与月度汇总都遮盖。
struct CalendarBillsView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services

    /// 来自账单页的搜索 + 筛选条件（不含日期与币种；由日历叠加当前月与所选币种）。
    var baseFilter: TransactionFilter = .all
    /// 点击某日时回调（账单页据此切回列表并应用当日日期范围）。为 nil 时日期格不可点击。
    var onSelectDay: ((Date) -> Void)? = nil

    @State private var monthAnchor: Date = Date()
    @State private var currencyCode: String = ""
    @State private var didInitialize = false

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
    private let cellHeight: CGFloat = 82

    struct DayStats: Equatable {
        var netIncomeMinor: Int64 = 0
        var netExpenseMinor: Int64 = 0
        var transferCount: Int = 0
        var adjustmentCount: Int = 0
        var sharedCount: Int = 0
        var settlementCount: Int = 0
        var transactionCount: Int = 0

        var hasFlow: Bool { netIncomeMinor != 0 || netExpenseMinor != 0 }
        var hasMarkers: Bool { transferCount > 0 || adjustmentCount > 0 || sharedCount > 0 || settlementCount > 0 }
        var isEmpty: Bool { !hasFlow && !hasMarkers && transactionCount == 0 }
    }

    private var calendar: ReportingCalendar { store.calendar }
    private var today: Date { store.now() }
    private var effectiveCurrency: String {
        currencyCode.isEmpty ? store.settings.defaultCurrencyCode : currencyCode
    }

    private var monthRange: DateRange {
        let start = calendar.startOfMonth(containing: monthAnchor)
        let end = calendar.addingMonths(1, to: start)
        return DateRange(start: start, end: end)
    }

    private var amountRangeCurrencyMismatch: Bool {
        guard let range = baseFilter.amountRange else { return false }
        return range.currencyCode != effectiveCurrency
    }

    private var monthFilter: TransactionFilter {
        var value = baseFilter
        value.searchText = nil
        value.occurredAt = monthRange
        value.currencyCode = effectiveCurrency
        return value
    }

    private var queryOutcome: Result<BillQueryResult, Error> {
        do {
            return .success(try store.queryTransactions(monthFilter))
        } catch {
            return .failure(error)
        }
    }

    var body: some View {
        let outcome = queryOutcome
        let result: BillQueryResult? = {
            if case .success(let value) = outcome { return value }
            return nil
        }()
        let stats = result.map { buildStats($0.transactions) } ?? [:]
        let hasNonFlowOnly = (result?.totalCount ?? 0) > 0
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                monthHeader
                legend
                if amountRangeCurrencyMismatch {
                    TxInfoBanner(
                        message: "当前账单筛选的金额区间币种为 \(baseFilter.amountRange?.currencyCode ?? "")，与日历所选币种 \(effectiveCurrency) 不一致。请切换日历币种，或回到列表修改/清除金额区间后再查看日历。",
                        systemImage: "exclamationmark.triangle.fill",
                        tint: .orange
                    )
                    .accessibilityIdentifier("calendar.amountCurrencyMismatch")
                } else if case .failure(let error) = outcome {
                    TxErrorBanner(message: "加载日历失败：\(error.localizedDescription)", retryTitle: "重试") {
                        Task { await store.refresh() }
                    }
                    .accessibilityIdentifier("calendar.error")
                } else {
                    if let result {
                        monthSummary(result.currencySummaries.first { $0.currencyCode == effectiveCurrency })
                        if result.totalCount == 0 {
                            TxEmptyStateView(
                                systemImage: "calendar",
                                title: "\(TxFormat.monthTitle(monthAnchor, calendar: calendar))暂无交易",
                                message: "当前筛选与 \(effectiveCurrency) 币种下没有交易。可切换币种、月份，或回到列表调整搜索与筛选。",
                                actionTitle: "回到列表",
                                action: onSelectDay == nil ? nil : { onSelectDay?(today) }
                            )
                            .accessibilityIdentifier("calendar.empty")
                        }
                    }
                    calendarGrid(stats: stats)
                    if let result, result.totalCount == 0 {
                        // 空态已在格子上方展示；这里保留说明。
                        Text("转账、余额校准、分账与结算不会计入每日净收入/净支出。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if hasNonFlowOnly {
                        Text("带 ⇄ / ⚖ 标记的日期包含转账或余额校准，仅作标识，不计入收支；分账与结算同样不计入收支本金。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .task {
            initializeIfNeeded()
        }
    }

    // MARK: - Header

    private var monthHeader: some View {
        HStack(spacing: 8) {
            Button {
                monthAnchor = calendar.addingMonths(-1, to: monthAnchor)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(Color(.secondarySystemGroupedBackground), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上一个月")
            .accessibilityIdentifier("calendar.prevMonth")

            Text(TxFormat.monthTitle(monthAnchor, calendar: calendar))
                .font(.title3.weight(.semibold))
                .accessibilityIdentifier("calendar.monthTitle")

            Button {
                monthAnchor = calendar.addingMonths(1, to: monthAnchor)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .background(Color(.secondarySystemGroupedBackground), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下一个月")
            .accessibilityIdentifier("calendar.nextMonth")

            Spacer(minLength: 4)

            Button("今天") {
                monthAnchor = calendar.startOfMonth(containing: today)
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("calendar.today")

            Menu {
                ForEach(currencyChoices, id: \.self) { code in
                    Button {
                        currencyCode = code
                    } label: {
                        if code == effectiveCurrency {
                            Label("\(code) · \(CurrencyCatalog.displayCurrency(for: code).name)", systemImage: "checkmark")
                        } else {
                            Text("\(code) · \(CurrencyCatalog.displayCurrency(for: code).name)")
                        }
                    }
                    .accessibilityIdentifier("calendar.currency.\(code)")
                }
            } label: {
                HStack(spacing: 4) {
                    Text(effectiveCurrency)
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .accessibilityLabel("日历币种：\(effectiveCurrency)")
            .accessibilityIdentifier("calendar.currency")
        }
    }

    private var currencyChoices: [String] {
        var codes = store.projection.knownCurrencyCodes
        if !codes.contains(effectiveCurrency) { codes.insert(effectiveCurrency, at: 0) }
        return codes
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                legendItem(color: .green, text: "收 = 净收入")
                legendItem(color: .orange, text: "支 = 净支出")
            }
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.caption2)
                    Text("转账")
                }
                HStack(spacing: 4) {
                    Image(systemName: "scalemass")
                        .font(.caption2)
                    Text("校准")
                }
                HStack(spacing: 4) {
                    Image(systemName: "person.2")
                        .font(.caption2)
                    Text("分账")
                }
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle")
                        .font(.caption2)
                    Text("结算")
                }
                Text("均不计收支")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("图例：收为净收入，支为净支出；转账、校准、分账、结算单独标识且不计入收支。")
    }

    private func legendItem(color: Color, text: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Month summary

    @ViewBuilder
    private func monthSummary(_ summary: CurrencyFlowSummary?) -> some View {
        let transactions = summary?.netIncomeMinor
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(effectiveCurrency) 本月汇总")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("仅收支分类明细")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            HStack(alignment: .top, spacing: 14) {
                summaryCell("净收入", summary?.netIncomeMinor ?? 0, positiveGreen: true)
                summaryCell("净支出", summary?.netExpenseMinor ?? 0, positiveGreen: false)
                summaryCell("结余", summary?.balanceMinor ?? 0, positiveGreen: true)
            }
            if transactions == nil {
                Text("所选币种本月没有收支分类明细；转账、校准、结算不计收支。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("calendar.monthSummary")
    }

    private func summaryCell(_ label: String, _ minor: Int64, positiveGreen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            TxAmountText(
                minor: minor,
                currencyCode: effectiveCurrency,
                showSign: true,
                font: .subheadline,
                weight: .semibold,
                color: minor > 0 && positiveGreen ? .green : .primary
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Grid

    private func calendarGrid(stats: [String: DayStats]) -> some View {
        let grid = calendar.monthGrid(for: monthAnchor)
        return VStack(spacing: 6) {
            LazyVGrid(columns: gridColumns, spacing: 4) {
                ForEach(Array(calendar.weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
            }
            LazyVGrid(columns: gridColumns, spacing: 4) {
                ForEach(0..<grid.leadingBlankCount, id: \.self) { index in
                    Color.clear
                        .frame(height: cellHeight)
                        .accessibilityHidden(true)
                        .id("blank-\(index)")
                }
                ForEach(grid.days, id: \.self) { day in
                    dayCell(day: day, stats: stats[calendar.dayKey(for: day)])
                }
            }
        }
    }

    @ViewBuilder
    private func dayCell(day: Date, stats: DayStats?) -> some View {
        if let onSelectDay {
            Button {
                onSelectDay(day)
            } label: {
                dayCellContent(day: day, stats: stats)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("calendar.day.\(calendar.dayKey(for: day))")
        } else {
            dayCellContent(day: day, stats: stats)
                .accessibilityIdentifier("calendar.day.\(calendar.dayKey(for: day))")
        }
    }

    private func dayCellContent(day: Date, stats: DayStats?) -> some View {
        let hidden = services.isAmountHidden
        let isToday = calendar.calendar.isDate(day, inSameDayAs: today)
        let dayNumber = calendar.calendar.component(.day, from: day)
        return VStack(spacing: 2) {
            Text("\(dayNumber)")
                .font(.caption.weight(isToday ? .bold : .medium))
                .foregroundStyle(isToday ? Color.white : Color.primary)
                .frame(width: 22, height: 22)
                .background(isToday ? Color.accentColor : Color.clear, in: Circle())
            if let stats, !stats.isEmpty {
                if stats.netIncomeMinor != 0 {
                    Text("收 " + TxFormat.money(stats.netIncomeMinor, effectiveCurrency, hidden: hidden, showSign: true))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                }
                if stats.netExpenseMinor != 0 {
                    Text("支 " + TxFormat.money(stats.netExpenseMinor, effectiveCurrency, hidden: hidden, showSign: true))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                }
                if stats.hasMarkers {
                    HStack(spacing: 3) {
                        if stats.transferCount > 0 {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.blue)
                        }
                        if stats.adjustmentCount > 0 {
                            Image(systemName: "scalemass")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.purple)
                        }
                        if stats.sharedCount > 0 {
                            Image(systemName: "person.2")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.indigo)
                        }
                        if stats.settlementCount > 0 {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.mint)
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: cellHeight, alignment: .top)
        .background(
            isToday ? Color.accentColor.opacity(0.10) : Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isToday ? Color.accentColor : Color.clear, lineWidth: 1.5)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(dayAccessibilityLabel(day: day, stats: stats, hidden: hidden))
        .accessibilityAddTraits(onSelectDay == nil ? [] : [.isButton])
    }

    private func dayAccessibilityLabel(day: Date, stats: DayStats?, hidden: Bool) -> String {
        let dateText = TxFormat.date(day, calendar: calendar) + " " + TxFormat.weekday(day, calendar: calendar)
        var parts: [String] = [dateText]
        if calendar.calendar.isDate(day, inSameDayAs: today) { parts.append("今天") }
        guard let stats, !stats.isEmpty else {
            parts.append("无交易")
            return parts.joined(separator: "，")
        }
        if hidden {
            if stats.hasFlow { parts.append("金额已隐藏") }
        } else {
            if stats.netIncomeMinor != 0 {
                parts.append("净收入 " + CurrencyCatalog.accessibilityText(minor: stats.netIncomeMinor, currencyCode: effectiveCurrency, signed: true))
            }
            if stats.netExpenseMinor != 0 {
                parts.append("净支出 " + CurrencyCatalog.accessibilityText(minor: stats.netExpenseMinor, currencyCode: effectiveCurrency, signed: true))
            }
        }
        if stats.transferCount > 0 { parts.append("含 \(stats.transferCount) 笔转账，不计收支") }
        if stats.adjustmentCount > 0 { parts.append("含 \(stats.adjustmentCount) 笔余额校准，不计收支") }
        if stats.sharedCount > 0 { parts.append("含 \(stats.sharedCount) 笔分账") }
        if stats.settlementCount > 0 { parts.append("含 \(stats.settlementCount) 笔结算，不计收支") }
        if onSelectDay != nil { parts.append("轻点查看当日流水") }
        return parts.joined(separator: "，")
    }

    // MARK: - Data

    private func buildStats(_ transactions: [TransactionAggregate]) -> [String: DayStats] {
        var result: [String: DayStats] = [:]
        for tx in transactions {
            guard tx.currencyCodes.contains(effectiveCurrency) else { continue }
            let key = calendar.dayKey(for: tx.occurredAt)
            var stats = result[key] ?? DayStats()
            stats.transactionCount += 1
            for allocation in tx.allocations where allocation.currencyCode == effectiveCurrency {
                switch allocation.direction {
                case .income:
                    stats.netIncomeMinor = stats.netIncomeMinor &+ allocation.signedAmountMinor
                case .expense:
                    stats.netExpenseMinor = stats.netExpenseMinor &+ allocation.signedAmountMinor
                }
            }
            switch tx.kind {
            case .transfer:
                if tx.postings.contains(where: { $0.currencyCode == effectiveCurrency }) { stats.transferCount += 1 }
            case .adjustment:
                stats.adjustmentCount += 1
            case .sharedExpense:
                stats.sharedCount += 1
            case .sharedSettlement:
                stats.settlementCount += 1
            case .expense, .income, .refund:
                break
            }
            result[key] = stats
        }
        return result
    }

    private func initializeIfNeeded() {
        guard !didInitialize else { return }
        didInitialize = true
        monthAnchor = calendar.startOfMonth(containing: store.now())
        let preferred = store.settings.defaultCurrencyCode
        currencyCode = store.projection.knownCurrencyCodes.contains(preferred) ? preferred : (store.projection.knownCurrencyCodes.first ?? preferred)
    }
}
