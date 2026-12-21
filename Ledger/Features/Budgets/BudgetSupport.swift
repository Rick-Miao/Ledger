import SwiftUI
import Foundation
import LedgerCore

// MARK: - 预算钻取

/// 预算口径相关的账单钻取过滤器：日期范围 + 币种 + 分类范围。
/// 包含可能产生支出分配的转账（手续费）、退款与本人分账份额；收入/校准/结算不会被预算使用。
enum BudgetDrilldown {
    static let budgetKinds: Set<TransactionKind> = [.expense, .refund, .sharedExpense, .transfer]

    static func filter(plan: BudgetPlan, period: BudgetPeriod) -> TransactionFilter {
        TransactionFilter(
            kinds: budgetKinds,
            currencyCode: plan.currencyCode,
            categoryIDs: plan.categoryID.map { Set([$0]) },
            occurredAt: DateRange(start: period.startAt, end: period.endAt)
        )
    }
}

// MARK: - 预算范围 / 类型

enum BudgetScope {
    static func categoryName(for plan: BudgetPlan, categories: [LedgerCore.Category]) -> String? {
        guard let categoryID = plan.categoryID else { return nil }
        return categories.first(where: { $0.id == categoryID })?.name
    }

    static func scopeText(for plan: BudgetPlan, categories: [LedgerCore.Category]) -> String {
        if let name = categoryName(for: plan, categories: categories) {
            return "分类预算 · \(name)"
        }
        return "总预算"
    }
}

/// 编辑器里的预算类型（三项）。映射到 `BudgetPlan.periodKind` + `categoryID`。
enum BudgetDraftKind: String, CaseIterable, Identifiable {
    case monthlyTotal
    case monthlyCategory
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .monthlyTotal: return "月度总预算"
        case .monthlyCategory: return "月度分类预算"
        case .custom: return "自定义周期"
        }
    }
}

// MARK: - 预算周期指标（列表与详情共用）

/// 展示一个物化周期的执行指标：已使用 / 结转滚入 / 可用 / 剩余 / 超额 / 阈值 / 进度。
/// 所有金额来自 `BudgetPeriodView`（引擎用 Int64 计算）；进度条只做视觉裁剪并明确标注“负净支出”“超额”。
struct BudgetPeriodMetricsView: View {
    @Environment(AppServices.self) private var services

    let view: BudgetPeriodView
    var showBaseBreakdown: Bool = true

    var body: some View {
        let hidden = services.isAmountHidden
        let currency = view.plan.currencyCode
        let clamped = NSDecimalNumber(decimal: view.clampedProgressRatio).doubleValue
        let tint: Color = view.isOverspent ? .red : (view.isNegativeUsage ? .orange : .accentColor)

        VStack(alignment: .leading, spacing: 8) {
            InsightsProgressBar(
                clampedRatio: clamped,
                tint: tint,
                accessibilityLabel: "\(view.plan.name) 预算进度"
            )

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("已使用")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                InsightsAmountText(
                    minor: view.usageMinor,
                    currencyCode: currency,
                    signed: true,
                    font: .subheadline.weight(.semibold),
                    color: view.isNegativeUsage ? .orange : (view.isOverspent ? .red : .primary)
                )
                Spacer(minLength: 4)
                if view.isOverspent {
                    InsightsBadge(text: "超额", systemImage: "exclamationmark.triangle.fill", tint: .red)
                } else if view.isNegativeUsage {
                    InsightsBadge(text: "负净支出", systemImage: "arrow.uturn.backward.circle.fill", tint: .orange)
                }
                if view.isOverspent {
                    HStack(spacing: 4) {
                        Text("超额")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: view.overageMinor, currencyCode: currency, font: .footnote.weight(.semibold), color: .red)
                    }
                } else {
                    HStack(spacing: 4) {
                        Text("剩余")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        InsightsAmountText(minor: view.remainingMinor, currencyCode: currency, font: .subheadline.weight(.semibold), color: view.isNegativeUsage ? .orange : .primary)
                    }
                }
            }

            if showBaseBreakdown {
                HStack(spacing: 10) {
                    breakdownCell(title: "本期基础", minor: view.period.baseMinorSnapshot, currencyCode: currency)
                    breakdownCell(title: "可用额度", minor: view.availableMinor, currencyCode: currency)
                    breakdownCell(title: "结转滚入", minor: view.rolloverInMinor, currencyCode: currency)
                }
            }

