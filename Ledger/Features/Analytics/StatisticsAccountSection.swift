import SwiftUI
import Foundation
import LedgerCore

/// 账户统计：期初、流入、流出、净变动、期末、交易数；明细拆分为资金腿。
/// 明确标注转账 / 校准 / 分账往来，不把它们当作个人收入或支出。
struct StatisticsAccountSection: View {
    @Environment(AppServices.self) private var services
    @Environment(AppRouter.self) private var router

    let report: AccountStatisticsReport
    let range: DateRange
    let calendar: ReportingCalendar

    @State private var showInactive = false
    @State private var expandedIDs: Set<UUID> = []

    private var displayedAccounts: [AccountStatistic] {
        showInactive ? report.accounts : report.accountsWithActivity
    }

    var body: some View {
        let hidden = services.isAmountHidden
        InsightsCard("账户统计", systemImage: "building.columns", footnote: "账户流入/流出是资金腿：包含转账两端、余额校准、分账内部往来与新开户期初余额生效，也包含收入/支出；它们不等于个人收支。恒等式：期初 + 流入 − 流出 = 期末；期内净变动 = 期末 − 期初。") {
            VStack(alignment: .leading, spacing: 12) {
                totals(hidden: hidden)

                if report.accounts.isEmpty {
                    InsightsEmptyState(
                        systemImage: "building.columns",
                        title: "该币种暂无账户",
                        message: "\(report.currencyCode) 没有可用于账户统计的账户。请先创建账户或切换币种；不同币种不会合计。"
                    )
                } else if displayedAccounts.isEmpty {
                    InsightsEmptyState(
                        systemImage: "tray",
                        title: "该区间没有账户活动",
                        message: "所选时间范围内所有 \(report.currencyCode) 账户均无交易、无期初/期末余额。可切换时间范围或查看全部账户。"
                    )
                    Button("显示全部账户（含无活动）") { showInactive = true }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("statistics.accounts.showAll")
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(displayedAccounts.enumerated()), id: \.element.accountID) { index, account in
                            if index > 0 { Divider().padding(.vertical, 4) }
                            accountRow(account, hidden: hidden)
                            if expandedIDs.contains(account.accountID) {
                                accountDetail(account, hidden: hidden)
                            }
                        }
                    }
                    .accessibilityIdentifier("statistics.accounts.list")
                }

                if !report.accounts.isEmpty {
                    Button {
                        showInactive.toggle()
                    } label: {
                        Label(showInactive ? "仅显示有活动的账户" : "显示全部账户（含无活动）", systemImage: showInactive ? "line.3.horizontal.decrease.circle" : "eye")
                            .font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("statistics.accounts.toggleInactive")
                }
            }
        }
        .accessibilityIdentifier("statistics.accounts")
    }

    private func totals(hidden: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("期末净资产（\(report.currencyCode)）")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                InsightsAmountText(
                    minor: report.totalClosingNetMinor,
                    currencyCode: report.currencyCode,
                    signed: true,
                    font: .title3.weight(.semibold),
                    color: report.totalClosingNetMinor < 0 ? .orange : .primary
                )
            }
            HStack(spacing: 8) {
                totalCell(title: "期初净资产", minor: report.totalOpeningNetMinor, currencyCode: report.currencyCode, signed: true)
                totalCell(title: "净变动", minor: report.totalNetChangeMinor, currencyCode: report.currencyCode, signed: true)
            }
            HStack(spacing: 8) {
                totalCell(title: "流入合计（毛额）", minor: report.totalInflowMinor, currencyCode: report.currencyCode)
                totalCell(title: "流出合计（毛额）", minor: report.totalOutflowMinor, currencyCode: report.currencyCode)
            }
            Text("共 \(report.transactionCount) 笔交易（含转账/校准/结算等，不等于收支交易数）· 仅个人收支口径：流入 \(InsightsFormat.amount(minor: (try? MoneyMath.sum(report.accounts.map(\.cashFlowInflowMinor))) ?? 0, currencyCode: report.currencyCode, isHidden: hidden))，流出 \(InsightsFormat.amount(minor: (try? MoneyMath.sum(report.accounts.map(\.cashFlowOutflowMinor))) ?? 0, currencyCode: report.currencyCode, isHidden: hidden))")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func totalCell(title: String, minor: Int64, currencyCode: String, signed: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            InsightsAmountText(minor: minor, currencyCode: currencyCode, signed: signed, font: .subheadline.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func accountRow(_ account: AccountStatistic, hidden: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Button {
                toggle(account.accountID)
            } label: {
                Image(systemName: expandedIDs.contains(account.accountID) ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expandedIDs.contains(account.accountID) ? "收起\(account.name)的账户明细" : "展开\(account.name)的账户明细")
            .accessibilityIdentifier("statistics.account.expand.\(account.accountID.uuidString)")

            Button {
                toggle(account.accountID)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(account.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        if account.isSystem {
                            InsightsBadge(text: "系统", tint: .secondary)
                        }
                        if account.isArchived {
                            InsightsBadge(text: "已归档", tint: .secondary)
                        }
                        if account.isHidden {
                            InsightsBadge(text: "已隐藏", tint: .secondary)
                        }
                        Spacer(minLength: 4)
                        InsightsAmountText(
                            minor: account.closingBalanceMinor,
                            currencyCode: account.currencyCode,
                            signed: true,
                            font: .subheadline.weight(.semibold)
                        )
                    }
                    HStack(spacing: 8) {
                        Text("流入 \(InsightsFormat.amount(minor: account.inflowMinor, currencyCode: account.currencyCode, isHidden: hidden))")
                        Text("流出 \(InsightsFormat.amount(minor: account.outflowMinor, currencyCode: account.currencyCode, isHidden: hidden))")
                        Text("净变动 \(InsightsFormat.amount(minor: account.netChangeMinor, currencyCode: account.currencyCode, isHidden: hidden, signed: true))")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Text("\(account.transactionCount) 笔交易 · 期末余额")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(account.name)，期末余额 \(InsightsFormat.amountAccessibilityLabel(minor: account.closingBalanceMinor, currencyCode: account.currencyCode, isHidden: hidden, signed: true))，流入 \(InsightsFormat.amountAccessibilityLabel(minor: account.inflowMinor, currencyCode: account.currencyCode, isHidden: hidden))，流出 \(InsightsFormat.amountAccessibilityLabel(minor: account.outflowMinor, currencyCode: account.currencyCode, isHidden: hidden))，净变动 \(InsightsFormat.amountAccessibilityLabel(minor: account.netChangeMinor, currencyCode: account.currencyCode, isHidden: hidden, signed: true))，\(account.transactionCount) 笔交易")
            .accessibilityHint("展开或收起账户资金腿明细")

            Button {
                router.openBills(filter: StatisticsDrilldown.accountFilter(range: range, currencyCode: account.currencyCode, accountID: account.accountID))
            } label: {
                Image(systemName: "list.bullet.rectangle")
                    .font(.subheadline)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .accessibilityLabel("查看\(account.name)的筛选账单")
            .accessibilityIdentifier("statistics.account.bills.\(account.accountID.uuidString)")
        }
    }

    @ViewBuilder
    private func accountDetail(_ account: AccountStatistic, hidden: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 8) {
                detailCell("期初余额", minor: account.openingBalanceMinor, currencyCode: account.currencyCode, signed: true)
                detailCell("期末余额", minor: account.closingBalanceMinor, currencyCode: account.currencyCode, signed: true)
                detailCell("流入合计", minor: account.inflowMinor, currencyCode: account.currencyCode)
                detailCell("流出合计", minor: account.outflowMinor, currencyCode: account.currencyCode)
                detailCell("净变动", minor: account.netChangeMinor, currencyCode: account.currencyCode, signed: true)
                detailCell("交易数", text: "\(account.transactionCount) 笔")
            }

            if account.flows.isEmpty {
                Text("该账户在区间内没有资金腿变动。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("资金腿明细")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(account.flows) { line in
                        flowRow(line, currencyCode: account.currencyCode, hidden: hidden)
                    }
                }
            }

            Text("仅个人收支口径（不含转账、校准、分账往来）：流入 \(InsightsFormat.amount(minor: account.cashFlowInflowMinor, currencyCode: account.currencyCode, isHidden: hidden))，流出 \(InsightsFormat.amount(minor: account.cashFlowOutflowMinor, currencyCode: account.currencyCode, isHidden: hidden))。")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.leading, 34)
        .accessibilityIdentifier("statistics.account.detail.\(account.accountID.uuidString)")
    }

    private func detailCell(_ title: String, minor: Int64, currencyCode: String, signed: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            InsightsAmountText(minor: minor, currencyCode: currencyCode, signed: signed, font: .footnote.weight(.medium))
        }
        .accessibilityElement(children: .combine)
    }

    private func detailCell(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.footnote.weight(.medium))
        }
        .accessibilityElement(children: .combine)
    }

    private func flowRow(_ line: AccountFlowLine, currencyCode: String, hidden: Bool) -> some View {
        let isCashFlow = line.kind.isIncomeExpense
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: flowIcon(line.kind))
                .font(.caption)
                .foregroundStyle(isCashFlow ? Color.accentColor : Color.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(line.kind.title)
                        .font(.caption.weight(.semibold))
                    InsightsBadge(
                        text: isCashFlow ? "收支口径" : "不计收支",
                        tint: isCashFlow ? .accentColor : .orange
                    )
                }
                Text("流入 \(InsightsFormat.amount(minor: line.inflowMinor, currencyCode: currencyCode, isHidden: hidden)) · 流出 \(InsightsFormat.amount(minor: line.outflowMinor, currencyCode: currencyCode, isHidden: hidden)) · 净额 \(InsightsFormat.amount(minor: line.netMinor, currencyCode: currencyCode, isHidden: hidden, signed: true)) · \(line.transactionCount) 笔")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if line.kind == .openingBalance {
                    Text("新开户期初余额生效：仅进入账户统计，用于保持期初+流入−流出=期末，不是交易。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(line.kind.title)，\(isCashFlow ? "属于收支口径" : "不计入收支")，流入 \(InsightsFormat.amountAccessibilityLabel(minor: line.inflowMinor, currencyCode: currencyCode, isHidden: hidden))，流出 \(InsightsFormat.amountAccessibilityLabel(minor: line.outflowMinor, currencyCode: currencyCode, isHidden: hidden))，净额 \(InsightsFormat.amountAccessibilityLabel(minor: line.netMinor, currencyCode: currencyCode, isHidden: hidden, signed: true))，\(line.transactionCount) 笔")
    }

    private func flowIcon(_ kind: AccountFlowKind) -> String {
        switch kind {
        case .income: return "arrow.down.left"
        case .expense: return "arrow.up.right"
        case .expenseRefund: return "arrow.uturn.backward"
        case .incomeReversal: return "arrow.uturn.backward"
        case .transfer: return "arrow.left.arrow.right"
        case .adjustment: return "wrench.and.screwdriver"
        case .sharedInternal: return "person.2"
        case .openingBalance: return "flag"
        }
    }

    private func toggle(_ id: UUID) {
        if expandedIDs.contains(id) {
            expandedIDs.remove(id)
        } else {
            expandedIDs.insert(id)
        }
    }
}
