import SwiftUI
import LedgerCore

/// 单笔交易在列表中的展示摘要（仅展示层，不用于账务计算）。
struct LedgerTransactionAmount: Equatable, Sendable {
    let minor: Int64
    let currencyCode: String
    let showSign: Bool
}

/// 交易列表展示的统一图标、色调、标题、副标题与“主金额”派生。
/// 所有派生只读已完成的交易事实，不使用 Double；展示层回退不写回任何账务数据。
@MainActor
enum LedgerTransactionStyle {
    static func icon(for kind: TransactionKind) -> String {
        switch kind {
        case .expense: return "arrow.up.right.circle.fill"
        case .income: return "arrow.down.left.circle.fill"
        case .transfer: return "arrow.left.arrow.right.circle.fill"
        case .adjustment: return "slider.horizontal.3"
        case .refund: return "arrow.uturn.backward.circle.fill"
        case .sharedExpense: return "person.2.circle.fill"
        case .sharedSettlement: return "checkmark.circle.fill"
        }
    }

    static func tint(for kind: TransactionKind) -> Color {
        switch kind {
        case .expense: return .orange
        case .income: return .green
        case .transfer: return .blue
        case .adjustment: return .gray
        case .refund: return .teal
        case .sharedExpense: return .purple
        case .sharedSettlement: return .indigo
        }
    }

    static func title(for transaction: TransactionAggregate) -> String {
        let note = transaction.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return note.isEmpty ? transaction.kind.title : note
    }

    /// 例如 “12月21日 · 餐饮 · 商家名” 或 “12月21日 · 现金 → 银行卡”。
    static func subtitle(for transaction: TransactionAggregate, store: LedgerStore) -> String {
        var parts: [String] = []
        parts.append(LedgerDateText.dayTitle(transaction.occurredAt, timeZoneID: store.calendar.timeZoneID))

        if let transfer = transaction.transferDetails {
            let source = store.accounts.first { $0.id == transfer.sourceAccountID }?.name ?? "转出账户"
            let target = store.accounts.first { $0.id == transfer.targetAccountID }?.name ?? "转入账户"
            parts.append("\(source) → \(target)")
        } else if transaction.kind == .adjustment {
            if let reason = transaction.adjustmentDetails?.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                parts.append(reason)
            } else {
                parts.append("余额校准")
            }
        } else if !transaction.allocations.isEmpty {
            let names = transaction.allocations.compactMap { allocation in
                store.categories.first { $0.id == allocation.categoryID }?.name
            }
            var unique: [String] = []
            for name in names where !unique.contains(name) { unique.append(name) }
            if !unique.isEmpty { parts.append(unique.prefix(2).joined(separator: "、")) }
        }

        if let counterpartyID = transaction.counterpartyID,
           let counterparty = store.counterparties.first(where: { $0.id == counterpartyID }) {
            parts.append(counterparty.name)
        }
        return parts.joined(separator: " · ")
    }

    /// 列表展示用的主金额：支出为负、收入为正、退款按资金回流方向、转账显示转出金额。
    /// 仅用于展示；不参与余额、收支或预算计算。
    static func displayAmount(for transaction: TransactionAggregate) -> LedgerTransactionAmount {
        switch transaction.kind {
        case .expense:
            let code = transaction.allocations.first?.currencyCode ?? transaction.primaryCurrencyCode
            return LedgerTransactionAmount(minor: negated(transaction.netExpenseMinor), currencyCode: code, showSign: true)
        case .income:
            let code = transaction.allocations.first?.currencyCode ?? transaction.primaryCurrencyCode
            return LedgerTransactionAmount(minor: transaction.netIncomeMinor, currencyCode: code, showSign: true)
        case .refund:
            let accountPostings = transaction.postings.filter { $0.role == .account }
            let minor = (try? MoneyMath.sum(accountPostings.map(\.signedAmountMinor))) ?? 0
            let code = accountPostings.first?.currencyCode ?? transaction.allocations.first?.currencyCode ?? transaction.primaryCurrencyCode
            return LedgerTransactionAmount(minor: minor, currencyCode: code, showSign: true)
        case .transfer:
            if let details = transaction.transferDetails {
                return LedgerTransactionAmount(minor: details.sourceAmountMinor, currencyCode: details.sourceCurrencyCode, showSign: false)
            }
            let outgoing = transaction.postings.filter { $0.signedAmountMinor < 0 }.map(\.signedAmountMinor)
            let minor = (try? MoneyMath.sum(outgoing)) ?? 0
            return LedgerTransactionAmount(minor: minor, currencyCode: transaction.primaryCurrencyCode, showSign: false)
        case .adjustment:
            if let details = transaction.adjustmentDetails {
                let code = transaction.postings.first?.currencyCode ?? transaction.primaryCurrencyCode
                return LedgerTransactionAmount(minor: details.differenceMinor, currencyCode: code, showSign: true)
            }
            let minor = (try? MoneyMath.sum(transaction.postings.map(\.signedAmountMinor))) ?? 0
            let code = transaction.postings.first?.currencyCode ?? transaction.primaryCurrencyCode
            return LedgerTransactionAmount(minor: minor, currencyCode: code, showSign: true)
        case .sharedExpense:
            let code = transaction.sharedExpenseDetails?.currencyCode
                ?? transaction.allocations.first?.currencyCode
                ?? transaction.primaryCurrencyCode
            return LedgerTransactionAmount(minor: negated(transaction.netExpenseMinor), currencyCode: code, showSign: true)
        case .sharedSettlement:
            let amount = transaction.settlementDetails?.amountMinor
                ?? Int64(transaction.postings.first?.signedAmountMinor.magnitude ?? 0)
            let sign: Int64 = transaction.settlementDetails?.direction == .pay ? -1 : 1
            let code = transaction.settlementDetails?.currencyCode
                ?? transaction.postings.first?.currencyCode
                ?? transaction.primaryCurrencyCode
            return LedgerTransactionAmount(minor: sign * amount, currencyCode: code, showSign: true)
        }
    }

    private static func negated(_ value: Int64) -> Int64 {
        value == Int64.min ? Int64.max : -value
    }
}
