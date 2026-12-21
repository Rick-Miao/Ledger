import SwiftUI
import Foundation
import LedgerCore

/// 储蓄目标详情：进度、资金不足、按账户 earmark、可分配账户、分配/释放记录、分配/释放/关闭/编辑/删除。
/// 不自带 NavigationStack（由 SavingsGoalListView 所在 NavigationStack push）。
struct SavingsGoalDetailView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(AppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    let goalID: UUID

    @State private var goalView: SavingsGoalView?
    @State private var allocations: [SavingsAllocation] = []
    @State private var eligibleAccounts: [SavingsEligibleAccount] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var actionMessage: String?
    @State private var actionError: String?
    @State private var isBusy = false
    @State private var showEditor = false
    @State private var showAllocate = false
    @State private var showRelease = false
    @State private var showClose = false
    @State private var showDeleteConfirm = false
    @State private var showAllHistory = false
    @State private var now = Date()

    private var hasAllocationRecords: Bool {
        store.projection.savingsAllocations.contains { $0.goalID == goalID }
    }

    private var positiveEarmarks: [SavingsGoalAccountEarmark] {
        goalView?.accountEarmarks.filter { $0.netAllocatedMinor > 0 } ?? []
    }

    private var visibleAllocations: [SavingsAllocation] {
        if showAllHistory || allocations.count <= 20 { return allocations }
        return Array(allocations.prefix(20))
    }

    var body: some View {
        Group {
            if isLoading && goalView == nil {
                InsightsLoadingView(message: "正在载入储蓄目标…")
                    .padding(24)
                    .background(Color(.systemGroupedBackground))
            } else if let goalView {
                content(goalView)
            } else if let loadError {
                VStack(spacing: 12) {
                    InsightsBanner(style: .error, message: "储蓄目标载入失败：\(loadError)", retryTitle: "重试", onRetry: { Task { await reload() } })
                    Button("返回") { dismiss() }
                        .buttonStyle(.bordered)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color(.systemGroupedBackground))
            } else {
                InsightsEmptyState(
                    systemImage: "target",
                    title: "目标不存在或已删除",
                    message: "该储蓄目标可能已被删除，或尚未同步到本设备。",
                    actionTitle: "返回储蓄目标列表",
                    actionIdentifier: "savingsDetail.back",
                    action: { dismiss() }
                )
                .padding(16)
                .background(Color(.systemGroupedBackground))
            }
        }
        .navigationTitle(goalView?.goal.name ?? "储蓄目标")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .onChange(of: store.projection.savingsGoals) { _, _ in Task { await reload() } }
        .onChange(of: store.projection.savingsAllocations) { _, _ in Task { await reload() } }
        .onChange(of: store.transactions) { _, _ in Task { await reload() } }
        .onChange(of: store.accounts) { _, _ in Task { await reload() } }
        .onChange(of: store.accountTypes) { _, _ in Task { await reload() } }
        .sheet(isPresented: $showEditor) {
            if let goalView {
                SavingsGoalEditorSheet(existing: goalView.goal, defaultCurrencyCode: goalView.goal.currencyCode) {
                    actionMessage = "目标信息已更新。"
                    Task { await reload() }
                }
            }
        }
        .sheet(isPresented: $showAllocate) {
            if let goalView {
                SavingsAllocationSheet(
                    mode: .allocate,
                    goalID: goalID,
                    goalName: goalView.goal.name,
                    currencyCode: goalView.goal.currencyCode
                ) {
                    actionMessage = "已完成资金分配（earmark）；账户真实余额与收支不变。"
                    Task { await reload() }
                }
            }
        }
        .sheet(isPresented: $showRelease) {
            if let goalView {
                SavingsAllocationSheet(
                    mode: .release,
                    goalID: goalID,
                    goalName: goalView.goal.name,
                    currencyCode: goalView.goal.currencyCode
                ) {
                    actionMessage = "已释放分配；账户真实余额与收支不变。"
                    Task { await reload() }
                }
            }
        }
        .sheet(isPresented: $showClose) {
            if let goalView {
                SavingsCloseSheet(goalView: goalView) {
                    actionMessage = "目标已关闭，已按你选择的处置保留或释放分配。"
                    Task { await reload() }
                }
            }
        }
        .confirmationDialog("删除储蓄目标？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) { Task { await deleteGoal() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅没有分配记录的目标可删除；删除不会改变任何账户余额或收支，删除后不可恢复。")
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
    private func content(_ view: SavingsGoalView) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let actionMessage {
                    InsightsBanner(style: .success, message: actionMessage, identifier: "savingsDetail.notice")
                }
                headerCard(view)
                if view.hasFundingShortfall {
                    shortfallCard(view)
                }
                actionsCard(view)
                earmarksCard(view)
                if view.goal.status == .active {
                    eligibleCard(view)
                }
                historyCard(view)
                deleteCard(view)
                Text("储蓄 earmark 不是真实转账，不改变账户真实余额、不计入收入/支出或预算。真实资金转移请另建转账，避免重复计入支出。")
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
        .refreshable { await reload() }
        .accessibilityIdentifier("savings.detail")
    }

    private func headerCard(_ view: SavingsGoalView) -> some View {
        let accent = Color.insightsColor(view.goal.colorHex)
        let hidden = services.isAmountHidden
        let overdue: Bool = {
            guard view.goal.status == .active, let due = view.goal.dueDate else { return false }
            return store.calendar.startOfDay(due) < store.calendar.startOfDay(now) && !view.isReached
        }()
        return InsightsCard("目标进度", systemImage: "target") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: view.goal.icon)
                        .font(.title2)
                        .foregroundStyle(accent)
                        .frame(width: 46, height: 46)
                        .background(accent.opacity(0.14), in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(view.goal.name)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                        HStack(spacing: 6) {
                            InsightsBadge(
                                text: view.goal.status.title,
                                systemImage: SavingsDisplay.statusIcon(view.goal.status),
                                tint: SavingsDisplay.statusTint(view.goal.status)
                            )
                            InsightsBadge(text: view.goal.currencyCode, tint: .secondary)
                            if let due = view.goal.dueDate {
                                Text("截止 \(store.calendar.shortDateTitle(due))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("无截止日")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        if overdue {
                            InsightsBadge(text: "已过截止日", systemImage: "clock.badge.exclamationmark", tint: .orange)
                        }
                    }
                    Spacer(minLength: 0)
                }

                SavingsGoalProgressSummary(view: view)

                HStack(spacing: 6) {
                    Text("净已分配")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(InsightsFormat.amount(minor: view.netAllocatedMinor, currencyCode: view.goal.currencyCode, isHidden: hidden))
                        .font(.caption.weight(.semibold))
                    Text("目标")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(InsightsFormat.amount(minor: view.targetMinor, currencyCode: view.goal.currencyCode, isHidden: hidden))
                        .font(.caption.weight(.semibold))
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)

                if let note = view.goal.note, !note.isEmpty {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if overdue {
                    InsightsBanner(style: .warning, message: "已超过截止日且尚未达成目标；截止日仅作提示，不会自动扣款或修改分配。")
                }
            }
        }
        .accessibilityIdentifier("savingsDetail.header")
    }

    private func shortfallCard(_ view: SavingsGoalView) -> some View {
        let hidden = services.isAmountHidden
        let affected = view.accountEarmarks.filter { $0.accountFundingShortfallMinor > 0 || $0.affectsFundingShortfall }
        return InsightsCard("资金不足提示", systemImage: "exclamationmark.triangle", footnote: "仅提示：不会自动修改历史分配，也不会自动释放或扣款。请释放部分分配、向账户补充资金，或调整目标。") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(affected.enumerated()), id: \.element.accountID) { index, earmark in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(earmark.accountName ?? SavingsDisplay.accountName(earmark.accountID, accounts: store.accounts))
                                .font(.subheadline.weight(.semibold))
                            InsightsBadge(text: "已保留 \(InsightsFormat.amount(minor: earmark.netAllocatedMinor, currencyCode: earmark.accountCurrencyCode ?? view.goal.currencyCode, isHidden: hidden))", tint: .secondary)
                            Spacer(minLength: 4)
                            if earmark.accountFundingShortfallMinor > 0 {
                                Text("缺口")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                InsightsAmountText(minor: earmark.accountFundingShortfallMinor, currencyCode: earmark.accountCurrencyCode ?? view.goal.currencyCode, font: .subheadline.weight(.semibold), color: .orange)
                            }
                        }
                        Text("当前余额 \(InsightsFormat.amount(minor: earmark.accountCurrentBalanceMinor ?? 0, currencyCode: earmark.accountCurrencyCode ?? view.goal.currencyCode, isHidden: hidden)) · 账户可分配 \(InsightsFormat.amount(minor: earmark.accountAvailableMinor ?? 0, currencyCode: earmark.accountCurrencyCode ?? view.goal.currencyCode, isHidden: hidden))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
                if affected.isEmpty {
                    Text("该目标有账户被标记为资金不足；请查看下方按账户 earmark 明细。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("savings.shortfallDetail")
    }

    // MARK: - 操作

    private func actionsCard(_ view: SavingsGoalView) -> some View {
        let isActive = view.goal.status == .active
        return InsightsCard("目标操作", systemImage: "gearshape") {
            VStack(alignment: .leading, spacing: 10) {
                if isActive {
                    HStack(spacing: 8) {
                        Button {
                            showAllocate = true
                        } label: {
                            Label("分配资金", systemImage: "plus.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isBusy)
                        .accessibilityIdentifier("savings.allocate")

                        Button {
                            showRelease = true
                        } label: {
                            Label("释放资金", systemImage: "minus.circle")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isBusy || positiveEarmarks.isEmpty)
                        .accessibilityIdentifier("savings.release")
                    }
                    if positiveEarmarks.isEmpty {
                        Text("当前没有正的按账户净分配，暂无资金可释放。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("可释放净额合计 \(InsightsFormat.amount(minor: positiveEarmarks.reduce(Int64(0)) { $0 + $1.netAllocatedMinor }, currencyCode: view.goal.currencyCode, isHidden: services.isAmountHidden))，按账户净额释放、不能超过。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        Button {
                            showClose = true
                        } label: {
                            Label("完成 / 归档 / 取消…", systemImage: "checkmark.seal")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isBusy)
                        .accessibilityIdentifier("savings.close")

                        Button {
                            showEditor = true
                        } label: {
                            Label("编辑目标", systemImage: "pencil")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isBusy)
                        .accessibilityIdentifier("savings.edit")
                    }

                    Text("关闭目标时必须明确选择“保留分配”或“释放分配”，系统不会默认处置。分配/释放/关闭都不会改变账户真实余额与收支。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("该目标已\(view.goal.status.title)。历史分配记录与关闭时所选处置保留；关闭后不可重新开启。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        if !positiveEarmarks.isEmpty {
                            Button {
                                showRelease = true
                            } label: {
                                Label("释放保留资金", systemImage: "minus.circle")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(isBusy)
                            .accessibilityIdentifier("savings.release")
                        }
                        Button {
                            showEditor = true
                        } label: {
                            Label("编辑目标", systemImage: "pencil")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(isBusy)
                        .accessibilityIdentifier("savings.edit")
                    }
                    if !positiveEarmarks.isEmpty {
                        Text("保留的 earmark 仍占用账户可分配额度；可在此逐笔释放，释放不会改变账户真实余额与收支。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Divider()

                Button {
                    router.openQuickAdd(kind: .transfer)
                } label: {
                    Label("真实转账需另建转账", systemImage: "arrow.left.arrow.right")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("savings.transfer")

                if isBusy {
                    InsightsLoadingView(message: "正在保存…")
                }
            }
        }
        .accessibilityIdentifier("savingsDetail.actions")
    }

    // MARK: - 按账户 earmark 明细

    private func earmarksCard(_ view: SavingsGoalView) -> some View {
        let hidden = services.isAmountHidden
        return InsightsCard("按账户 earmark 明细", systemImage: "list.bullet.rectangle", footnote: "净 earmark 为该目标在此账户的带符号分配合计（正为已保留，负为释放多于分配）。账户真实余额与可分配额度来自 store 事实；earmark 不改变它们。") {
            VStack(alignment: .leading, spacing: 8) {
                if view.accountEarmarks.isEmpty {
                    Text("尚无 earmark 分配记录。可点击“分配资金”从同币种资产账户标记已保留金额。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(view.accountEarmarks.enumerated()), id: \.element.accountID) { index, earmark in
                        if index > 0 { Divider() }
                        earmarkDetailRow(earmark, goalCurrency: view.goal.currencyCode, hidden: hidden)
                    }
                }
            }
        }
        .accessibilityIdentifier("savingsDetail.earmarks")
    }

    private func earmarkDetailRow(_ earmark: SavingsGoalAccountEarmark, goalCurrency: String, hidden: Bool) -> some View {
        let currency = earmark.accountCurrencyCode ?? goalCurrency
        let name = earmark.accountName ?? SavingsDisplay.accountName(earmark.accountID, accounts: store.accounts)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if earmark.affectsFundingShortfall || earmark.accountFundingShortfallMinor > 0 {
                    InsightsBadge(text: "资金不足", systemImage: "exclamationmark.triangle.fill", tint: .orange)
                }
                Spacer(minLength: 4)
                Text("净 earmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                InsightsAmountText(
                    minor: earmark.netAllocatedMinor,
                    currencyCode: currency,
                    signed: true,
                    font: .subheadline.weight(.semibold),
                    color: earmark.netAllocatedMinor < 0 ? .orange : .primary
                )
            }
            HStack(spacing: 8) {
                if let balance = earmark.accountCurrentBalanceMinor {
                    Text("账户当前余额 \(InsightsFormat.amount(minor: balance, currencyCode: currency, isHidden: hidden))")
                }
                if let available = earmark.accountAvailableMinor {
                    Text("· 账户可分配 \(InsightsFormat.amount(minor: available, currencyCode: currency, isHidden: hidden))")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if earmark.accountFundingShortfallMinor > 0 {
                Text("资金缺口 \(InsightsFormat.amount(minor: earmark.accountFundingShortfallMinor, currencyCode: currency, isHidden: hidden))：账户当前余额低于已保留金额；不会自动修改历史分配。")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name)，净 earmark \(InsightsFormat.amountAccessibilityLabel(minor: earmark.netAllocatedMinor, currencyCode: currency, isHidden: hidden, signed: true))，\(earmark.accountCurrentBalanceMinor.map { "账户当前余额 \(InsightsFormat.amountAccessibilityLabel(minor: $0, currencyCode: currency, isHidden: hidden))" } ?? "")，\(earmark.accountAvailableMinor.map { "账户可分配 \(InsightsFormat.amountAccessibilityLabel(minor: $0, currencyCode: currency, isHidden: hidden))" } ?? "")\(earmark.accountFundingShortfallMinor > 0 ? "，资金缺口 \(InsightsFormat.amountAccessibilityLabel(minor: earmark.accountFundingShortfallMinor, currencyCode: currency, isHidden: hidden))" : "")")
    }

    // MARK: - 可分配账户

    private func eligibleCard(_ view: SavingsGoalView) -> some View {
        let hidden = services.isAmountHidden
        return InsightsCard("可继续分配的账户", systemImage: "building.columns", footnote: "只列同币种、资产性质、未归档、非系统的账户；可新增分配额度 = max(0, 当前余额) − 该账户全部目标净 earmark。同一账户多个目标的分配总额不会超过可分配额度。") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("合计可继续分配")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    InsightsAmountText(minor: view.allocatableMinor, currencyCode: view.goal.currencyCode, font: .subheadline.weight(.semibold))
                }
                if eligibleAccounts.isEmpty {
                    Text("当前没有可继续分配的同币种资产账户（可能余额不足、已归档、非资产性质或没有同币种账户）。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Array(eligibleAccounts.enumerated()), id: \.element.accountID) { index, account in
                        if index > 0 { Divider() }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(account.accountName)
                                    .font(.subheadline.weight(.semibold))
                                if account.hasFundingShortfall {
                                    InsightsBadge(text: "资金不足", tint: .orange)
                                }
                                Spacer(minLength: 4)
                                Text("可新增分配")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                InsightsAmountText(minor: account.allocatableMinor, currencyCode: account.currencyCode, font: .subheadline.weight(.semibold))
                            }
                            Text("当前余额 \(InsightsFormat.amount(minor: account.currentBalanceMinor, currencyCode: account.currencyCode, isHidden: hidden)) · 已保留 \(InsightsFormat.amount(minor: account.earmarkedMinor, currencyCode: account.currencyCode, isHidden: hidden)) · 可分配额度 \(InsightsFormat.amount(minor: account.allocatableMinor, currencyCode: account.currencyCode, isHidden: hidden))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .accessibilityIdentifier("savingsDetail.eligible")
    }

    // MARK: - 分配记录

    private func historyCard(_ view: SavingsGoalView) -> some View {
        let hidden = services.isAmountHidden
        return InsightsCard("分配与释放记录", systemImage: "clock.arrow.circlepath", footnote: "记录不可编辑或删除；正数为分配（增加净已分配），负数为释放（减少净已分配）。如需撤销分配，请使用“释放资金”生成负额记录，不会改动账户真实余额或收支。") {
            VStack(alignment: .leading, spacing: 8) {
                if allocations.isEmpty {
                    Text("尚无分配记录。首次分配后会在此显示时间、账户、正负金额与备注。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("共 \(allocations.count) 条记录\(allocations.count > 20 && !showAllHistory ? "，当前显示最近 20 条" : "")")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    ForEach(Array(visibleAllocations.enumerated()), id: \.element.id) { index, allocation in
                        if index > 0 { Divider() }
                        allocationRow(allocation, goalCurrency: view.goal.currencyCode, hidden: hidden)
                    }
                    if allocations.count > 20 {
                        Button {
                            showAllHistory.toggle()
                        } label: {
                            Label(showAllHistory ? "仅显示最近 20 条" : "显示全部 \(allocations.count) 条记录", systemImage: showAllHistory ? "chevron.up" : "chevron.down")
                                .font(.subheadline)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("savingsDetail.toggleHistory")
                    }
                }
            }
        }
        .accessibilityIdentifier("savings.history")
    }

    private func allocationRow(_ allocation: SavingsAllocation, goalCurrency: String, hidden: Bool) -> some View {
        let isAllocation = allocation.signedAmountMinor >= 0
        let accountName = SavingsDisplay.accountName(allocation.accountID, accounts: store.accounts)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: isAllocation ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                .font(.subheadline)
                .foregroundStyle(isAllocation ? Color.accentColor : Color.orange)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    InsightsBadge(text: isAllocation ? "分配" : "释放", tint: isAllocation ? .accentColor : .orange)
                    Text(accountName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    InsightsAmountText(
                        minor: allocation.signedAmountMinor,
                        currencyCode: goalCurrency,
                        signed: true,
                        font: .subheadline.weight(.semibold),
                        color: isAllocation ? .primary : .orange
                    )
                }
                Text(InsightsFormat.timestamp(allocation.occurredAt, calendar: store.calendar))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let note = allocation.note, !note.isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(isAllocation ? "分配" : "释放") \(InsightsFormat.amountAccessibilityLabel(minor: allocation.signedAmountMinor, currencyCode: goalCurrency, isHidden: hidden, signed: true))，账户 \(accountName)，时间 \(InsightsFormat.timestamp(allocation.occurredAt, calendar: store.calendar))\(allocation.note.map { "，备注 \($0)" } ?? "")")
    }

    // MARK: - 删除

    private func deleteCard(_ view: SavingsGoalView) -> some View {
        InsightsCard("删除目标", systemImage: "trash") {
            VStack(alignment: .leading, spacing: 10) {
                if hasAllocationRecords {
                    Text(positiveEarmarks.isEmpty
                         ? "该目标已有分配历史记录（即使当前净 earmark 已为 0），系统仍禁止物理删除；历史记录会保留。请使用“完成 / 归档 / 取消”结束目标。"
                         : "该目标已有分配记录，不能直接删除。请先释放全部分配，或完成/归档/取消并选择“释放分配”；保留历史 earmark 后也不可物理删除。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("删除目标（已有分配记录，不可用）", systemImage: "trash")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                        .accessibilityIdentifier("savings.deleteUnavailable")
                } else {
                    Text("该目标没有任何分配记录，可安全删除；删除不会改变账户真实余额或收支，删除后不可恢复。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("删除目标", systemImage: "trash")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy)
                    .accessibilityIdentifier("savings.delete")
                }
            }
        }
        .accessibilityIdentifier("savingsDetail.delete")
    }

    // MARK: - 载入与操作

    @MainActor
    private func reload() async {
        now = store.now()
        loadError = nil
        if goalView == nil { isLoading = true }
        do {
            let view = try store.savingsGoalView(id: goalID)
            goalView = view
            allocations = store.projection.savingsAllocations
                .filter { $0.goalID == goalID }
                .sorted { lhs, rhs in
                    if lhs.occurredAt != rhs.occurredAt { return lhs.occurredAt > rhs.occurredAt }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
            if let view, view.goal.status == .active {
                eligibleAccounts = try store.eligibleSavingsAccounts(forGoalID: goalID)
            } else {
                eligibleAccounts = []
            }
            isLoading = false
        } catch {
            isLoading = false
            loadError = error.localizedDescription
        }
    }

    @MainActor
    private func deleteGoal() async {
        guard !isBusy else { return }
        isBusy = true
        actionError = nil
        defer { isBusy = false }
        do {
            try await store.deleteSavingsGoal(id: goalID)
            dismiss()
        } catch {
            actionError = error.localizedDescription
        }
    }
}
