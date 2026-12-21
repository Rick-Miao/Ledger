import SwiftUI
import LedgerCore

struct RecurringEditorTarget: Identifiable {
    let id = UUID()
    let ruleID: UUID?
}

enum RecurringDialog: Identifiable {
    case skipNext(RecurringRule)
    case delete(RecurringRule)
    case confirmPending(OccurrenceView)

    var id: String {
        switch self {
        case .skipNext(let rule): return "skip-\(rule.id.uuidString)"
        case .delete(let rule): return "delete-\(rule.id.uuidString)"
        case .confirmPending(let view): return "confirm-\(view.occurrenceKey)"
        }
    }
}

/// 周期规则管理：启用开关、下次日期、待确认、错误提示与修复重试、补算、跳过下一次、历史入口、删除保留历史。
/// 无自身 NavigationStack（从 BillsView push）。
struct RecurringRulesView: View {
    @Environment(LedgerStore.self) private var store
    @Environment(AppServices.self) private var services

    @State private var editorTarget: RecurringEditorTarget?
    @State private var pendingRunSummaries: [RecurringRunSummary]?
    @State private var lastRunSummaries: [RecurringRunSummary] = []
    @State private var showRunSummary = false
    @State private var dialog: RecurringDialog?
    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var workingRuleID: UUID?
    @State private var workingOccurrenceKey: String?
    @State private var isProcessingAll = false
    @State private var didAppear = false

    private var rules: [RecurringRule] {
        store.projection.recurringRules.sorted { lhs, rhs in
            if lhs.isEnabled != rhs.isEnabled { return lhs.isEnabled && !rhs.isEnabled }
            return lhs.name.localizedCompare(rhs.name) == .orderedAscending
        }
    }

    private var pendingOccurrences: [OccurrenceView] {
        store.pendingRecurringOccurrences.sorted { $0.scheduledAt < $1.scheduledAt }
    }

    private var deletedRuleHistory: [(ruleID: UUID, ruleName: String, eventCount: Int, lastScheduled: Date)] {
        let existingIDs = Set(store.projection.recurringRules.map(\.id))
        var map: [UUID: (name: String, count: Int, last: Date)] = [:]
        for event in store.projection.occurrenceEvents where !existingIDs.contains(event.ruleID) {
            var entry = map[event.ruleID] ?? (event.ruleName, 0, event.scheduledAt)
            entry.count += 1
            if event.scheduledAt > entry.last { entry.last = event.scheduledAt }
            map[event.ruleID] = entry
        }
        return map.map { (ruleID: $0.key, ruleName: $0.value.name, eventCount: $0.value.count, lastScheduled: $0.value.last) }
            .sorted { $0.lastScheduled > $1.lastScheduled }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let noticeMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityHidden(true)
                        Text(noticeMessage)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button {
                            self.noticeMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭提示")
                    }
                    .padding(12)
                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityIdentifier("recurring.notice")
                }

