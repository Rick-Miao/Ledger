import SwiftUI
import UIKit
import LedgerCore

/// 总览 Tab 根视图（自带 NavigationStack）。
///
/// - 日期/问候与「记一笔」「设置」；金额隐私开关读取/切换 `AppServices`。
/// - 各币种净资产（含隐藏、归档、系统账户，独立不合计）与选定币种本月收入/支出/结余（StatisticsEngine）。
/// - 当前预算周期（`currentBudgetPeriodViews` 当前期）、近期交易、快速模板、储蓄目标入口。
/// - 空账本：真实“创建账户”入口；无交易：真实“记一笔”入口；空账本也可打开设置。
struct DashboardView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    @State private var selectedCurrency: String = ""
    @State private var editorTarget: AccountEditorTarget?
    @State private var privacyNotice: String?
    @State private var isTogglingPrivacy = false

    // MARK: - Body

    var body: some View {
        let netWorth = store.netWorthByCurrency()
        NavigationStack {
            Group {
                if !store.isReady {
                    notReadyContent
                } else {
                    content(netWorth: netWorth)
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("总览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    privacyButton
                    Button {
                        router.openSettings()
                    } label: {
                        Image(systemName: "gearshape.fill")
                    }
                    .accessibilityLabel("设置")
                    .accessibilityIdentifier("dashboard.settings")
                }
            }
            .sheet(item: $editorTarget) { target in
                AccountEditorSheet(accountID: target.accountID) { account in
                    selectedCurrency = account.currencyCode
                }
            }
            .onAppear { reconcileSelectedCurrency() }
            .onChange(of: store.accounts) { _, _ in reconcileSelectedCurrency() }
        }
    }

    // MARK: - Toolbar

    private var privacyButton: some View {
        Button {
            togglePrivacy()
        } label: {
            if isTogglingPrivacy {
                ProgressView()
            } else {
                Image(systemName: services.isAmountHidden ? "eye.slash.fill" : "eye.fill")
            }
        }
        .disabled(isTogglingPrivacy)
        .accessibilityLabel(services.isAmountHidden ? "显示金额" : "隐藏金额")
        .accessibilityValue(services.isAmountHidden ? "金额已隐藏" : "金额可见")
        .accessibilityIdentifier("dashboard.privacyToggle")
    }

    private func togglePrivacy() {
        guard !isTogglingPrivacy else { return }
        if services.isAmountHidden {
            isTogglingPrivacy = true
            Task { @MainActor in
                let revealed = await services.revealAmounts()
                isTogglingPrivacy = false
                privacyNotice = revealed ? nil : "未能完成身份验证，金额仍保持隐藏。请重试。"
            }
        } else {
            services.hideAmounts()
            privacyNotice = nil
        }
    }

    // MARK: - Not ready

    @ViewBuilder
    private var notReadyContent: some View {
        if let loadError = store.loadError {
            VStack(alignment: .leading, spacing: 12) {
                LedgerErrorBanner(
                    message: loadError,
                    onRetry: { Task { await store.refresh() } },
                    onDismiss: { store.clearLoadError() }
                )
                Text("总览加载失败，未展示任何账户或金额。请重试；右上角仍可打开设置。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(16)
        } else if store.isLoading {
            LedgerLoadingView(text: "正在加载账本…")
        } else {
            LedgerEmptyState(
                systemImage: "house",
                title: "账本尚未准备完成",
                message: "请重新加载账本数据。右上角仍可打开设置。",
                actionTitle: "重新加载",
                actionSystemImage: "arrow.clockwise",
                actionIdentifier: "dashboard.retry"
            ) {
                Task { await store.load() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Main content

    private func content(netWorth: [CurrencyNetWorth]) -> some View {
        let currency = resolvedCurrency(in: netWorth)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                headerSection

                if let loadError = store.loadError {
                    LedgerErrorBanner(
                        message: loadError,
                        onRetry: { Task { await store.refresh() } },
                        onDismiss: { store.clearLoadError() }
                    )
                }
                if let privacyNotice {
                    LedgerErrorBanner(message: privacyNotice, onDismiss: { self.privacyNotice = nil })
                        .accessibilityIdentifier("dashboard.privacyNotice")
                }

                if store.accounts.isEmpty {
                    emptyLedgerCard
                } else {
                    netWorthSection(summaries: netWorth, currency: currency)
                    cashFlowSection(currency: currency)
                }

                budgetSection(currency: currency)

                if !store.accounts.isEmpty {
                    recentTransactionsSection
                    templatesSection
                }

                savingsSection(currency: currency)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .refreshable { await store.refresh() }
    }

    private var headerSection: some View {
        let now = store.now()
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LedgerDateText.greeting(now: now, timeZoneID: store.calendar.timeZoneID))
                    .font(.title2.bold())
                Text(LedgerDateText.dayWithWeekday(now, timeZoneID: store.calendar.timeZoneID))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 8)

            if !store.selectableAccounts.isEmpty {
                Button {
                    router.openQuickAdd()
                } label: {
                    Label("记一笔", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("dashboard.quickAdd")
            }
        }
    }

    private var emptyLedgerCard: some View {
        LedgerCard {
            LedgerEmptyState(
                systemImage: "building.columns",
                title: "还没有账户",
                message: "创建第一个账户后，这里会展示各币种净资产、本月收支、预算与近期交易。没有账户也可以先到设置中调整偏好。",
                actionTitle: "创建账户",
                actionIdentifier: "dashboard.empty.add"
            ) {
                editorTarget = AccountEditorTarget(accountID: nil)
            }
        }
    }

    // MARK: - Currency state

    private func resolvedCurrency(in summaries: [CurrencyNetWorth]) -> String {
        let codes = summaries.map(\.currencyCode)
        if codes.contains(selectedCurrency) { return selectedCurrency }
        if codes.contains(store.settings.defaultCurrencyCode) { return store.settings.defaultCurrencyCode }
        return codes.first ?? store.settings.defaultCurrencyCode
    }

    private func reconcileSelectedCurrency() {
        let codes = store.netWorthByCurrency().map(\.currencyCode)
        guard !codes.isEmpty else { return }
        if !codes.contains(selectedCurrency) {
            selectedCurrency = codes.contains(store.settings.defaultCurrencyCode)
                ? store.settings.defaultCurrencyCode
                : (codes.first ?? selectedCurrency)
        }
    }

    // MARK: - Net worth

    private func netWorthSection(summaries: [CurrencyNetWorth], currency: String) -> some View {
        let current = summaries.first { $0.currencyCode == currency } ?? summaries.first

        return VStack(alignment: .leading, spacing: 10) {
            LedgerSectionHeader(title: "净资产", subtitle: "各币种独立统计，不折算、不跨币种合计")

            if summaries.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(summaries.map(\.currencyCode), id: \.self) { code in
                            let isSelected = code == current?.currencyCode
                            Button {
                                selectedCurrency = code
                            } label: {
                                Text(code)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .frame(minHeight: 36)
                                    .background(
                                        isSelected ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground),
                                        in: Capsule(style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("选择币种 \(code)")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityIdentifier("dashboard.currency.\(code)")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if let current {
                LedgerCard {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(current.currencyCode) 净资产")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text("\(current.accountCount) 个账户")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        AmountText(
                            minor: current.netMinor,
                            currencyCode: current.currencyCode,
                            showSign: true,
                            font: .system(.largeTitle, design: .rounded),
                            weight: .bold,
                            accessibilityPrefix: "\(current.currencyCode) 净资产"
                        )
                        .accessibilityIdentifier("dashboard.netWorth")

                        HStack(alignment: .top, spacing: 16) {
                            VStack(alignment: .leading, spacing: 4) {
                                Label("资产", systemImage: "arrow.up.right.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                                AmountText(
                                    minor: current.assetMinor,
                                    currencyCode: current.currencyCode,
                                    font: .title3,
                                    weight: .semibold,
                                    accessibilityPrefix: "资产"
                                )
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            VStack(alignment: .leading, spacing: 4) {
                                Label("负债", systemImage: "arrow.down.right.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                AmountText(
                                    minor: current.liabilityMinor,
                                    currencyCode: current.currencyCode,
                                    font: .title3,
                                    weight: .semibold,
                                    accessibilityPrefix: "负债"
                                )
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        Text("正余额计资产、负余额计负债；包含隐藏、归档与系统分账账户。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - Monthly cash flow

    private func cashFlowSection(currency: String) -> some View {
        let snapshot = monthlyCashFlow(currency: currency)
        let now = store.now()

        return VStack(alignment: .leading, spacing: 10) {
            LedgerSectionHeader(
                title: "本月收支",
                subtitle: "\(currency) · \(LedgerDateText.monthTitle(now, timeZoneID: store.calendar.timeZoneID)) · 按有效交易 allocation 统计"
            )

            LedgerCard {
                if let overview = snapshot.overview {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 12) {
                            DashboardFlowMetric(
                                title: "收入",
                                systemImage: "arrow.down.left.circle.fill",
                                tint: .green,
                                minor: overview.netIncomeMinor,
                                currencyCode: currency,
                                showSign: true,
                                identifier: "dashboard.income"
                            )
                            DashboardFlowMetric(
                                title: "支出",
                                systemImage: "arrow.up.right.circle.fill",
                                tint: .orange,
                                minor: overview.netExpenseMinor,
                                currencyCode: currency,
                                showSign: true,
                                identifier: "dashboard.expense"
                            )
                        }

                        Divider()

                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("结余")
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 8)
                            AmountText(
                                minor: overview.balanceMinor,
                                currencyCode: currency,
                                showSign: true,
                                font: .title3,
                                weight: .bold,
                                accessibilityPrefix: "本月结余"
                            )
                            .accessibilityIdentifier("dashboard.balance")
                        }

                        if overview.hasNegativeNetExpense {
                            Text("本月退款/冲回大于支出，净支出为负，已如实显示。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text("收入与支出均为净额（已扣减退款/冲回）；转账本金、余额校准与分账结算不计入收支。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if overview.transactionCount == 0 {
                            HStack(spacing: 6) {
                                Image(systemName: "info.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                                Text("本月还没有收支交易记录。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("本月收支暂时无法计算")
                            .font(.subheadline.weight(.semibold))
                        Text(snapshot.errorMessage ?? "请稍后重试。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func monthlyCashFlow(currency: String) -> (overview: CashFlowOverview?, errorMessage: String?) {
        let range: DateRange
        do {
            guard let value = try store.calendar.dateRange(preset: .month, now: store.now()) else {
                return (nil, "无法计算本月日期区间")
            }
            range = value
        } catch {
            return (nil, error.localizedDescription)
        }
        let engine = StatisticsEngine(
            transactions: store.transactions,
            accounts: store.accounts,
            categories: store.categories,
            tags: store.tags,
            counterparties: store.counterparties,
            calendar: store.calendar
        )
        do {
            return (try engine.overview(range: range, currency: currency), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    // MARK: - Budgets

    private func budgetSection(currency: String) -> some View {
        let snapshot = currentBudgetSnapshot(preferredCurrency: currency)
        let views = snapshot.views

        return VStack(alignment: .leading, spacing: 10) {
            LedgerSectionHeader(
                title: "本月预算",
                subtitle: "当前进行中的预算 · 各币种独立展示",
                actionTitle: "管理预算",
                actionIdentifier: "dashboard.budgets.manage"
            ) {
                router.openBudgets()
            }

            LedgerCard {
                if let error = snapshot.errorMessage {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("预算信息暂时无法加载")
                            .font(.subheadline.weight(.semibold))
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if views.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "chart.pie")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("还没有本月预算")
                                    .font(.subheadline.weight(.semibold))
                                Text("设置预算，跟踪本月可用额度、剩余与超额。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                        }
                        Button("创建预算") {
                            router.openBudgets()
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("dashboard.budgets.emptyAction")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(views.prefix(3).enumerated()), id: \.element.id) { index, view in
                            Button {
                                router.openBudgets()
                            } label: {
                                DashboardBudgetRow(view: view)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboard.budgetRow")
                            if index < min(views.count, 3) - 1 {
                                Divider().padding(.vertical, 12)
                            }
                        }

                        if views.count > 3 {
                            Divider().padding(.vertical, 12)
                            Button {
                                router.openBudgets()
                            } label: {
                                HStack(spacing: 8) {
                                    Text("还有 \(views.count - 3) 个预算，查看全部")
                                        .font(.caption.weight(.semibold))
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboard.budgets.more")
                        }
                    }
                }
            }
        }
    }

    private func currentBudgetSnapshot(preferredCurrency selected: String) -> (views: [BudgetPeriodView], errorMessage: String?) {
        let now = store.now()
        do {
            let all = try store.currentBudgetPeriodViews()
            let current = all.filter { view in
                view.plan.active && view.period.startAt <= now && now < view.period.endAt
            }
            let sorted = current.sorted { lhs, rhs in
                let leftSelected = lhs.plan.currencyCode == selected
                let rightSelected = rhs.plan.currencyCode == selected
                if leftSelected != rightSelected { return leftSelected }
                if lhs.plan.name != rhs.plan.name {
                    return lhs.plan.name.localizedCompare(rhs.plan.name) == .orderedAscending
                }
                return lhs.plan.id.uuidString < rhs.plan.id.uuidString
            }
            return (sorted, nil)
        } catch {
            return ([], error.localizedDescription)
        }
    }

    // MARK: - Recent transactions

    private var recentTransactions: [TransactionAggregate] {
        Array(
            store.transactions
                .sorted(by: LedgerProjection.transactionSort)
                .prefix(5)
        )
    }

    private var recentTransactionsSection: some View {
        let transactions = recentTransactions

        return VStack(alignment: .leading, spacing: 10) {
            LedgerSectionHeader(
                title: "近期交易",
                subtitle: transactions.isEmpty ? "最近交易" : "最近 \(transactions.count) 笔 · 各币种独立显示",
                actionTitle: transactions.isEmpty ? nil : "全部账单",
                actionIdentifier: "dashboard.allTransactions"
            ) {
                router.selectedTab = .bills
            }

            LedgerCard {
                if transactions.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "list.bullet.rectangle")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("还没有交易")
                            .font(.subheadline.weight(.semibold))
                        Text("记录第一笔收入或支出，开始了解你的现金流。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        if !store.selectableAccounts.isEmpty {
                            Button("记一笔") {
                                router.openQuickAdd()
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("dashboard.empty.quickAdd")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(transactions.enumerated()), id: \.element.logicalID) { index, transaction in
                            Button {
                                router.openTransactionDetail(transaction.logicalID)
                            } label: {
                                DashboardTransactionRow(transaction: transaction, store: store)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboard.transactionRow")
                            if index < transactions.count - 1 {
                                Divider().padding(.leading, 46)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Templates

    @ViewBuilder
    private var templatesSection: some View {
        let templates = store.activeTemplates.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.name.localizedCompare(rhs.name) == .orderedAscending
        }
        if !templates.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                LedgerSectionHeader(title: "常用模板", subtitle: "点击模板仅预填草稿，保存前仍可修改")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(templates) { template in
                            DashboardTemplateButton(template: template, store: store) {
                                router.openQuickAdd(templateID: template.id)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: - Savings

    private func savingsSection(currency: String) -> some View {
        let snapshot = savingsSnapshot(preferredCurrency: currency)
        let views = snapshot.views

        return VStack(alignment: .leading, spacing: 10) {
            LedgerSectionHeader(
                title: "储蓄目标",
                subtitle: "预算式 earmark：不影响真实账户余额与收支",
                actionTitle: "全部目标",
                actionIdentifier: "dashboard.savings.manage"
            ) {
                router.openSavings()
            }

            LedgerCard {
                if let error = snapshot.errorMessage {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("储蓄目标暂时无法加载")
                            .font(.subheadline.weight(.semibold))
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if views.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "target")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("还没有储蓄目标")
                                .font(.subheadline.weight(.semibold))
                            Text("为目标 earmark 账户余额，不会重复记为支出。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button("创建目标") {
                            router.openSavings()
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("dashboard.savings.emptyAction")
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(views.prefix(2).enumerated()), id: \.element.id) { index, view in
                            Button {
                                router.openSavings()
                            } label: {
                                DashboardSavingsRow(view: view)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboard.savings.row")
                            if index < min(views.count, 2) - 1 {
                                Divider().padding(.vertical, 12)
                            }
                        }
                        if views.count > 2 {
                            Divider().padding(.vertical, 12)
                            Button {
                                router.openSavings()
                            } label: {
                                HStack(spacing: 8) {
                                    Text("还有 \(views.count - 2) 个目标，查看全部")
                                        .font(.caption.weight(.semibold))
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("dashboard.savings.more")
                        }
                    }
                }
            }
        }
    }

    private func savingsSnapshot(preferredCurrency selected: String) -> (views: [SavingsGoalView], errorMessage: String?) {
        do {
            let all = try store.savingsGoalViews()
            let active = all.filter { $0.goal.status == .active }
            let sorted = active.sorted { lhs, rhs in
                let leftSelected = lhs.goal.currencyCode == selected
                let rightSelected = rhs.goal.currencyCode == selected
                if leftSelected != rightSelected { return leftSelected }
                return lhs.goal.name.localizedCompare(rhs.goal.name) == .orderedAscending
            }
            return (sorted, nil)
        } catch {
            return ([], error.localizedDescription)
        }
    }
}
