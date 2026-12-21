import SwiftUI
import Foundation
import LedgerCore

/// 预算列表（不自带 NavigationStack；由 root 的 NavigationStack 包装为 sheet 或 push）。
/// 进行中 / 已停用 / 历史周期分组；创建、编辑、启用停用、删除（仅无周期）、调整基准与账单钻取。
struct BudgetListView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(AppServices.self) private var services

    @State private var views: [BudgetPeriodView] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var showEditor = false
    @State private var now = Date()
    @State private var actionError: String?
    @State private var actionMessage: String?
    @State private var isBusy = false
    @State private var pendingDeactivate: BudgetPlan?
    @State private var pendingDelete: BudgetPlan?
    @State private var showAllHistory = false

    private var activePlans: [BudgetPlan] {
        store.projection.budgetPlans
            .filter(\.active)
            .sorted { lhs, rhs in
                if lhs.startAt != rhs.startAt { return lhs.startAt < rhs.startAt }
                return lhs.name < rhs.name
            }
    }

    private var inactivePlans: [BudgetPlan] {
        store.projection.budgetPlans
            .filter { !$0.active }
            .sorted { lhs, rhs in
                if lhs.startAt != rhs.startAt { return lhs.startAt < rhs.startAt }
                return lhs.name < rhs.name
            }
    }

    private var pastViews: [BudgetPeriodView] {
        views.filter { $0.period.endAt <= now }
            .sorted { lhs, rhs in
                if lhs.period.startAt != rhs.period.startAt { return lhs.period.startAt > rhs.period.startAt }
                return lhs.plan.name < rhs.plan.name
            }
    }

    private var visibleHistory: [BudgetPeriodView] {
        if showAllHistory || pastViews.count <= 8 { return pastViews }
        return Array(pastViews.prefix(8))
    }

    private var hasAnyBudget: Bool {
        !store.projection.budgetPlans.isEmpty || !views.isEmpty
    }

    private func currentView(for plan: BudgetPlan) -> BudgetPeriodView? {
        views.first { $0.plan.id == plan.id && $0.period.startAt <= now && now < $0.period.endAt }
    }

    private func latestView(for plan: BudgetPlan) -> BudgetPeriodView? {
        views.filter { $0.plan.id == plan.id }.max { $0.period.startAt < $1.period.startAt }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if let actionMessage {
                    InsightsBanner(style: .success, message: actionMessage, identifier: "budgets.notice")
                }
                if let loadError {
                    InsightsBanner(
                        style: .error,
                        message: "预算周期载入失败：\(loadError)",
                        retryTitle: "重试",
                        onRetry: { Task { await reload() } },
                        identifier: "budgets.error"
                    )
                }

                InsightsBanner(
                    style: .info,
                    message: "预算按币种、范围与周期独立执行：月度总预算与分类预算分别展示、绝不相加；不同范围预算不求和冒充总预算。已使用为期间净支出（含手续费与本人分账份额，扣除退款），负净支出如实显示、不产生负结转。",
                    identifier: "budgets.disclaimer"
                )

                if !hasAnyBudget && !isLoading {
                    InsightsCard {
                        InsightsEmptyState(
                            systemImage: "target",
                            title: "还没有预算",
                            message: "创建月度总预算、分类预算或自定义周期预算，按周期跟踪已使用、可用额度、结转与超额。不同币种与范围独立计算。",
                            actionTitle: "创建第一个预算",
                            actionIdentifier: "budgets.emptyCreate",
                            action: { showEditor = true }
                        )
                    }
                    .accessibilityIdentifier("budgets.empty")
                } else {
                    if isLoading && views.isEmpty && !store.projection.budgetPlans.isEmpty {
                        InsightsCard { InsightsLoadingView(message: "正在载入并计算预算周期…") }
                    }

                    if !activePlans.isEmpty {
                        sectionHeader(
                            title: "进行中",
                            subtitle: "截至当前时刻的周期；编辑规则仅影响未生成的未来周期，已有周期快照不变。",
                            identifier: "budgets.current"
                        )
                        ForEach(activePlans, id: \.id) { plan in
                            planCard(plan: plan, isActive: true)
                        }
                    }

                    if !inactivePlans.isEmpty {
                        sectionHeader(
                            title: "已停用",
                            subtitle: "停止生成新周期，历史周期与快照保留；可随时重新启用。",
                            identifier: "budgets.inactive"
                        )
                        ForEach(inactivePlans, id: \.id) { plan in
                            planCard(plan: plan, isActive: false)
                        }
                    }

                    if !pastViews.isEmpty {
                        sectionHeader(
                            title: "历史周期（\(pastViews.count)）",
                            subtitle: "历史周期使用物化时的基础金额快照；usage 与结转链按当前有效交易事实重算。",
                            identifier: "budgets.history"
                        )
                        ForEach(Array(visibleHistory.enumerated()), id: \.element.id) { index, view in
                            if index > 0 { Divider().padding(.vertical, 2) }
                            historyRow(view)
                        }
                        if pastViews.count > 8 {
                            Button {
                                showAllHistory.toggle()
                            } label: {
                                Label(showAllHistory ? "仅显示最近 8 期历史周期" : "显示全部 \(pastViews.count) 期历史周期", systemImage: showAllHistory ? "chevron.up" : "chevron.down")
                                    .font(.subheadline)
                            }
                            .buttonStyle(.borderless)
                            .padding(.horizontal, 4)
                            .accessibilityIdentifier("budgets.toggleHistory")
                        }
                    }

                    if activePlans.isEmpty && inactivePlans.isEmpty && !views.isEmpty {
                        Text("当前没有生效的预算计划，仅展示可查看的历史周期。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }
                }

                Text("预算周期截至当前时刻物化；尚未到来的未来周期不会提前生成或外推使用额。所有金额与阈值均按精确整数计算。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("预算")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showEditor = true
                } label: {
                    Label("新建预算", systemImage: "plus")
                }
                .accessibilityLabel("新建预算")
                .accessibilityIdentifier("budgets.add")
            }
        }
        .refreshable { await reload() }
        .task { await reload() }
        .onChange(of: store.transactions) { _, _ in Task { await reload() } }
        .onChange(of: store.projection.budgetPlans) { _, _ in Task { await reload() } }
        .onChange(of: store.projection.budgetPeriods) { _, _ in Task { await reload() } }
        .onChange(of: store.categories) { _, _ in Task { await reload() } }
        .sheet(isPresented: $showEditor) {
            BudgetPlanEditorSheet(onSaved: {
                Task { await reload() }
            })
        }
        .confirmationDialog(
            "停用预算？",
            isPresented: Binding(
                get: { pendingDeactivate != nil },
                set: { if !$0 { pendingDeactivate = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeactivate
        ) { plan in
            Button("停用并保留历史") {
                pendingDeactivate = nil
                Task { await setActive(plan, active: false) }
            }
            Button("取消", role: .cancel) { pendingDeactivate = nil }
        } message: { plan in
            Text("停用「\(plan.name)」后不再生成新周期，历史周期与快照保留；可随时重新启用。")
        }
        .confirmationDialog(
            "删除预算？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { plan in
            Button("删除", role: .destructive) {
                let target = plan
                pendingDelete = nil
                Task { await deletePlan(target) }
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { plan in
            Text("仅未生成任何周期的预算可删除；删除「\(plan.name)」后不可恢复。")
        }
        .alert("操作未完成", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("好", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .accessibilityIdentifier("budgets.list")
    }

    // MARK: - 小节标题

    private func sectionHeader(title: String, subtitle: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(identifier)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }

    // MARK: - 计划卡片

    @ViewBuilder
    private func planCard(plan: BudgetPlan, isActive: Bool) -> some View {
        let current = currentView(for: plan)
        let latest = latestView(for: plan)
        let scope = BudgetScope.scopeText(for: plan, categories: store.categories)
        let canDelete = !(store.projection.budgetPeriods.contains { $0.planID == plan.id } || !views.filter { $0.plan.id == plan.id }.isEmpty)

        InsightsCard {
            VStack(alignment: .leading, spacing: 10) {
                NavigationLink {
                    BudgetPlanDetailView(planID: plan.id)
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(plan.name)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                            InsightsBadge(
                                text: isActive ? "进行中" : "已停用",
                                systemImage: isActive ? "play.circle.fill" : "pause.circle.fill",
                                tint: isActive ? .green : .secondary
                            )
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        HStack(spacing: 6) {
                            InsightsBadge(text: scope, tint: .secondary)
                            InsightsBadge(text: plan.periodKind.title, tint: .secondary)
                            InsightsBadge(text: plan.currencyCode, tint: .secondary)
                            Spacer(minLength: 0)
                        }
                        if plan.rolloverEnabled || plan.endAt != nil {
                            HStack(spacing: 6) {
                                if plan.rolloverEnabled {
                                    InsightsBadge(text: "启用结转", systemImage: "arrow.triangle.turn.up.right.diamond.fill", tint: .blue)
                                }
                                if let endAt = plan.endAt {
                                    InsightsBadge(text: "至 \(store.calendar.shortDateTitle(endAt.addingTimeInterval(-1)))", tint: .secondary)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        BudgetThresholdBadges(basisPoints: plan.thresholdBasisPoints)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(plan.name)，\(scope)，\(plan.periodKind.title)，\(plan.currencyCode)，\(isActive ? "进行中" : "已停用")")
                .accessibilityHint("查看预算详情、历史周期与调整基准")
                .accessibilityIdentifier("budgets.card.\(plan.id.uuidString)")

                if let current {
                    Divider()
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        InsightsBadge(text: "当前期", systemImage: "circle.fill", tint: .accentColor)
                        Text(InsightsFormat.dateRange(DateRange(start: current.period.startAt, end: current.period.endAt), calendar: store.calendar))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    BudgetPeriodMetricsView(view: current, showBaseBreakdown: true)
                } else if let latest {
                    Divider()
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        InsightsBadge(text: isActive ? "暂无当前期 · 最近周期" : "已停用 · 最近周期", systemImage: "clock", tint: .secondary)
                        Text(InsightsFormat.dateRange(DateRange(start: latest.period.startAt, end: latest.period.endAt), calendar: store.calendar))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    BudgetPeriodMetricsView(view: latest, showBaseBreakdown: true)
                } else {
                    Divider()
                    Text(plan.startAt > now
                         ? "尚未开始：自 \(store.calendar.shortDateTitle(plan.startAt)) 起生效；未来周期不会提前外推，到期后物化。"
                         : (isActive ? "当前没有生效周期；可进入详情检查起止日期。" : "已停用，尚无已物化周期。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                HStack(spacing: 8) {
                    if let drillView = current ?? latest {
                        Button {
                            router.openBills(filter: BudgetDrilldown.filter(plan: plan, period: drillView.period))
                        } label: {
                            Label("查看账单", systemImage: "list.bullet.rectangle")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("budgets.drill.\(plan.id.uuidString)")
                    }

                    if isActive {
                        Button {
                            pendingDeactivate = plan
                        } label: {
                            Label("停用", systemImage: "pause.circle")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(isBusy)
                        .accessibilityIdentifier("budgets.deactivate.\(plan.id.uuidString)")
                    } else {
                        Button {
                            Task { await setActive(plan, active: true) }
                        } label: {
                            Label("启用", systemImage: "play.circle")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isBusy)
                        .accessibilityIdentifier("budgets.activate.\(plan.id.uuidString)")
                    }

                    Spacer(minLength: 0)

                    if canDelete {
                        Button(role: .destructive) {
                            pendingDelete = plan
                        } label: {
                            Label("删除", systemImage: "trash")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(isBusy)
                        .accessibilityIdentifier("budgets.delete.\(plan.id.uuidString)")
                    }
                }

                if !canDelete {
                    Text("已有历史周期：只能停用并保留历史，不能删除。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .accessibilityIdentifier("budgets.plan.\(plan.id.uuidString)")
    }

    // MARK: - 历史行

    private func historyRow(_ view: BudgetPeriodView) -> some View {
        let scope = BudgetScope.scopeText(for: view.plan, categories: store.categories)
        return InsightsCard {
            VStack(alignment: .leading, spacing: 8) {
                NavigationLink {
                    BudgetPlanDetailView(planID: view.plan.id)
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(view.plan.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            InsightsBadge(text: scope, tint: .secondary)
                            if !view.plan.active {
                                InsightsBadge(text: "已停用", tint: .secondary)
                            }
                            Spacer(minLength: 4)
                            Text(InsightsFormat.dateRange(DateRange(start: view.period.startAt, end: view.period.endAt), calendar: store.calendar))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        BudgetPeriodMetricsView(view: view, showBaseBreakdown: false)
                        HStack(spacing: 6) {
                            Text("快照基准 \(InsightsFormat.amount(minor: view.period.baseMinorSnapshot, currencyCode: view.plan.currencyCode, isHidden: services.isAmountHidden))")
                            Text("·")
                            Text("可用 \(InsightsFormat.amount(minor: view.availableMinor, currencyCode: view.plan.currencyCode, isHidden: services.isAmountHidden))")
                        }
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(view.plan.name) 历史周期 \(InsightsFormat.dateRange(DateRange(start: view.period.startAt, end: view.period.endAt), calendar: store.calendar))")
                .accessibilityHint("查看该预算详情与历史周期")
                .accessibilityIdentifier("budgets.historyRow.\(view.period.id.uuidString)")

                Button {
                    router.openBills(filter: BudgetDrilldown.filter(plan: view.plan, period: view.period))
                } label: {
                    Label("查看该期账单", systemImage: "list.bullet.rectangle")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("budgets.historyDrill.\(view.period.id.uuidString)")
            }
        }
    }

    // MARK: - 载入与操作

    @MainActor
    private func reload() async {
        let currentNow = store.now()
        now = currentNow
        if views.isEmpty { isLoading = true }
        loadError = nil
        do {
            // 历史周期查看前保存物化到当前时刻（重复调用幂等）。
            _ = try await store.materializeBudgetPeriods(through: currentNow)
            views = try store.budgetPeriodViews(through: currentNow)
            isLoading = false
        } catch {
            isLoading = false
            loadError = error.localizedDescription
        }
    }

    @MainActor
    private func setActive(_ plan: BudgetPlan, active: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        actionError = nil
        actionMessage = nil
        defer { isBusy = false }
        do {
            try await store.setBudgetPlanActive(id: plan.id, active: active)
            if active {
                _ = try await store.materializeBudgetPeriods(through: store.now())
                actionMessage = "已启用「\(plan.name)」，并按规则物化截至当前的周期。"
            } else {
                actionMessage = "已停用「\(plan.name)」；不再生成新周期，历史周期保留。"
            }
            await reload()
        } catch {
            actionError = error.localizedDescription
        }
    }

    @MainActor
    private func deletePlan(_ plan: BudgetPlan) async {
        guard !isBusy else { return }
        isBusy = true
        actionError = nil
        actionMessage = nil
        defer { isBusy = false }
        do {
            try await store.deleteBudgetPlan(id: plan.id)
            actionMessage = "已删除预算「\(plan.name)」。"
            await reload()
        } catch {
            actionError = error.localizedDescription
        }
    }
}
