import SwiftUI
import LedgerCore

// MARK: - Transaction row

struct DashboardTransactionRow: View {
    let transaction: TransactionAggregate
    let store: LedgerStore

    var body: some View {
        let tint = LedgerTransactionStyle.tint(for: transaction.kind)
        let amount = LedgerTransactionStyle.displayAmount(for: transaction)
        let title = LedgerTransactionStyle.title(for: transaction)
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: LedgerTransactionStyle.icon(for: transaction.kind))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(tint.opacity(0.14), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(LedgerTransactionStyle.subtitle(for: transaction, store: store))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 8)

            AmountText(
                minor: amount.minor,
                currencyCode: amount.currencyCode,
                showSign: amount.showSign,
                font: .subheadline,
                weight: .semibold,
                accessibilityPrefix: title
            )
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}

// MARK: - Budget row

struct DashboardBudgetRow: View {
    let view: BudgetPeriodView

    @Environment(AppServices.self) private var services

    var body: some View {
        let code = view.plan.currencyCode
        let progress = NSDecimalNumber(decimal: view.clampedProgressRatio).doubleValue
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(view.plan.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                LedgerBadge(code)
                Spacer(minLength: 6)
                if view.isOverspent {
                    LedgerBadge("已超额", tint: .red)
                } else if view.isNegativeUsage {
                    LedgerBadge("负净支出", tint: .blue)
                } else if let percent = percentText(for: view) {
                    Text(percent)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            LedgerProgressBar(
                fraction: progress,
                tint: view.isOverspent ? .red : .accentColor,
                overage: view.isOverspent
            )

            budgetLine("已用", minor: view.usageMinor, currencyCode: code, showSign: true)
            budgetLine("可用", minor: view.availableMinor, currencyCode: code)
            if view.isOverspent {
                budgetLine("超额", minor: view.overageMinor, currencyCode: code, tint: .red)
            } else {
                budgetLine("剩余", minor: view.remainingMinor, currencyCode: code)
            }
            if view.rolloverInMinor > 0 {
                HStack(spacing: 4) {
                    Text("含上期结转")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    AmountText(
                        minor: view.rolloverInMinor,
                        currencyCode: code,
                        font: .caption2,
                        weight: .semibold,
                        accessibilityPrefix: "上期结转"
                    )
                    Spacer(minLength: 0)
                }
            }
            if view.isNegativeUsage {
                Text("本期净支出为负（退款/冲回大于支出），已如实显示。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .contentShape(Rectangle())
    }

    private func percentText(for view: BudgetPeriodView) -> String? {
        guard !services.isAmountHidden else { return nil }
        var value = view.clampedProgressRatio * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .plain)
        return NSDecimalNumber(decimal: rounded).stringValue + "%"
    }

    private func budgetLine(
        _ title: String,
        minor: Int64,
        currencyCode: String,
        showSign: Bool = false,
        tint: Color? = nil
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            AmountText(
                minor: minor,
                currencyCode: currencyCode,
                showSign: showSign,
                font: .caption,
                weight: .semibold,
                accessibilityPrefix: title
            )
            .foregroundStyle(tint ?? Color.primary)
        }
    }
}

// MARK: - Savings goal row

struct DashboardSavingsRow: View {
    let view: SavingsGoalView

    var body: some View {
        let goal = view.goal
        let code = goal.currencyCode
        let progress = NSDecimalNumber(decimal: view.clampedProgressRatio).doubleValue
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: goal.icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(ledgerHex: goal.colorHex))
                    .frame(width: 28, height: 28)
                    .background(Color(ledgerHex: goal.colorHex).opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                Text(goal.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if view.isReached {
                    LedgerBadge("已达成", tint: .green)
                }
                if view.hasFundingShortfall {
                    LedgerBadge("资金不足", tint: .orange)
                }
            }
            LedgerProgressBar(fraction: progress, tint: Color(ledgerHex: goal.colorHex))
            HStack(spacing: 5) {
                Text("已存")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                AmountText(
                    minor: view.netAllocatedMinor,
                    currencyCode: code,
                    font: .caption,
                    weight: .semibold,
                    accessibilityPrefix: "已存"
                )
                Text("/")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                AmountText(
                    minor: view.targetMinor,
                    currencyCode: code,
                    font: .caption,
                    accessibilityPrefix: "目标"
                )
                Spacer(minLength: 0)
            }
            if view.hasFundingShortfall {
                Text("关联账户当前可用余额不足，历史分配不会被自动修改；请在储蓄目标中处理。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Template chip

struct DashboardTemplateButton: View {
    let template: TransactionTemplate
    let store: LedgerStore
    let action: () -> Void

    var body: some View {
        let draft = template.defaultDraft
        let tint = LedgerTransactionStyle.tint(for: draft.kind)
        let amountCode = store.accounts.first { $0.id == draft.accountID }?.currencyCode
            ?? store.settings.defaultCurrencyCode
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: LedgerTransactionStyle.icon(for: draft.kind))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(template.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(draft.kind.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let amountMinor = draft.amountMinor {
                            Text("·")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            AmountText(
                                minor: amountMinor,
                                currencyCode: amountCode,
                                font: .caption2,
                                weight: .semibold,
                                accessibilityPrefix: "模板金额"
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("使用模板 \(template.name)，仅预填草稿，保存前可修改")
        .accessibilityIdentifier("dashboard.template.\(template.id.uuidString)")
    }
}

// MARK: - Small metric tile

struct DashboardFlowMetric: View {
    let title: String
    let systemImage: String
    let tint: Color
    let minor: Int64
    let currencyCode: String
    let showSign: Bool
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .labelStyle(.titleAndIcon)
            AmountText(
                minor: minor,
                currencyCode: currencyCode,
                showSign: showSign,
                font: .title3,
                weight: .semibold,
                accessibilityPrefix: title
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}
