import SwiftUI
import Foundation
import LedgerCore

/// 储蓄目标列表（不自带 NavigationStack；由 root 的 NavigationStack 包装为 sheet 或 push）。
/// 进行中 / 已结束目标、资金不足提示、账户 earmark 与可分配额度、新建入口；详情中完成分配/释放/关闭。
struct SavingsGoalListView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(AppServices.self) private var services

    @State private var goals: [SavingsGoalView] = []
    @State private var earmarks: [AccountEarmarkSummary] = []
    @State private var shortfalls: [SavingsFundingShortfall] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var showEditor = false
    @State private var showAllEarmarkAccounts = false
    @State private var now = Date()

    private var activeGoals: [SavingsGoalView] {
        goals.filter { $0.goal.status == .active }
            .sorted { lhs, rhs in
                switch (lhs.goal.dueDate, rhs.goal.dueDate) {
                case let (l?, r?): if l != r { return l < r }
                case (nil, _?): return false
                case (_?, nil): return true
                default: break
                }
                return lhs.goal.createdAt < rhs.goal.createdAt
            }
    }

    private var closedGoals: [SavingsGoalView] {
        goals.filter { $0.goal.status != .active }
            .sorted { lhs, rhs in
                if lhs.goal.updatedAt != rhs.goal.updatedAt { return lhs.goal.updatedAt > rhs.goal.updatedAt }
                return lhs.goal.name < rhs.goal.name
            }
    }

    private var relevantEarmarks: [AccountEarmarkSummary] {
        let base = earmarks.filter { $0.earmarkedMinor != 0 || $0.hasFundingShortfall || ($0.isEligibleForNewAllocation && $0.positiveBalanceMinor > 0) }
        if showAllEarmarkAccounts { return earmarks }
        return base
    }

    private var hiddenEarmarkCount: Int {
        max(0, earmarks.count - relevantEarmarks.count)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if let loadError {
                    InsightsBanner(
                        style: .error,
                        message: "储蓄目标载入失败：\(loadError)",
                        retryTitle: "重试",
                        onRetry: { Task { await reload() } },
                        identifier: "savings.error"
                    )
                }

                introCard

                if !shortfalls.isEmpty {
                    shortfallCard
                }

                if isLoading && goals.isEmpty && earmarks.isEmpty {
                    InsightsCard { InsightsLoadingView(message: "正在载入储蓄目标与 earmark…") }
                } else if goals.isEmpty && loadError == nil {
                    InsightsCard {
                        InsightsEmptyState(
                            systemImage: "target",
                            title: "还没有储蓄目标",
                            message: "创建储蓄目标，从同币种资产账户的可分配额度中标记已保留金额（earmark）。它不会改变账户真实余额，也不会产生收支。",
                            actionTitle: "新建储蓄目标",
                            actionIdentifier: "savings.emptyAdd",
                            action: { showEditor = true }
                        )
                    }
                    .accessibilityIdentifier("savings.empty")
                } else {
                    if !activeGoals.isEmpty {
                        sectionHeader(
                            title: "进行中（\(activeGoals.count)）",
                            subtitle: "进度 = 净已分配 ÷ 目标金额，允许达到并超过目标；资金不足仅提示，不自动修改历史分配。",
                            identifier: "savings.active"
                        )
                        ForEach(activeGoals, id: \.id) { goal in
                            goalCard(goal, isActive: true)
                        }
                    } else if !goals.isEmpty {
                        Text("当前没有进行中的储蓄目标；已结束目标见下方，可新建目标继续储蓄。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }

                    if !closedGoals.isEmpty {
                        sectionHeader(
                            title: "已结束（\(closedGoals.count)）",
                            subtitle: "完成 / 归档 / 取消的目标；历史分配记录与关闭时选择的处置保留，可查看详情或在已保留时释放。",
                            identifier: "savings.closed"
                        )
                        ForEach(closedGoals, id: \.id) { goal in
                            goalCard(goal, isActive: false)
                        }
                    }
                }

                if !earmarks.isEmpty {
                    earmarkCard
                }

                Button {
                    router.openQuickAdd(kind: .transfer)
                } label: {
                    Label("真实转账需另建转账", systemImage: "arrow.left.arrow.right")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 4)
                .accessibilityIdentifier("savings.transfer")

                Text("储蓄 earmark 不是真实转账，不会从银行扣款，也不计入收入/支出或预算；真实资金转移请在转账中单独记录，避免同一金额既作转账支出又作储蓄支出。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("savings.footer")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("储蓄目标")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showEditor = true
                } label: {
                    Label("新建储蓄目标", systemImage: "plus")
                }
                .accessibilityLabel("新建储蓄目标")
                .accessibilityIdentifier("savings.add")
            }
        }
        .refreshable { await reload() }
        .task { await reload() }
        .onChange(of: store.projection.savingsGoals) { _, _ in Task { await reload() } }
        .onChange(of: store.projection.savingsAllocations) { _, _ in Task { await reload() } }
        .onChange(of: store.transactions) { _, _ in Task { await reload() } }
        .onChange(of: store.accounts) { _, _ in Task { await reload() } }
        .onChange(of: store.accountTypes) { _, _ in Task { await reload() } }
        .sheet(isPresented: $showEditor) {
            SavingsGoalEditorSheet(
                existing: nil,
                defaultCurrencyCode: store.settings.defaultCurrencyCode,
                onSaved: { Task { await reload() } }
            )
        }
        .accessibilityIdentifier("savings.list")
    }

    // MARK: - 说明

    private var introCard: some View {
        InsightsCard("预算式储蓄 earmark", systemImage: "leaf") {
            VStack(alignment: .leading, spacing: 8) {
                Text("目标金额只是计划；实际进度取决于你从同币种资产账户标记的“已保留资金”（earmark）。分配与释放只调整 earmark，不转账、不改变账户真实余额、不产生收入或支出，也不进入预算。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("可分配额度 = max(0, 账户当前余额) − 该账户全部目标的净 earmark。账户后续支出导致余额不足时只提示资金缺口，不自动修改历史分配。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("savings.intro")
    }

    // MARK: - 资金不足

    private var shortfallCard: some View {
        let hidden = services.isAmountHidden
        return InsightsCard("资金不足提示", systemImage: "exclamationmark.triangle", footnote: "资金不足仅作提示：不会自动修改历史分配，也不会自动释放或扣款。请释放部分分配、向账户补充资金，或调整目标。") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(shortfalls.enumerated()), id: \.element.id) { index, shortfall in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(shortfall.accountName)
                                .font(.subheadline.weight(.semibold))
                            InsightsBadge(text: shortfall.currencyCode, tint: .secondary)
                            InsightsBadge(text: "涉及 \(shortfall.goalIDs.count) 个目标", tint: .secondary)
                            Spacer(minLength: 4)
                            Text("缺口")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            InsightsAmountText(minor: shortfall.shortfallMinor, currencyCode: shortfall.currencyCode, font: .subheadline.weight(.semibold), color: .orange)
                        }
                        Text("当前余额 \(InsightsFormat.amount(minor: shortfall.currentBalanceMinor, currencyCode: shortfall.currencyCode, isHidden: hidden)) · 正余额 \(InsightsFormat.amount(minor: shortfall.positiveBalanceMinor, currencyCode: shortfall.currencyCode, isHidden: hidden)) · 已保留 \(InsightsFormat.amount(minor: shortfall.earmarkedMinor, currencyCode: shortfall.currencyCode, isHidden: hidden))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .accessibilityIdentifier("savings.shortfall")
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

    // MARK: - 目标卡片

    private func goalCard(_ goal: SavingsGoalView, isActive: Bool) -> some View {
        let accent = Color.insightsColor(goal.goal.colorHex)
        return InsightsCard {
            NavigationLink {
                SavingsGoalDetailView(goalID: goal.goal.id)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: goal.goal.icon)
                            .font(.title3)
                            .foregroundStyle(accent)
                            .frame(width: 40, height: 40)
                            .background(accent.opacity(0.14), in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(goal.goal.name)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                InsightsBadge(
                                    text: goal.goal.status.title,
                                    systemImage: SavingsDisplay.statusIcon(goal.goal.status),
                                    tint: SavingsDisplay.statusTint(goal.goal.status)
                                )
                            }
                            HStack(spacing: 6) {
                                InsightsBadge(text: goal.goal.currencyCode, tint: .secondary)
                                if let due = goal.goal.dueDate {
                                    Text("截止 \(store.calendar.shortDateTitle(due))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if isOverdue(goal) {
                                        InsightsBadge(text: "已过截止日", systemImage: "clock.badge.exclamationmark", tint: .orange)
                                    }
                                } else {
                                    Text("无截止日")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 6)
                            .accessibilityHidden(true)
                    }

                    SavingsGoalProgressSummary(view: goal)

                    if !isActive {
                        Text(closedDispositionText(goal))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if goal.hasFundingShortfall {
                        Text("资金不足：有账户当前余额低于已保留金额；仅提示，不会自动修改历史分配。请进入详情查看按账户缺口。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let note = goal.goal.note, !note.isEmpty {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(cardAccessibilityLabel(goal))
            .accessibilityHint("查看目标详情、按账户 earmark、分配记录与分配/释放操作")
            .accessibilityIdentifier("savings.goal.\(goal.goal.id.uuidString)")
        }
    }

    private func isOverdue(_ goal: SavingsGoalView) -> Bool {
        guard goal.goal.status == .active, let due = goal.goal.dueDate else { return false }
        return store.calendar.startOfDay(due) < store.calendar.startOfDay(now) && !goal.isReached
    }

    private func closedDispositionText(_ goal: SavingsGoalView) -> String {
        let hidden = services.isAmountHidden
        if goal.netAllocatedMinor > 0 {
            return "结束处置：保留分配 \(InsightsFormat.amount(minor: goal.netAllocatedMinor, currencyCode: goal.goal.currencyCode, isHidden: hidden))（仍占用账户可分配额度，可在详情中释放）。"
        }
        let hasAnyAllocations = store.projection.savingsAllocations.contains { $0.goalID == goal.goal.id }
        if hasAnyAllocations {
            return "结束处置：净 earmark 已清零（历史分配与释放记录保留）。"
        }
        return "结束处置：无分配记录。"
    }

    private func cardAccessibilityLabel(_ goal: SavingsGoalView) -> String {
        let hidden = services.isAmountHidden
        let target = InsightsFormat.amountAccessibilityLabel(minor: goal.targetMinor, currencyCode: goal.goal.currencyCode, isHidden: hidden)
        let net = InsightsFormat.amountAccessibilityLabel(minor: goal.netAllocatedMinor, currencyCode: goal.goal.currencyCode, isHidden: hidden, signed: true)
        let progress: String
        if hidden {
            progress = "进度比例已隐藏"
        } else {
            progress = InsightsFormat.basisPointsText(goal.progressBasisPoints, isHidden: false)
        }
        let state = goal.isOverTarget ? "超目标达成" : (goal.isReached ? "已达成" : "未达成")
        let shortfall = goal.hasFundingShortfall ? "，存在资金不足" : ""
        return "\(goal.goal.name)，\(goal.goal.status.title)，净已分配 \(net)，目标 \(target)，进度 \(progress)，\(state)\(shortfall)"
    }

    // MARK: - 账户 earmark 汇总

    private var earmarkCard: some View {
        let hidden = services.isAmountHidden
        return InsightsCard("账户 earmark 与可分配额度", systemImage: "building.columns", footnote: "earmark 不改变账户真实余额；可分配额度 = max(0, 当前余额) − 该账户全部目标的净 earmark。负可分配额度表示资金缺口（仅提示）。归档账户保留历史 earmark，但不能新增分配。") {
            VStack(alignment: .leading, spacing: 10) {
                if relevantEarmarks.isEmpty {
                    Text("当前没有账户有正余额或 earmark。请先创建/存入同币种资产账户。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(relevantEarmarks.enumerated()), id: \.element.accountID) { index, account in
                        if index > 0 { Divider() }
                        earmarkRow(account, hidden: hidden)
                    }
                }
                if hiddenEarmarkCount > 0 {
                    Button {
                        showAllEarmarkAccounts = true
                    } label: {
                        Label("显示其余 \(hiddenEarmarkCount) 个无余额无 earmark 的账户", systemImage: "eye")
                            .font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("savings.earmarks.showAll")
                }
                if showAllEarmarkAccounts && earmarks.count > 0 {
                    Button("仅显示有余额或 earmark 的账户") { showAllEarmarkAccounts = false }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("savings.earmarks.showRelevant")
                }
            }
        }
        .accessibilityIdentifier("savings.earmarks")
    }

    private func earmarkRow(_ account: AccountEarmarkSummary, hidden: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(account.accountName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                InsightsBadge(text: account.currencyCode, tint: .secondary)
                if account.isSystem {
                    InsightsBadge(text: "系统", tint: .secondary)
                }
                if account.isArchived {
                    InsightsBadge(text: "已归档", tint: .secondary)
                }
                if account.hasFundingShortfall {
                    InsightsBadge(text: "资金缺口", systemImage: "exclamationmark.triangle.fill", tint: .orange)
                } else if account.isEligibleForNewAllocation {
                    InsightsBadge(text: "可分配", systemImage: "checkmark.circle", tint: .green)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 1) {
                    HStack(spacing: 4) {
                        Text("可分配")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(
                            minor: account.availableMinor,
                            currencyCode: account.currencyCode,
                            signed: true,
                            font: .subheadline.weight(.semibold),
                            color: account.availableMinor < 0 ? .orange : .primary
                        )
                    }
                    Text(account.isEligibleForNewAllocation
                         ? "可新增分配 \(InsightsFormat.amount(minor: max(0, account.availableMinor), currencyCode: account.currencyCode, isHidden: hidden))"
                         : (account.hasFundingShortfall ? "有资金缺口，暂不可新增分配" : "不可新增分配（仅保留历史 earmark）"))
                        .font(.caption2)
                        .foregroundStyle(account.hasFundingShortfall ? Color.orange : Color.secondary)
                }
            }
            Text("当前余额 \(InsightsFormat.amount(minor: account.currentBalanceMinor, currencyCode: account.currencyCode, isHidden: hidden)) · 正余额 \(InsightsFormat.amount(minor: account.positiveBalanceMinor, currencyCode: account.currencyCode, isHidden: hidden)) · 已保留 \(InsightsFormat.amount(minor: account.earmarkedMinor, currencyCode: account.currencyCode, isHidden: hidden))\(account.hasFundingShortfall ? " · 缺口 \(InsightsFormat.amount(minor: account.fundingShortfallMinor, currencyCode: account.currencyCode, isHidden: hidden))" : "")")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(account.accountName)，可分配 \(InsightsFormat.amountAccessibilityLabel(minor: account.availableMinor, currencyCode: account.currencyCode, isHidden: hidden, signed: true))，当前余额 \(InsightsFormat.amountAccessibilityLabel(minor: account.currentBalanceMinor, currencyCode: account.currencyCode, isHidden: hidden))，已保留 \(InsightsFormat.amountAccessibilityLabel(minor: account.earmarkedMinor, currencyCode: account.currencyCode, isHidden: hidden))\(account.hasFundingShortfall ? "，资金缺口 \(InsightsFormat.amountAccessibilityLabel(minor: account.fundingShortfallMinor, currencyCode: account.currencyCode, isHidden: hidden))" : "")")
    }

    // MARK: - 载入

    @MainActor
    private func reload() async {
        now = store.now()
        loadError = nil
        do {
            goals = try store.savingsGoalViews()
            earmarks = try store.savingsAccountEarmarks()
            shortfalls = try store.savingsFundingShortfalls()
            isLoading = false
        } catch {
            isLoading = false
            loadError = error.localizedDescription
        }
    }
}
