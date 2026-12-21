import Foundation
import LedgerCore

/// 分账未结明细（按“原分账 × 联系人”一行）。金额口径与 `TxShareMath` / `TransactionValidator` 一致。
struct SharedExpenseLedgerEntry: Identifiable, Equatable {
    let id: String
    let transactionID: UUID
    let counterpartyID: UUID
    let currencyCode: String
    let payerKind: SharePayerKind
    let occurredAt: Date
    let totalMinor: Int64
    let ownMinor: Int64
    /// “我先付”时该联系人的分摊额；“别人先付”时为 nil。
    let allocatedMinor: Int64?
    let settledMinor: Int64
    let outstandingMinor: Int64
    let linkedSettlementIDs: [UUID]

    var isSettled: Bool { outstandingMinor == 0 }
    var isPartiallySettled: Bool { settledMinor > 0 && outstandingMinor > 0 }
}

struct SharedExpenseBucket: Identifiable, Equatable {
    let counterpartyID: UUID
    let currencyCode: String
    let receivableMinor: Int64
    let payableMinor: Int64
    let entries: [SharedExpenseLedgerEntry]
    let settlementIDs: [UUID]

    var id: String { "\(counterpartyID.uuidString)-\(currencyCode)" }
    var totalOutstandingMinor: Int64 { receivableMinor + payableMinor }
}

struct SharedExpenseCurrencyTotals: Identifiable, Equatable {
    let currencyCode: String
    let receivableMinor: Int64
    let payableMinor: Int64

    var id: String { currencyCode }
}

struct SharedExpenseSummaryResult: Equatable {
    let buckets: [SharedExpenseBucket]
    let currencyTotals: [SharedExpenseCurrencyTotals]
    let settledEntries: [SharedExpenseLedgerEntry]

    var hasAnyRecords: Bool { !buckets.isEmpty || !settledEntries.isEmpty }
}

/// 纯展示汇总：只消费有效的 `TransactionAggregate`（`store.projection.transactions`），
/// 不自行重算账务上限；应收/应付按联系人 + 币种分别累计，绝不跨币种相加。
@MainActor
enum SharedExpenseSummaryBuilder {
    static func build(from transactions: [TransactionAggregate]) -> SharedExpenseSummaryResult {
        let validShared = transactions.filter { $0.kind == .sharedExpense && $0.sharedExpenseDetails != nil }
        var bucketMap: [String: SharedExpenseBucket] = [:]
        var settledEntries: [SharedExpenseLedgerEntry] = []

        func addEntry(_ entry: SharedExpenseLedgerEntry, receivable: Bool, payable: Bool, counterpartyID: UUID, currency: String, settlementIDs: [UUID]) {
            let key = "\(counterpartyID.uuidString)-\(currency)"
            let existing = bucketMap[key]
            let mergedEntries = (existing?.entries ?? []) + [entry]
            var mergedSettlementIDs = existing?.settlementIDs ?? []
            for id in settlementIDs where !mergedSettlementIDs.contains(id) { mergedSettlementIDs.append(id) }
            bucketMap[key] = SharedExpenseBucket(
                counterpartyID: counterpartyID,
                currencyCode: currency,
                receivableMinor: (existing?.receivableMinor ?? 0) &+ (receivable ? entry.outstandingMinor : 0),
                payableMinor: (existing?.payableMinor ?? 0) &+ (payable ? entry.outstandingMinor : 0),
                entries: mergedEntries,
                settlementIDs: mergedSettlementIDs
            )
        }

        for tx in validShared {
            guard let shared = tx.sharedExpenseDetails else { continue }
            let currency = shared.currencyCode
            let linked = TransactionValidator.linkedSettlements(for: tx.logicalID, in: transactions)
            let allSettlementIDs = linked.map(\.logicalID)

            switch shared.payerKind {
            case .iPaid:
                for participant in shared.participants {
                    var settled: Int64 = 0
                    var participantSettlementIDs: [UUID] = []
                    for settlement in linked where settlement.settlementDetails?.participantID == participant.id {
                        settled = settled &+ (settlement.settlementDetails?.amountMinor ?? 0)
                        participantSettlementIDs.append(settlement.logicalID)
                    }
                    let outstanding = max(0, participant.allocatedMinor - settled)
                    let entry = SharedExpenseLedgerEntry(
                        id: "\(tx.logicalID.uuidString)-\(participant.id.uuidString)",
                        transactionID: tx.logicalID,
                        counterpartyID: participant.counterpartyID,
                        currencyCode: currency,
                        payerKind: .iPaid,
                        occurredAt: tx.occurredAt,
                        totalMinor: shared.totalMinor,
                        ownMinor: shared.ownMinor,
                        allocatedMinor: participant.allocatedMinor,
                        settledMinor: settled,
                        outstandingMinor: outstanding,
                        linkedSettlementIDs: allSettlementIDs
                    )
                    if outstanding > 0 {
                        addEntry(entry, receivable: true, payable: false, counterpartyID: participant.counterpartyID, currency: currency, settlementIDs: participantSettlementIDs)
                    } else {
                        settledEntries.append(entry)
                    }
                }
            case .otherPaid:
                guard let payer = shared.payerCounterpartyID else { continue }
                var settled: Int64 = 0
                for settlement in linked {
                    settled = settled &+ (settlement.settlementDetails?.amountMinor ?? 0)
                }
                let outstanding = max(0, shared.ownMinor - settled)
                let entry = SharedExpenseLedgerEntry(
                    id: "\(tx.logicalID.uuidString)-\(payer.uuidString)",
                    transactionID: tx.logicalID,
                    counterpartyID: payer,
                    currencyCode: currency,
                    payerKind: .otherPaid,
                    occurredAt: tx.occurredAt,
                    totalMinor: shared.totalMinor,
                    ownMinor: shared.ownMinor,
                    allocatedMinor: nil,
                    settledMinor: settled,
                    outstandingMinor: outstanding,
                    linkedSettlementIDs: allSettlementIDs
                )
                if outstanding > 0 {
                    addEntry(entry, receivable: false, payable: true, counterpartyID: payer, currency: currency, settlementIDs: allSettlementIDs)
                } else {
                    settledEntries.append(entry)
                }
            }
        }

        let buckets = bucketMap.values.sorted { lhs, rhs in
            if lhs.currencyCode != rhs.currencyCode { return lhs.currencyCode < rhs.currencyCode }
            if lhs.totalOutstandingMinor != rhs.totalOutstandingMinor { return lhs.totalOutstandingMinor > rhs.totalOutstandingMinor }
            return lhs.id < rhs.id
        }

        var totalsMap: [String: (receivable: Int64, payable: Int64)] = [:]
        for bucket in buckets {
            var current = totalsMap[bucket.currencyCode] ?? (0, 0)
            current.receivable = current.receivable &+ bucket.receivableMinor
            current.payable = current.payable &+ bucket.payableMinor
            totalsMap[bucket.currencyCode] = current
        }
        let currencyTotals = totalsMap.keys.sorted().map { code in
            SharedExpenseCurrencyTotals(
                currencyCode: code,
                receivableMinor: totalsMap[code]?.receivable ?? 0,
                payableMinor: totalsMap[code]?.payable ?? 0
            )
        }
        let sortedSettled = settledEntries.sorted { lhs, rhs in
            if lhs.occurredAt != rhs.occurredAt { return lhs.occurredAt > rhs.occurredAt }
            return lhs.id < rhs.id
        }
        return SharedExpenseSummaryResult(buckets: buckets, currencyTotals: currencyTotals, settledEntries: sortedSettled)
    }
}
