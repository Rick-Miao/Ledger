import SwiftUI
import Foundation
import LedgerCore

/// 统计 Tab 根视图（自带 NavigationStack）。
///
/// - 时间范围（今日/本周/本月/本年/自定义/全部）、显式单币种、趋势粒度（默认自动）。
/// - 所有数据由 `StatisticsEngine` 计算；在后台任务中构建快照，不阻塞主线程。
/// - 金额遮罩覆盖全部金额、图表、轴、占比与摘要；遮罩时图表整块替换为安全占位。
/// - 行内钻取统一通过 `AppRouter.openBills(filter:)` / `openExport(filter:)` / `openBudgets()`。
struct StatisticsView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    @State private var preset: DateRangePreset = .month
    @State private var customStart: Date = Date()
    @State private var customEnd: Date = Date()
    @State private var currencyCode: String = ""
    @State private var granularity: DateBucketUnit? = nil
    @State private var comparisonKind: PeriodComparisonKind = .month
    @State private var comparisonProgress: PeriodComparisonProgress = .full
    @State private var report: StatisticsReportSnapshot?
    @State private var loadState: InsightsLoadState = .idle
    @State private var budgetViews: [BudgetPeriodView] = []
    @State private var budgetLoadError: String?
    @State private var isLoadingBudget = false
    @State private var reloadToken = UUID()
    @State private var didInitialize = false
    @State private var alertMessage: String?

    // MARK: - 载入键

    private struct LoadKey: Hashable {
        let preset: DateRangePreset
        let customStart: Date?
        let customEnd: Date?
        let currency: String
        let granularity: DateBucketUnit?
        let comparisonKind: PeriodComparisonKind
        let comparisonProgress: PeriodComparisonProgress
        let token: UUID
    }

    private var loadKey: LoadKey {
        LoadKey(
            preset: preset,
            customStart: preset == .custom ? customStart : nil,
            customEnd: preset == .custom ? customEnd : nil,
            currency: effectiveCurrencyCode,
            granularity: granularity,
            comparisonKind: comparisonKind,
            comparisonProgress: comparisonProgress,
            token: reloadToken
        )
    }

    // MARK: - 币种

    /// 只列可用币种：默认币种 + 现有账户/交易/预算/储蓄目标涉及的受支持币种。
    private var availableCurrencies: [String] {
        var set = Set<String>()
        let fallback = store.settings.defaultCurrencyCode
        if CurrencyCatalog.currency(for: fallback) != nil { set.insert(fallback) }
        for account in store.accounts where CurrencyCatalog.currency(for: account.currencyCode) != nil {
            set.insert(account.currencyCode)
        }
        for tx in store.transactions where tx.deletedAt == nil {
            for allocation in tx.allocations where CurrencyCatalog.currency(for: allocation.currencyCode) != nil {
                set.insert(allocation.currencyCode)
            }
            for posting in tx.postings where CurrencyCatalog.currency(for: posting.currencyCode) != nil {
                set.insert(posting.currencyCode)
            }
        }
        for plan in store.projection.budgetPlans where CurrencyCatalog.currency(for: plan.currencyCode) != nil {
            set.insert(plan.currencyCode)
        }
        for goal in store.projection.savingsGoals where CurrencyCatalog.currency(for: goal.currencyCode) != nil {
            set.insert(goal.currencyCode)
        }
        let ordered = CurrencyCatalog.allCodes.filter { set.contains($0) }
        let extras = set.subtracting(CurrencyCatalog.allCodes).sorted()
        let result = ordered + extras
        return result.isEmpty ? [fallback] : result
    }

    private var effectiveCurrencyCode: String {
        let available = availableCurrencies
        if !currencyCode.isEmpty, available.contains(currencyCode) { return currencyCode }
        let fallback = store.settings.defaultCurrencyCode
        return available.contains(fallback) ? fallback : (available.first ?? fallback)
    }

    private var currencyBinding: Binding<String> {
        Binding(
            get: { effectiveCurrencyCode },
            set: { newValue in
                currencyCode = newValue
            }
        )
    }

    private func currencyLabel(_ code: String) -> String {
        let currency = CurrencyCatalog.displayCurrency(for: code)
        return "\(currency.name)（\(currency.code)）"
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    filterCard
                    content
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("统计")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        exportReport()
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityLabel("导出当前筛选范围")
                    .accessibilityIdentifier("statistics.export")
                }
            }
            .refreshable {
                await reload()
            }
        }
        .task(id: loadKey) {
            await reload()
        }
        .onChange(of: store.isReady) { _, _ in reloadToken = UUID() }
        .onChange(of: store.transactions) { _, _ in reloadToken = UUID() }
        .onChange(of: store.accounts) { _, _ in reloadToken = UUID() }
        .onChange(of: store.categories) { _, _ in reloadToken = UUID() }
        .onChange(of: store.tags) { _, _ in reloadToken = UUID() }
        .onChange(of: store.counterparties) { _, _ in reloadToken = UUID() }
        .onChange(of: store.projection.budgetPlans) { _, _ in reloadToken = UUID() }
        .onChange(of: store.projection.budgetPeriods) { _, _ in reloadToken = UUID() }
        .onChange(of: store.projection.savingsAllocations) { _, _ in reloadToken = UUID() }
        .onChange(of: customStart) { _, newValue in
            if preset == .custom && store.calendar.startOfDay(customEnd) < store.calendar.startOfDay(newValue) {
                customEnd = newValue
            }
        }
        .alert("提示", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: - 筛选卡片

    private var resolvedRangePreview: DateRange? {
        try? InsightsRangeResolver.resolve(
            preset: preset,
            now: store.now(),
            customStart: customStart,
            customEnd: customEnd,
            calendar: store.calendar,
            transactions: store.transactions,
            accounts: store.accounts,
            currencyCode: effectiveCurrencyCode
        )
    }

    private var effectiveUnitPreview: DateBucketUnit {
        let base = report?.unit
        if let granularity { return granularity }
        if let range = resolvedRangePreview, let auto = Optional(store.calendar.autoGranularity(for: range)) {
            return auto
        }
        return base ?? .day
    }

    private var filterCard: some View {
        let hidden = services.isAmountHidden
        let autoUnit = resolvedRangePreview.map { store.calendar.autoGranularity(for: $0) } ?? .day
        return InsightsCard("统计范围", systemImage: "line.3.horizontal.decrease.circle") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("时间范围", selection: $preset) {
                    ForEach(DateRangePreset.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("statistics.range")

                if preset == .custom {
                    VStack(spacing: 6) {
                        DatePicker("开始日期", selection: $customStart, displayedComponents: .date)
                            .accessibilityIdentifier("statistics.custom.start")
                        DatePicker("结束日期", selection: $customEnd, in: customStart..., displayedComponents: .date)
                            .accessibilityIdentifier("statistics.custom.end")
                        Text("自定义区间包含起止日期当天（按报表时区零点换算为左闭右开区间）。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("区间")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 64, alignment: .leading)
                    Text(rangeDisplayText)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("statistics.range.label")

                Text("报表时区 \(store.calendar.timeZoneID) · 左闭右开（终点不含）")
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                Divider()

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("币种")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 64, alignment: .leading)
                    Picker("币种", selection: currencyBinding) {
                        ForEach(availableCurrencies, id: \.self) { code in
                            Text(currencyLabel(code)).tag(code)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .accessibilityLabel("统计币种")
                    .accessibilityIdentifier("statistics.currency")
                    Spacer(minLength: 0)
                }

                Text("\(effectiveCurrencyCode) 单币种独立统计；绝不跨币种合计或折算。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("趋势粒度")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 64, alignment: .leading)
                    Picker("趋势粒度", selection: $granularity) {
                        Text("自动（\(autoUnit.title)）").tag(DateBucketUnit?.none)
                        ForEach(DateBucketUnit.allCases) { unit in
                            Text(unit.title).tag(DateBucketUnit?.some(unit))
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .accessibilityLabel("趋势粒度")
                    .accessibilityIdentifier("statistics.granularity")
                    Spacer(minLength: 0)
                }

                Text("当前趋势粒度：\(granularity == nil ? "自动（\(effectiveUnitPreview.title)）" : effectiveUnitPreview.title)；日/周/月/年桶按报表日历真实边界生成。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)

                if hidden {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("金额已隐藏：全部金额、占比、趋势进度与图表均已遮盖。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("statistics.hiddenNotice")
                }
            }
        }
    }

    private var rangeDisplayText: String {
        if let report, report.range.start < report.range.end {
            return InsightsFormat.dateRange(report.range, calendar: store.calendar)
        }
        if let preview = resolvedRangePreview {
            return InsightsFormat.dateRange(preview, calendar: store.calendar)
        }
        if preset == .custom {
            return "自定义区间无效：结束日期不能早于开始日期"
        }
        return "正在解析区间…"
    }

    // MARK: - 主内容（按加载状态）

    @ViewBuilder
    private var content: some View {
        if let storeLoadError = store.loadError {
            InsightsBanner(style: .error, message: "账本载入异常：\(storeLoadError)。统计可能不完整，请先在总览重试载入。", identifier: "statistics.storeError")
        }

        switch loadState {
        case .idle, .loading:
            InsightsCard {
                InsightsLoadingView(message: "正在计算 \(effectiveCurrencyCode) 统计…")
            }
            .accessibilityIdentifier("statistics.loading")
        case .failed(let message):
            InsightsCard("统计暂不可用", systemImage: "exclamationmark.triangle") {
                VStack(alignment: .leading, spacing: 10) {
                    InsightsBanner(
                        style: .error,
                        message: message,
                        retryTitle: "重试",
                        onRetry: { reloadToken = UUID() },
                        identifier: "statistics.error"
                    )
                    Text("统计计算失败时不会展示任何推测数值；请调整时间范围、趋势粒度或重试。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        preset = .month
                        granularity = nil
                        reloadToken = UUID()
                    } label: {
                        Label("恢复默认：本月 · 自动粒度", systemImage: "arrow.counterclockwise")
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("statistics.resetDefaults")
                }
            }
            .accessibilityIdentifier("statistics.errorCard")
        case .loaded:
            if let report {
                loadedContent(report)
            } else {
                InsightsCard {
                    InsightsEmptyState(
                        systemImage: "chart.bar",
                        title: "暂无统计结果",
                        message: "请调整时间范围或币种后重试。"
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func loadedContent(_ report: StatisticsReportSnapshot) -> some View {
        if report.overview.transactionCount == 0 {
            InsightsBanner(
                style: .info,
                message: "所选区间内没有参与收支统计的 \(report.currencyCode) 交易：收支概览为零，分类/标签/商家显示空态；资产趋势与账户统计仍按账户余额与资金腿展示（含转账、校准与期初余额）。",
                identifier: "statistics.emptyNotice"
            )
        }

        StatisticsOverviewSection(
            overview: report.overview,
            range: report.range,
            calendar: store.calendar
        )

        StatisticsComparisonSection(
            kind: $comparisonKind,
            progress: $comparisonProgress,
            comparison: report.comparison,
            calendar: store.calendar
        )

        StatisticsBudgetSection(
            budgetViews: budgetViews,
            currencyCode: effectiveCurrencyCode,
            now: report.generatedAt,
            loadError: budgetLoadError,
            isLoading: isLoadingBudget,
            onRetry: { reloadToken = UUID() }
        )

        StatisticsCashFlowTrendSection(trend: report.cashFlowTrend, calendar: store.calendar)
        StatisticsAssetTrendSection(trend: report.assetTrend, calendar: store.calendar)
        StatisticsCategorySection(
            expense: report.expenseBreakdown,
            income: report.incomeBreakdown,
            range: report.range,
            currencyCode: report.currencyCode
        )
        StatisticsTagSection(report: report.tagStatistics, range: report.range, calendar: store.calendar)
        StatisticsMerchantSection(report: report.merchantStatistics, range: report.range, calendar: store.calendar)
        StatisticsAccountSection(report: report.accountStatistics, range: report.range, calendar: store.calendar)
        StatisticsCalendarSection(report: report.calendarDays, calendar: store.calendar, now: report.generatedAt)

        Text("统计只来自有效账务事实；收支/分类/趋势/资产/账户/标签/商家/同期对比口径均由 StatisticsEngine 统一计算。区间 \(InsightsFormat.dateRange(report.range, calendar: store.calendar))，币种 \(report.currencyCode)。")
            .font(.caption)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .accessibilityIdentifier("statistics.footer")
    }

    // MARK: - 载入

    @MainActor
    private func reload() async {
        let now = store.now()
        let calendar = store.calendar
        let currency = effectiveCurrencyCode

        if !didInitialize {
            let monthStart = calendar.startOfMonth(containing: now)
            customStart = monthStart
            customEnd = now
            didInitialize = true
        }

        if preset == .custom && calendar.startOfDay(customEnd) < calendar.startOfDay(customStart) {
            report = nil
            loadState = .failed("自定义结束日期不能早于开始日期，请调整日期后重试。")
            return
        }

        // 预算当前期（主线程调用 store API）
        isLoadingBudget = true
        budgetLoadError = nil
        do {
            let views = try store.currentBudgetPeriodViews()
            budgetViews = views.filter { view in
                view.plan.currencyCode == currency
                    && view.period.startAt <= now
                    && now < view.period.endAt
            }
        } catch {
            budgetLoadError = error.localizedDescription
            budgetViews = []
        }
        isLoadingBudget = false

        let range: DateRange
        do {
            range = try InsightsRangeResolver.resolve(
                preset: preset,
                now: now,
                customStart: customStart,
                customEnd: customEnd,
                calendar: calendar,
                transactions: store.transactions,
                accounts: store.accounts,
                currencyCode: currency
            )
        } catch {
            report = nil
            loadState = .failed(rangeErrorMessage(error))
            return
        }

        let unit = granularity ?? calendar.autoGranularity(for: range)
        let monthRange = InsightsRangeResolver.currentMonth(now: now, calendar: calendar)
        let input = StatisticsReportInput(
            transactions: store.transactions,
            accounts: store.accounts,
            categories: store.categories,
            tags: store.tags,
            counterparties: store.counterparties,
            calendar: calendar,
            currencyCode: currency,
            range: range,
            unit: unit,
            comparisonKind: comparisonKind,
            comparisonProgress: comparisonProgress,
            now: now,
            currentMonthRange: monthRange
        )

        loadState = .loading
        report = nil

        let result = await Task.detached(priority: .userInitiated) {
            StatisticsReportLoader.makeReport(input)
        }.value
        guard !Task.isCancelled else { return }

        switch result {
        case .success(let snapshot):
            report = snapshot
            loadState = .loaded
        case .failure(let error):
            report = nil
            loadState = .failed(error.message)
        }
    }

    private func rangeErrorMessage(_ error: Error) -> String {
        if let calendarError = error as? ReportingCalendarError {
            switch calendarError {
            case .invalidRange:
                return "时间范围无效：开始日期必须早于或等于结束日期，且区间至少包含一天。"
            case .tooManyBuckets(let maximum):
                return "趋势粒度过细：该区间会产生超过 \(maximum) 个分段，请选择更粗的趋势粒度或缩短时间范围。"
            default:
                return calendarError.localizedDescription
            }
        }
        return error.localizedDescription
    }

    // MARK: - 导出

    private func exportReport() {
        let now = store.now()
        let calendar = store.calendar
        let currency = effectiveCurrencyCode
        do {
            let range = try InsightsRangeResolver.resolve(
                preset: preset,
                now: now,
                customStart: customStart,
                customEnd: customEnd,
                calendar: calendar,
                transactions: store.transactions,
                accounts: store.accounts,
                currencyCode: currency
            )
            router.openExport(filter: TransactionFilter(currencyCode: currency, occurredAt: range))
        } catch {
            alertMessage = rangeErrorMessage(error)
        }
    }
}
