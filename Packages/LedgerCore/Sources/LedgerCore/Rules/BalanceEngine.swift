import Foundation

public struct CurrencyNetWorth: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { currencyCode }
    public var currencyCode: String
    public var assetMinor: Int64
    public var liabilityMinor: Int64
    public var netMinor: Int64
    public var accountCount: Int

    public init(currencyCode: String, assetMinor: Int64, liabilityMinor: Int64, netMinor: Int64, accountCount: Int) {
        self.currencyCode = currencyCode
        self.assetMinor = assetMinor
        self.liabilityMinor = liabilityMinor
        self.netMinor = netMinor
        self.accountCount = accountCount
    }
}

/// 所有余额从账户期初余额 + 有效交易 postings 重算，绝不依赖可变余额缓存。
public enum BalanceEngine {
    /// 计算单个账户在指定时刻的带符号余额。
    /// - Parameters:
    ///   - includeAtDate: true 表示 `<= date`（当前余额/期初余额）；false 表示 `< date`（桶终点前）。
    public static func balance(
        for account: Account,
        transactions: [TransactionAggregate],
        at date: Date,
        includeAtDate: Bool
    ) throws -> Int64 {
        let openingIncluded = includeAtDate ? account.openingDate <= date : account.openingDate < date
        var total: Int64 = openingIncluded ? account.initialBalanceMinor : 0
        for transaction in transactions {
            guard transaction.deletedAt == nil else { continue }
            let timeIncluded = includeAtDate ? transaction.occurredAt <= date : transaction.occurredAt < date
            guard timeIncluded else { continue }
            for posting in transaction.postings where posting.accountID == account.id {
                total = try MoneyMath.add(total, posting.signedAmountMinor)
            }
        }
        return total
    }

    /// 当前/截至某时刻的各账户余额（`<= date`）。
    public static func balances(
        accounts: [Account],
        transactions: [TransactionAggregate],
        at date: Date,
        includeAtDate: Bool = true
    ) throws -> [UUID: Int64] {
        var result: [UUID: Int64] = [:]
        result.reserveCapacity(accounts.count)
        for account in accounts {
            result[account.id] = try balance(for: account, transactions: transactions, at: date, includeAtDate: includeAtDate)
        }
        return result
    }

    /// 当前余额；用于账户详情、可分配余额、归档前提示等。
    public static func currentBalance(
        for account: Account,
        transactions: [TransactionAggregate],
        now: Date
    ) throws -> Int64 {
        try balance(for: account, transactions: transactions, at: now, includeAtDate: true)
    }

    /// 周期/报表的期初余额：账户在起点当日或之前已生效的期初余额，加上严格早于起点的 postings。
    /// 起点时刻发生的交易属于本周期资金变动，不计入期初，避免与期末桶重复。
    public static func openingBalance(
        for account: Account,
        transactions: [TransactionAggregate],
        at start: Date
    ) throws -> Int64 {
        var total: Int64 = account.openingDate <= start ? account.initialBalanceMinor : 0
        for transaction in transactions {
            guard transaction.deletedAt == nil, transaction.occurredAt < start else { continue }
            for posting in transaction.postings where posting.accountID == account.id {
                total = try MoneyMath.add(total, posting.signedAmountMinor)
            }
        }
        return total
    }

    /// 按币种分别计算资产、负债与净资产。正余额计资产、负余额计负债（不论账户类型）。
    /// 同一币种可含普通账户、隐藏/归档账户和系统分账往来账户；绝不跨币种相加。
    public static func netWorthByCurrency(
        accounts: [Account],
        transactions: [TransactionAggregate],
        at date: Date,
        includeAtDate: Bool = true
    ) throws -> [CurrencyNetWorth] {
        var buckets: [String: (asset: Int64, liability: Int64, count: Int)] = [:]
        for account in accounts {
            let balance = try balance(for: account, transactions: transactions, at: date, includeAtDate: includeAtDate)
            var bucket = buckets[account.currencyCode] ?? (0, 0, 0)
            if balance >= 0 {
                bucket.asset = try MoneyMath.add(bucket.asset, balance)
            } else {
                let magnitude = try MoneyMath.negate(balance)
                bucket.liability = try MoneyMath.add(bucket.liability, magnitude)
            }
            bucket.count += 1
            buckets[account.currencyCode] = bucket
        }
        return buckets.map { code, values in
            let net = MoneyMath.subtractUnchecked(values.asset, values.liability)
            return CurrencyNetWorth(
                currencyCode: code,
                assetMinor: values.asset,
                liabilityMinor: values.liability,
                netMinor: net,
                accountCount: values.count
            )
        }.sorted { lhs, rhs in
            if lhs.currencyCode == "CNY" { return rhs.currencyCode != "CNY" }
            if rhs.currencyCode == "CNY" { return false }
            return lhs.currencyCode < rhs.currencyCode
        }
    }

    /// 按币种计算截至时刻的账户余额明细。
    public static func accountBalancesByCurrency(
        accounts: [Account],
        transactions: [TransactionAggregate],
        at date: Date
    ) throws -> [String: [UUID: Int64]] {
        var result: [String: [UUID: Int64]] = [:]
        for account in accounts {
            let value = try currentBalance(for: account, transactions: transactions, now: date)
            result[account.currencyCode, default: [:]][account.id] = value
        }
        return result
    }
}

extension MoneyMath {
    /// 仅用于已证明不会溢出的、来自有效数据的净值差；若发生溢出则回退到饱和值，
    /// 但正常路径中资产/负债都由 checked 加法得到，且 |asset - liability| <= Int64.max。
    static func subtractUnchecked(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (value, overflow) = lhs.subtractingReportingOverflow(rhs)
        return overflow ? (lhs >= 0 ? Int64.max : Int64.min) : value
    }
}