            if view.isNegativeUsage {
                Text("负净支出：本期退款/冲回大于支出。金额如实展示；进度条视觉裁剪为 0，不表示“没花钱”，也不会产生负结转。")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if view.isOverspent {
                Text("已超额：已使用超过可用额度 \(InsightsFormat.amount(minor: view.overageMinor, currencyCode: currency, isHidden: hidden))。进度条已裁剪至 100%，超额金额如实展示。")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !view.reachedThresholds.isEmpty {
                HStack(spacing: 6) {
                    Text("已触达阈值")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(view.reachedThresholds, id: \.self) { bps in
                        if hidden {
                            InsightsBadge(text: "•••", tint: .orange)
                        } else {
                            InsightsBadge(text: InsightsFormat.basisPointsText(bps, isHidden: false), tint: .orange)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(hidden ? "已触达阈值，具体比例已隐藏" : "已触达阈值 \(view.reachedThresholds.map { InsightsFormat.basisPointsText($0, isHidden: false) }.joined(separator: "、"))")
            }

            if view.plan.rolloverEnabled {
                HStack(spacing: 4) {
                    Text("本期可结转至下一相邻周期")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    InsightsAmountText(minor: view.rolloverOutMinor, currencyCode: currency, font: .caption.weight(.semibold), color: .secondary)
                    Text("（按规则公式；是否承接由下一周期决定）")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
        }
    }

    private func breakdownCell(title: String, minor: Int64, currencyCode: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            InsightsAmountText(minor: minor, currencyCode: currencyCode, font: .footnote.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 阈值列表展示

struct BudgetThresholdBadges: View {
    @Environment(AppServices.self) private var services
    let basisPoints: [Int]

    var body: some View {
        let hidden = services.isAmountHidden
        let normalized = basisPoints.isEmpty ? [10000] : basisPoints.sorted()
        HStack(spacing: 6) {
            Image(systemName: "bell.badge")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("提醒阈值")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(normalized, id: \.self) { bps in
                if hidden {
                    InsightsBadge(text: "•••", tint: .secondary)
                } else {
                    InsightsBadge(text: InsightsFormat.basisPointsText(bps, isHidden: false), tint: .secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(hidden ? "提醒阈值已隐藏" : "提醒阈值 \(normalized.map { InsightsFormat.basisPointsText($0, isHidden: false) }.joined(separator: "、"))")
    }
}

// MARK: - 调整某期基准（sheet）

/// 显式“调整本期基准”：只改该期基础金额快照，不改计划未来规则；该期与后续结转链按新事实重算。
/// 错误保留输入，不关闭表单。
struct BudgetBaseAdjustSheet: View {
    @Environment(LedgerStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let view: BudgetPeriodView
    let onAdjusted: () -> Void

    @State private var amountText: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(view: BudgetPeriodView, onAdjusted: @escaping () -> Void) {
        self.view = view
        self.onAdjusted = onAdjusted
        _amountText = State(initialValue: CurrencyCatalog.decimalString(minor: view.period.baseMinorSnapshot, currencyCode: view.plan.currencyCode))
    }

    private var periodRangeText: String {
        InsightsFormat.dateRange(DateRange(start: view.period.startAt, end: view.period.endAt), calendar: store.calendar)
    }

    private var isCurrentPeriod: Bool {
        let now = store.now()
        return view.period.startAt <= now && now < view.period.endAt
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("预算")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(view.plan.name)
                            .fontWeight(.semibold)
                    }
                    HStack {
                        Text("周期")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(periodRangeText)
                    }
                    HStack {
                        Text("当前基准快照")
                            .foregroundStyle(.secondary)
                        Spacer()
                        InsightsAmountText(minor: view.period.baseMinorSnapshot, currencyCode: view.plan.currencyCode, font: .body.weight(.semibold))
                    }
                    HStack {
                        Text("币种")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(view.plan.currencyCode)
                    }
                } header: {
                    Text(isCurrentPeriod ? "调整本期基准" : "调整该期基准")
                } footer: {
                    Text("仅修改该期的基础金额快照，不修改预算计划的未来规则；该期与后续结转链会按新事实重新计算。已有其它周期快照保持不变。")
                }

                Section {
                    HStack {
                        TextField("新的基准金额", text: $amountText)
                            .keyboardType(.decimalPad)
                            .textFieldStyle(.plain)
                            .accessibilityIdentifier("budgets.adjustBase.amount")
                        Text(view.plan.currencyCode)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    if let errorMessage {
                        InsightsBanner(style: .error, message: errorMessage, identifier: "budgets.adjustBase.error")
                    }
                } header: {
                    Text("新的基础金额（\(view.plan.currencyCode)，必须大于 0）")
                } footer: {
                    Text("金额按最小货币单位精确解析，拒绝非法格式、超过币种精度或非正数；解析失败不会清空输入。")
                }
            }
            .navigationTitle("调整基准")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSaving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityIdentifier("budgets.adjustBase.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("保存")
                        }
                    }
                    .disabled(isSaving)
                    .accessibilityIdentifier("budgets.adjustBaseSave")
                }
            }
        }
    }

    @MainActor
    private func save() async {
        guard !isSaving else { return }
        errorMessage = nil
        let parsed: Int64
        do {
            parsed = try MoneyParser.parse(amountText, currencyCode: view.plan.currencyCode, allowNegative: false, allowZero: false)
        } catch {
            errorMessage = "金额无效：\(error.localizedDescription)"
            return
        }
        guard parsed > 0 else {
            errorMessage = "新的基准金额必须大于 0。"
            return
        }
        isSaving = true
        do {
            _ = try await store.adjustBudgetPeriodBase(periodID: view.period.id, newBaseMinor: parsed)
            isSaving = false
            onAdjusted()
            dismiss()
        } catch {
            isSaving = false
            errorMessage = "保存失败：\(error.localizedDescription)。输入已保留，可修正后重试。"
        }
    }
}
