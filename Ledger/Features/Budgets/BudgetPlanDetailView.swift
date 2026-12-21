import SwiftUI
import Foundation
import LedgerCore

/// 预算详情：基本信息、当前期执行、历史周期、调整某期基准、编辑/停用/删除与账单钻取。
/// 不自带 NavigationStack（由 BudgetListView 所在 NavigationStack push）。
struct BudgetPlanDetailView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let planID: UUID

    @State private var views: [BudgetPeriodView] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var actionError: String?
    @State private var actionMessage: String?
    @State private var isBusy = false
    @State private var showEditor = false
    @State private var adjustingView: BudgetPeriodView?
    @State private var showToggleConfirm = false
    @State private var showDeleteConfirm = false
    @State private var showAllHistory = false
    @State private var now = Date()

    private var plan: BudgetPlan? {
        store.projection.budgetPlans.first(where: { $0.id == planID })
    }

    private var currentView: BudgetPeriodView? {
        views.first { $0.period.startAt <= now && now < $0.period.endAt }
    }

    private var historyViews: [BudgetPeriodView] {
        views.filter { $0.period.endAt <= now }.sorted { $0.period.startAt > $1.period.startAt }
    }

    private var visibleHistory: [BudgetPeriodView] {
        if showAllHistory || historyViews.count <= 6 { return historyViews }
        return Array(historyViews.prefix(6))
    }

    private var hasAnyPeriod: Bool {
        !views.isEmpty || store.projection.budgetPeriods.contains { $0.planID == planID }
    }

    var body: some View {
        Group {
            if let plan {
                content(plan)
            } else {
                InsightsEmptyState(
                    systemImage: "target",
                    title: "预算不存在或已删除",
                    message: "该预算可能已被删除，或尚未同步到本设备。",
                    actionTitle: "返回预算列表",
                    actionIdentifier: "budgetDetail.back",
                    action: { dismiss() }
                )
                .padding(16)
                .background(Color(.systemGroupedBackground))
            }
        }
        .navigationTitle(plan?.name ?? "预算详情")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .onChange(of: store.transactions) { _, _ in Task { await reload() } }
        .onChange(of: store.projection.budgetPeriods) { _, _ in Task { await reload() } }
        .sheet(isPresented: $showEditor) {
            if let plan {
                BudgetPlanEditorSheet(existing: plan) {
                    Task { await reload() }
                }
            }
        }
        .sheet(item: $adjustingView) { view in
            BudgetBaseAdjustSheet(view: view) {
                actionMessage = "已调整该期基准金额；该期与后续结转链已按新事实重算（已有的其它周期快照保持不变）。"
                Task { await reload() }
            }
        }
        .confirmationDialog("停用预算？", isPresented: $showToggleConfirm, titleVisibility: .visible) {
            Button("停用并保留历史") { Task { await setActive(false) } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("停用后不再生成新周期，历史周期保留；可随时重新启用。")
        }
        .confirmationDialog("删除预算？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) { Task { await deletePlan() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅未生成任何周期的预算可删除；删除后不可恢复。")
        }
        .alert("操作未完成", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("好", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    // MARK: - 内容

    @ViewBuilder
    private func content(_ plan: BudgetPlan) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let actionMessage {
                    InsightsBanner(style: .success, message: actionMessage, identifier: "budgetDetail.notice")
                }
                if let loadError {
                    InsightsBanner(style: .error, message: "预算周期载入失败：\(loadError)", retryTitle: "重试", onRetry: { Task { await reload() } }, identifier: "budgetDetail.error")
                }
                headerCard(plan)
                if isLoading && views.isEmpty {
                    InsightsCard { InsightsLoadingView(message: "正在物化并计算预算周期…") }
                } else {
                    currentSection(plan)
                    historySection
                    futureNote(plan)
                }
                actionSection(plan)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground))
        .refreshable { await reload() }
        .accessibilityIdentifier("budgetDetail")
    }

    private func headerCard(_ plan: BudgetPlan) -> some View {
        let scope = BudgetScope.scopeText(for: plan, categories: store.categories)
        let endText: String = plan.endAt.map { end in
            InsightsFormat.dateRange(DateRange(start: plan.startAt, end: end), calendar: store.calendar)
        } ?? "长期有效（未设置结束日期）"
        return InsightsCard("预算规则", systemImage: "target") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(plan.name)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    InsightsBadge(
                        text: plan.active ? "进行中" : "已停用",
                        systemImage: plan.active ? "play.circle.fill" : "pause.circle.fill",
                        tint: plan.active ? .green : .secondary
                    )
                }

                HStack(spacing: 6) {
                    InsightsBadge(text: scope, tint: .secondary)
                    InsightsBadge(text: plan.periodKind.title, tint: .secondary)
                    InsightsBadge(text: plan.currencyCode, tint: .secondary)
                    if plan.rolloverEnabled {
                        InsightsBadge(text: "启用结转", systemImage: "arrow.triangle.turn.up.right.diamond.fill", tint: .blue)
                    } else {
                        InsightsBadge(text: "不结转", tint: .secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    infoRow(title: "规则基准", valueView: AnyView(InsightsAmountText(minor: plan.baseMinor, currencyCode: plan.currencyCode, font: .subheadline.weight(.semibold))))
                    infoRow(title: "起始", valueView: AnyView(Text(store.calendar.shortDateTitle(plan.startAt)).font(.subheadline)))
                    infoRow(title: "区间", valueView: AnyView(Text(endText).font(.subheadline).multilineTextAlignment(.trailing)))
                    infoRow(title: "已物化周期", valueView: AnyView(Text("\(views.count) 期（截至当前时刻）").font(.subheadline)))
                }
                .padding(10)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                BudgetThresholdBadges(basisPoints: plan.thresholdBasisPoints)

                InsightsBanner(
                    style: .info,
                    message: "编辑规则仅影响未生成的未来周期，已有周期快照不变；修改某期基准需在下方显式“调整本期基准”，由系统重算该期与后续结转链。超期不外推：不展示尚未生成的未来周期。"
                )

                HStack(spacing: 8) {
                    Button {
                        showEditor = true
                    } label: {
                        Label("编辑预算", systemImage: "pencil")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy)
                    .accessibilityIdentifier("budgetDetail.edit")

                    if plan.active {
                        Button {
                            showToggleConfirm = true
                        } label: {
                            Label("停用", systemImage: "pause.circle")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .disabled(isBusy)
                        .accessibilityIdentifier("budgetDetail.deactivate")
                    } else {
                        Button {
                            Task { await setActive(true) }
                        } label: {
                            Label("启用", systemImage: "play.circle")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isBusy)
                        .accessibilityIdentifier("budgetDetail.activate")
                    }
                }
                .accessibilityIdentifier("budgetDetail.actions")

                if isBusy {
                    InsightsLoadingView(message: "正在保存…")
                }
            }
        }
        .accessibilityIdentifier("budgetDetail.header")
    }

    private func infoRow(title: String, valueView: AnyView) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            valueView
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - 当前期

    @ViewBuilder
    private func currentSection(_ plan: BudgetPlan) -> some View {
        InsightsCard("当前期执行", systemImage: "calendar.badge.clock") {
            VStack(alignment: .leading, spacing: 10) {
                if let current = currentView {
                    periodBlock(current, isCurrent: true)
                } else {
                    let future = plan.startAt > now
                    let ended = plan.endAt.map { $0 <= now } ?? false
                    InsightsEmptyState(
                        systemImage: future ? "hourglass" : "checkmark.seal",
                        title: future ? "尚未开始" : (plan.active ? "当前没有生效周期" : "预算已停用"),
                        message: future
                            ? "该预算自 \(store.calendar.shortDateTitle(plan.startAt)) 开始。未来周期不会提前外推；到期后会按规则物化。"
                            : (ended ? "该预算已结束（结束日期已过），不再生成新周期；历史周期见下方。" : "该预算当前没有覆盖此刻的周期。可检查起止日期或重新启用；历史周期仍保留。")
                    )
                }
            }
        }
        .accessibilityIdentifier("budgetDetail.current")
    }

    // MARK: - 历史周期

    @ViewBuilder
    private var historySection: some View {
        if !historyViews.isEmpty {
            InsightsCard("历史周期", systemImage: "clock.arrow.circlepath", footnote: "历史周期按当前有效交易事实重算 usage 与结转链；基础金额是物化时的快照，不会因编辑计划规则而改变（除非显式调整该期基准）。负净支出不产生负结转。") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(visibleHistory.enumerated()), id: \.element.id) { index, view in
                        if index > 0 { Divider() }
                        periodBlock(view, isCurrent: false)
                    }
                    if historyViews.count > 6 {
                        Button {
                            showAllHistory.toggle()
                        } label: {
                            Label(showAllHistory ? "仅显示最近 6 期" : "显示全部 \(historyViews.count) 期历史周期", systemImage: showAllHistory ? "chevron.up" : "chevron.down")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("budgetDetail.toggleHistory")
                    }
                }
            }
            .accessibilityIdentifier("budgetDetail.history")
        }
    }

    private func periodBlock(_ view: BudgetPeriodView, isCurrent: Bool) -> some View {
        let rangeText = InsightsFormat.dateRange(DateRange(start: view.period.startAt, end: view.period.endAt), calendar: store.calendar)
        let currency = view.plan.currencyCode
        let hidden = services.isAmountHidden
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                InsightsBadge(
                    text: isCurrent ? "当前期" : "历史周期",
                    systemImage: isCurrent ? "circle.fill" : "clock",
                    tint: isCurrent ? .accentColor : .secondary
                )
                Text(rangeText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                Text("快照基准 \(InsightsFormat.amount(minor: view.period.baseMinorSnapshot, currencyCode: currency, isHidden: hidden))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            BudgetPeriodMetricsView(view: view, showBaseBreakdown: true)

            HStack(spacing: 8) {
                Button {
                    adjustingView = view
                } label: {
                    Label(isCurrent ? "调整本期基准" : "调整该期基准", systemImage: "slider.horizontal.3")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)
                .accessibilityIdentifier(isCurrent ? "budgets.adjustCurrentBase" : "budgets.adjustBase.\(view.period.id.uuidString)")

                Button {
                    router.openBills(filter: BudgetDrilldown.filter(plan: view.plan, period: view.period))
                } label: {
                    Label("查看账单", systemImage: "list.bullet.rectangle")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("budgets.drill.\(view.period.id.uuidString)")

                Spacer(minLength: 0)
            }

            Text(isCurrent
                 ? "调整本期基准仅修改该期基础金额快照，不改未来规则；该期与后续结转链按新事实重算。"
                 : "调整该期基准会修改其基础金额快照，并影响后续相邻周期的结转链（按事实重算）；不修改计划未来规则。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("budgetDetail.period.\(view.period.id.uuidString)")
    }

    @ViewBuilder
    private func futureNote(_ plan: BudgetPlan) -> some View {
        InsightsCard {
            Text(plan.active
                 ? "截至当前时刻已物化 \(views.count) 个周期。未来周期将在日期到达后生成；未生成的未来周期不会提前展示或外推使用额。"
                 : "预算已停用：不再生成新周期；已生成的历史周期仍保留并按当前有效交易事实重算。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 删除 / 状态操作

    @ViewBuilder
    private func actionSection(_ plan: BudgetPlan) -> some View {
        InsightsCard("预算操作", systemImage: "gearshape") {
            VStack(alignment: .leading, spacing: 10) {
                if plan.active {
                    Text("停用预算：停止生成新周期，保留全部历史周期与快照，可随时重新启用；启用时会重新检查同币种/同范围/同周期类型重叠冲突。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(role: .destructive) {
                        showToggleConfirm = true
                    } label: {
                        Label("停用预算（保留历史）", systemImage: "pause.circle")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy)
                    .accessibilityIdentifier("budgetDetail.deactivateRow")
                }

                Divider()

                if hasAnyPeriod {
                    Text("该预算已有历史周期，只能停用并保留历史，不能物理删除。删除预算仅在尚未生成任何周期时可用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("删除预算（已有周期，不可用）", systemImage: "trash")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                        .accessibilityIdentifier("budgetDetail.deleteUnavailable")
                } else {
                    Text("该预算尚未生成任何周期，可安全删除。删除后不可恢复。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("删除预算", systemImage: "trash")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy)
                    .accessibilityIdentifier("budgetDetail.delete")
                }
            }
        }
        .accessibilityIdentifier("budgetDetail.operations")
    }

    // MARK: - 载入与操作

    @MainActor
    private func reload() async {
        let currentNow = store.now()
        now = currentNow
        if views.isEmpty { isLoading = true }
        loadError = nil
        do {
            // 历史周期查看前先保存物化到当前时刻（重复调用幂等）。
            _ = try await store.materializeBudgetPeriods(through: currentNow)
            let all = try store.budgetPeriodViews(through: currentNow)
            views = all.filter { $0.plan.id == planID }.sorted { $0.period.startAt > $1.period.startAt }
            isLoading = false
        } catch {
            isLoading = false
            loadError = error.localizedDescription
        }
    }

    @MainActor
    private func setActive(_ active: Bool) async {
        guard let plan, !isBusy else { return }
        isBusy = true
        actionError = nil
        actionMessage = nil
        defer { isBusy = false }
        do {
            try await store.setBudgetPlanActive(id: plan.id, active: active)
            if active {
                _ = try await store.materializeBudgetPeriods(through: store.now())
                actionMessage = "预算已重新启用，并已按规则物化截至当前的周期。"
            } else {
                actionMessage = "预算已停用；不再生成新周期，历史周期保留。"
            }
            await reload()
        } catch {
            actionError = error.localizedDescription
        }
    }

    @MainActor
    private func deletePlan() async {
        guard let plan, !isBusy else { return }
        isBusy = true
        actionError = nil
        defer { isBusy = false }
        do {
            try await store.deleteBudgetPlan(id: plan.id)
            dismiss()
        } catch {
            actionError = error.localizedDescription
        }
    }
}
