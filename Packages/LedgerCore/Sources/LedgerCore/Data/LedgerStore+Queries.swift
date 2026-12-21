import Foundation

extension LedgerStore {
    public func makeBillQueryEngine() -> BillQueryEngine {
        BillQueryEngine(
            transactions: projection.transactions,
            accounts: projection.accounts,
            categories: projection.categories,
            tags: projection.tags,
            counterparties: projection.counterparties,
            calendar: projection.calendar
        )
    }

    public func queryTransactions(_ filter: TransactionFilter) throws -> BillQueryResult {
        try makeBillQueryEngine().query(filter)
    }

    public func transactions(matching filter: TransactionFilter) throws -> [TransactionAggregate] {
        try makeBillQueryEngine().transactions(matching: filter)
    }
}