                if store.isLoading && !store.isReady {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载周期规则…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 40)
                } else if let loadError = store.loadError, !store.isReady {
                    TxErrorBanner(message: "加载账本失败：\(loadError)", retryTitle: "重试") {
                        Task { await store.refresh() }
                    }
                } else {
                    overviewBanner
                    if isProcessingAll {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在补算到期实例…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityIdentifier("recurring.processingAll")
                    }
                    if pendingOccurrences.isEmpty && rules.isEmpty && deletedRuleHistory.isEmpty {
                        TxEmptyStateView(
                            systemImage: "repeat.circle",
                            title: "还没有周期规则",
                            message: "房租、工资、订阅等可以设为每日/每周/每月/每年或自定义间隔的周期规则；到期后可自动生成或先提醒确认。",
                            actionTitle: "新建周期规则",
                            action: { editorTarget = RecurringEditorTarget(ruleID: nil) }
                        )
                        .accessibilityIdentifier("recurring.empty")
                    } else {
                        if !pendingOccurrences.isEmpty {
                            pendingSection
                        }
                        if !rules.isEmpty {
                            rulesSection
                        }
                        if !deletedRuleHistory.isEmpty {
                            deletedHistorySection
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("周期规则")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    processAll()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isProcessingAll || store.isLoading)
                .accessibilityLabel("立即补算全部到期实例")
                .accessibilityIdentifier("recurring.processAll")

                Button {
                    editorTarget = RecurringEditorTarget(ruleID: nil)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新建周期规则")
                .accessibilityIdentifier("recurring.add")
            }
        }
        .sheet(item: $editorTarget, onDismiss: {
            if let summaries = pendingRunSummaries {
                lastRunSummaries = summaries
                pendingRunSummaries = nil
                showRunSummary = true
            }
        }) { target in
            RecurringRuleEditorSheet(ruleID: target.ruleID) { summaries in
                pendingRunSummaries = summaries
            }
        }
        .sheet(isPresented: $showRunSummary) {
            RecurringRunSummaryView(summaries: lastRunSummaries)
        }
        .confirmationDialog(
            dialogTitle,
            isPresented: Binding(
                get: { dialog != nil },
                set: { if !$0 { dialog = nil } }
            ),
            titleVisibility: .visible
        ) {
            dialogActions
        } message: {
            Text(dialogMessage)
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
        .task {
            guard !didAppear else { return }
            didAppear = true
        }
    }

    // MARK: - Overview

    private var overviewBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "repeat")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("到期补算 · 固定时区 · 幂等防重")
                        .font(.footnote.weight(.semibold))
                    Text("周期实例只在计划时间到期后补算：自动模式直接生成交易并记录结果事件，仅提醒模式先产生待确认实例。同一 occurrence key 跨设备只入账一次；修改规则只影响未来新实例；停用/删除规则保留历史。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !store.lastRecurringRuns.isEmpty {
                Button {
                    lastRunSummaries = store.lastRecurringRuns
                    showRunSummary = true
                } label: {
                    Label("查看上次补算结果（\(store.lastRecurringRuns.count) 条规则）", systemImage: "list.bullet.clipboard")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("recurring.viewLastRun")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Pending

    private var pendingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("待确认实例（\(pendingOccurrences.count)）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            ForEach(pendingOccurrences) { occurrence in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "bell.badge.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(occurrence.ruleName)
                                .font(.subheadline.weight(.semibold))
                            Text("计划时间 \(TxFormat.dateTime(occurrence.scheduledAt, calendar: store.calendar))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let message = occurrence.message, !message.isEmpty {
                                Text(message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 6)
                    }
                    Text("仅提醒模式：确认后才会按当时快照生成交易；跳过会持久化该实例的 skip 状态，后续补算不再生成。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button {
                            dialog = .confirmPending(occurrence)
                        } label: {
                            Label("确认入账", systemImage: "checkmark.circle.fill")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(workingOccurrenceKey == occurrence.occurrenceKey)
                        .accessibilityIdentifier("recurring.pending.confirm.\(occurrence.occurrenceKey)")

                        Button(role: .destructive) {
                            skipPending(occurrence)
                        } label: {
                            Label("跳过", systemImage: "forward.end.fill")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(workingOccurrenceKey == occurrence.occurrenceKey)
                        .accessibilityIdentifier("recurring.pending.skip.\(occurrence.occurrenceKey)")
                        Spacer(minLength: 0)
                    }
                }
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
                )
            }
        }
    }

    // MARK: - Rules

    private var rulesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("周期规则（\(rules.count)）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            ForEach(rules) { rule in
                ruleCard(rule)
            }
        }
    }

    private func ruleCard(_ rule: RecurringRule) -> some View {
        let views = store.occurrenceViews(ruleID: rule.id)
        let pending = views.filter { $0.status == .pending }
        let errors = views.filter { $0.status == .error }
        let generated = views.filter { $0.status == .autoGenerated || $0.status == .confirmed }
        let next: RecurringOccurrence? = (try? store.nextRecurringOccurrence(ruleID: rule.id)) ?? nil
        let issues = recurringIssues(rule)
        let hidden = services.isAmountHidden
        let isWorking = workingRuleID == rule.id
        let events = store.projection.occurrenceEvents.filter { $0.ruleID == rule.id }
        let plan: RecurringRunPlan? = rule.isEnabled ? (try? RecurringEngine.plan(for: rule, events: events, through: store.now())) : nil
        let dueActionCount = plan?.actions.count ?? 0
        let remainingDue = plan?.remainingCount ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(TxPresentation.kindTint(rule.templateSnapshot.kind).opacity(0.16))
                        .frame(width: 38, height: 38)
                    Image(systemName: "repeat")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(TxPresentation.kindTint(rule.templateSnapshot.kind))
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(rule.name)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text(rule.templateSnapshot.kind.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                        Text(rule.mode.title)
                            .font(.caption2)
                            .foregroundStyle(rule.mode == .remind ? Color.orange : Color.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                    Text(ruleSummary(rule, hidden: hidden))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(nextLine(rule, next: next))
                        .font(.caption)
                        .foregroundStyle(next == nil ? .secondary : .primary)
                        .accessibilityIdentifier("recurring.next.\(rule.id.uuidString)")
                }
                Spacer(minLength: 6)
                Toggle("启用", isOn: Binding(
                    get: { rule.isEnabled },
                    set: { newValue in setEnabled(rule, enabled: newValue) }
                ))
                .labelsHidden()
                .disabled(isWorking)
                .accessibilityLabel(rule.isEnabled ? "停用规则“\(rule.name)”" : "启用规则“\(rule.name)”")
                .accessibilityIdentifier("recurring.toggle.\(rule.id.uuidString)")
            }

            if !issues.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("规则引用或参数需修复")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text(issues.prefix(3).joined(separator: "；"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Button("修复") {
                        editorTarget = RecurringEditorTarget(ruleID: rule.id)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("recurring.fix.\(rule.id.uuidString)")
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 6) {
                statusPill("待确认 \(pending.count)", tint: pending.isEmpty ? .secondary : .orange, identifier: "pending")
                statusPill("失败 \(errors.count)", tint: errors.isEmpty ? .secondary : .red, identifier: "errors")
                statusPill("已生成 \(generated.count)", tint: .secondary, identifier: "generated")
                if dueActionCount > 0 {
                    statusPill("待补算 \(dueActionCount)", tint: .orange, identifier: "due")
                }
                Spacer(minLength: 0)
            }
            .accessibilityIdentifier("recurring.statusRow.\(rule.id.uuidString)")

            if dueActionCount > 0, let plan, let from = plan.processedFrom ?? plan.dueFrom, let through = plan.processedThrough ?? plan.dueThrough {
                VStack(alignment: .leading, spacing: 2) {
                    Text("待补算范围：\(TxFormat.dateTime(from, timeZoneID: rule.timeZoneID)) 至 \(TxFormat.dateTime(through, timeZoneID: rule.timeZoneID))")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("本次最多处理 \(RecurringEngine.defaultMaxPerRun) 条到期实例\(remainingDue > 0 ? "，上限外剩余 \(remainingDue) 条（可稍后再次补算）" : "")。点“立即补算”或右上角补算全部查看本次范围/创建/待确认/跳过/错误/剩余。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("recurring.dueRange.\(rule.id.uuidString)")
            }

            if let latest = errors.last, let message = latest.message, !message.isEmpty {
                Text("最近失败：\(message)")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("recurring.error.\(rule.id.uuidString)")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button {
                        editorTarget = RecurringEditorTarget(ruleID: rule.id)
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("recurring.edit.\(rule.id.uuidString)")

                    NavigationLink {
                        RecurringOccurrencesView(ruleID: rule.id, title: rule.name)
                    } label: {
                        Label("待处理 / 历史", systemImage: "list.bullet.rectangle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("recurring.history.\(rule.id.uuidString)")

                    Button {
                        processRule(rule)
                    } label: {
                        Label("立即补算", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isWorking || isProcessingAll)
                    .accessibilityIdentifier("recurring.process.\(rule.id.uuidString)")

                    Button {
                        dialog = .skipNext(rule)
                    } label: {
                        Label("跳过下一次", systemImage: "forward.end")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(next == nil || isWorking)
                    .accessibilityIdentifier("recurring.skipNext.\(rule.id.uuidString)")

                    if !errors.isEmpty {
                        Button {
                            retryFailed(rule)
                        } label: {
                            Label("重试失败实例", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isWorking || isProcessingAll)
                        .accessibilityIdentifier("recurring.retry.\(rule.id.uuidString)")
                    }

                    Button(role: .destructive) {
                        dialog = .delete(rule)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.red)
                    .disabled(isWorking)
                    .accessibilityIdentifier("recurring.delete.\(rule.id.uuidString)")
                }
                .padding(.vertical, 2)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .opacity(rule.isEnabled ? 1 : 0.78)
    }

    private func statusPill(_ text: String, tint: Color, identifier: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.12), in: Capsule())
            .accessibilityIdentifier("recurring.status.\(identifier)")
    }

    // MARK: - Deleted history

    private var deletedHistorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已删除规则的历史（保留）")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            ForEach(deletedRuleHistory, id: \.ruleID) { item in
                NavigationLink {
                    RecurringOccurrencesView(ruleID: item.ruleID, title: item.ruleName)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.ruleName)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("规则已删除 · 保留 \(item.eventCount) 条事件记录 · 最近计划 \(TxFormat.dateTime(item.lastScheduled, calendar: store.calendar))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("recurring.deletedHistory.\(item.ruleID.uuidString)")
            }
        }
    }

    // MARK: - Descriptions

    private func recurringIssues(_ rule: RecurringRule) -> [String] {
        var issues: [String] = RecurringEngine.validationIssues(for: rule).map { $0.localizedDescription }
        issues.append(contentsOf: TxReferenceDiagnostics.draftIssues(rule.templateSnapshot, store: store, allowEmptyAmount: false))
        return issues
    }

    private func currency(for rule: RecurringRule) -> String {
        rule.templateSnapshot.accountID.flatMap { store.projection.accountsByID[$0]?.currencyCode } ?? store.settings.defaultCurrencyCode
    }

    private func ruleSummary(_ rule: RecurringRule, hidden: Bool) -> String {
        let draft = rule.templateSnapshot
        let code = currency(for: rule)
        var parts: [String] = []
        if let amount = draft.amountMinor {
            if draft.kind == .transfer, let targetAmount = draft.targetAmountMinor, let target = draft.targetAccountID.flatMap({ store.projection.accountsByID[$0] }), target.currencyCode != code {
                parts.append("转出 \(TxFormat.money(amount, code, hidden: hidden)) → \(TxFormat.money(targetAmount, target.currencyCode, hidden: hidden))")
            } else {
                parts.append(TxFormat.money(amount, code, hidden: hidden))
            }
        }
        switch draft.kind {
        case .expense, .income:
            if let account = draft.accountID.flatMap({ store.projection.accountsByID[$0]?.name }) { parts.append(account) }
            let names = draft.allocations.compactMap { item in item.categoryID.flatMap { store.projection.categoriesByID[$0]?.name } }
            if !names.isEmpty { parts.append(names.joined(separator: "、")) }
        case .transfer:
            let source = draft.accountID.flatMap { store.projection.accountsByID[$0]?.name } ?? "转出账户"
            let target = draft.targetAccountID.flatMap { store.projection.accountsByID[$0]?.name } ?? "转入账户"
            parts.append("\(source) → \(target)")
            if draft.fee != nil { parts.append("含手续费") }
        default:
            break
        }
        parts.append("每 \(rule.interval) \(rule.frequency.title)")
        return parts.joined(separator: " · ")
    }

    private func nextLine(_ rule: RecurringRule, next: RecurringOccurrence?) -> String {
        if !rule.isEnabled { return "已停用；启用并补算后才会生成到期实例" }
        if let next {
            return "下次：\(TxFormat.dateTime(next.scheduledAt, timeZoneID: rule.timeZoneID))（\(rule.timeZoneID)）"
        }
        return "已无未来实例（可能已过结束日期）"
    }

    // MARK: - Dialog

    private var dialogTitle: String {
        switch dialog {
        case .skipNext(let rule): return "跳过“\(rule.name)”的下一次实例？"
        case .delete(let rule): return "删除周期规则“\(rule.name)”？"
        case .confirmPending(let view): return "确认生成“\(view.ruleName)”的待处理实例？"
        case .none: return ""
        }
    }

    private var dialogMessage: String {
        switch dialog {
        case .skipNext:
            return "将持久化下一次未生成/未确认实例的 skip 状态，跨设备补算都不会再生成它；之后的实例不受影响。"
        case .delete:
            return "只删除规则定义：已生成交易、待确认实例、跳过/错误等历史事件全部保留，后续不再补算新实例。"
        case .confirmPending(let view):
            return "将按待确认时的模板快照入账计划时间 \(TxFormat.dateTime(view.scheduledAt, calendar: store.calendar)) 的交易，并通过统一校验；已跳过或已生成的实例不可再次确认。"
        case .none:
            return ""
        }
    }

    @ViewBuilder
    private var dialogActions: some View {
        switch dialog {
        case .skipNext(let rule):
            Button("跳过下一次", role: .destructive) {
                performSkipNext(rule)
            }
            .accessibilityIdentifier("recurring.confirmSkip")
            Button("取消", role: .cancel) { dialog = nil }
        case .delete(let rule):
            Button("删除规则", role: .destructive) {
                performDelete(rule)
            }
            .accessibilityIdentifier("recurring.confirmDelete")
            Button("取消", role: .cancel) { dialog = nil }
        case .confirmPending(let view):
            Button("确认入账") {
                confirmPending(view)
            }
            .accessibilityIdentifier("recurring.confirmPending")
            Button("取消", role: .cancel) { dialog = nil }
        case .none:
            Button("取消", role: .cancel) { dialog = nil }
        }
    }

    // MARK: - Actions

    private func processAll() {
        guard !isProcessingAll else { return }
        isProcessingAll = true
        noticeMessage = nil
        Task {
            do {
                let summaries = try await store.processRecurringDue()
                isProcessingAll = false
                lastRunSummaries = summaries
                showRunSummary = true
            } catch {
                isProcessingAll = false
                errorMessage = "补算失败：\(error.localizedDescription)"
            }
        }
    }

    private func processRule(_ rule: RecurringRule) {
        guard workingRuleID == nil, !isProcessingAll else { return }
        workingRuleID = rule.id
        noticeMessage = nil
        Task {
            do {
                let summaries = try await store.processRecurringDue(ruleID: rule.id)
                workingRuleID = nil
                lastRunSummaries = summaries
                showRunSummary = true
            } catch {
                workingRuleID = nil
                errorMessage = "补算失败：\(error.localizedDescription)"
            }
        }
    }

    private func retryFailed(_ rule: RecurringRule) {
        guard workingRuleID == nil, !isProcessingAll else { return }
        workingRuleID = rule.id
        noticeMessage = nil
        Task {
            do {
                let summaries = try await store.retryFailedRecurringOccurrences(ruleID: rule.id)
                workingRuleID = nil
                lastRunSummaries = summaries
                showRunSummary = true
            } catch {
                workingRuleID = nil
                errorMessage = "重试失败实例失败：\(error.localizedDescription)"
            }
        }
    }

    private func setEnabled(_ rule: RecurringRule, enabled: Bool) {
        guard workingRuleID == nil else { return }
        workingRuleID = rule.id
        Task {
            do {
                try await store.setRecurringRuleEnabled(id: rule.id, enabled: enabled)
                noticeMessage = enabled ? "已启用规则“\(rule.name)”；到期后会参与补算。" : "已停用规则“\(rule.name)”；停用期间不补算，历史保留。"
            } catch {
                errorMessage = error.localizedDescription
            }
            workingRuleID = nil
        }
    }

    private func performSkipNext(_ rule: RecurringRule) {
        dialog = nil
        guard workingRuleID == nil else { return }
        workingRuleID = rule.id
        noticeMessage = nil
        Task {
            do {
                let skipped = try await store.skipNextRecurringOccurrence(ruleID: rule.id)
                workingRuleID = nil
                noticeMessage = "已跳过下一次实例（\(TxFormat.dateTime(skipped.scheduledAt, timeZoneID: rule.timeZoneID))）；后续补算不会再次生成。"
            } catch {
                workingRuleID = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func performDelete(_ rule: RecurringRule) {
        dialog = nil
        guard workingRuleID == nil else { return }
        workingRuleID = rule.id
        noticeMessage = nil
        Task {
            do {
                try await store.deleteRecurringRule(id: rule.id)
                workingRuleID = nil
                noticeMessage = "已删除规则“\(rule.name)”；已生成交易与历史事件保留，后续不再补算。"
            } catch {
                workingRuleID = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func confirmPending(_ view: OccurrenceView) {
        dialog = nil
        guard workingOccurrenceKey == nil else { return }
        workingOccurrenceKey = view.occurrenceKey
        noticeMessage = nil
        Task {
            do {
                let created = try await store.confirmPendingOccurrence(occurrenceKey: view.occurrenceKey)
                workingOccurrenceKey = nil
                noticeMessage = "已确认入账：\(TxPresentation.title(created, store: store))（\(TxFormat.dateTime(created.occurredAt, calendar: store.calendar))）。"
            } catch {
                workingOccurrenceKey = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func skipPending(_ view: OccurrenceView) {
        guard workingOccurrenceKey == nil else { return }
        workingOccurrenceKey = view.occurrenceKey
        noticeMessage = nil
        Task {
            do {
                try await store.skipOccurrence(occurrenceKey: view.occurrenceKey)
                workingOccurrenceKey = nil
                noticeMessage = "已跳过“\(view.ruleName)”的计划实例（\(TxFormat.dateTime(view.scheduledAt, calendar: store.calendar))）；后续补算不会再次生成。"
            } catch {
                workingOccurrenceKey = nil
                errorMessage = error.localizedDescription
            }
        }
    }
}
