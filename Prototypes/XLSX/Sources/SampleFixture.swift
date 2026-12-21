//  SampleFixture.swift
//  FIXTURE-ONLY sample data for the XLSX prototype. Do not move this file into LedgerCore.
//
//  It builds three consistent `LedgerXLSXExport` values:
//    * makeSampleExport(): 9 synthetic transactions across CNY + AUD that exercise
//      expense, income, same-currency and cross-currency transfers, a fee, a refund,
//      a split expense and a balance adjustment. Summaries are derived here from the
//      same fixture facts only so the four sheets reconcile.
//    * makeEdgeExport(): numeric boundary cases around 2^53-1 / Int64.min / Int64.max,
//      zero- and three-decimal currencies, and text-safety cases (formula prefixes,
//      quotes, newlines, tabs, control characters, leading/trailing spaces, emoji).
//    * makeEmptyExport(): zero transactions; all four sheets must still be present with
//      headers only.
//
//  In production, LedgerCore's shared report projection fills the four DTO arrays.

import Foundation

enum SampleFixture {
    // MARK: - Public fixtures

    static func makeSampleExport() -> LedgerXLSXExport {
        let accounts: [Account] = [
            Account(id: "acc-cmb-debit", name: "招商银行储蓄卡", currency: "CNY", exponent: 2),
            Account(id: "acc-wechat", name: "微信零钱", currency: "CNY", exponent: 2),
            Account(id: "acc-cmb-credit", name: "招行信用卡", currency: "CNY", exponent: 2),
            Account(id: "acc-cash", name: "现金", currency: "CNY", exponent: 2),
            Account(id: "acc-aud", name: "澳洲联邦银行", currency: "AUD", exponent: 2),
        ]
        let categories: [Category] = [
            Category(id: "cat-food", name: "餐饮", direction: "支出"),
            Category(id: "cat-shopping", name: "购物", direction: "支出"),
            Category(id: "cat-daily", name: "日用", direction: "支出"),
            Category(id: "cat-fee", name: "手续费", direction: "支出"),
            Category(id: "cat-salary", name: "工资", direction: "收入"),
        ]
        let transactions: [Txn] = [
            Txn(
                id: "txn-0001", occurredAt: date("2026-11-01T09:05:00+08:00"), kind: "支出",
                accountID: "acc-wechat", amountMinor: -1_234,
                allocations: [Allocation(categoryID: "cat-food", minor: 1_234)],
                tags: ["日常", "早餐"], counterparty: "A&B 早餐店",
                note: "+86 138-0000-0000 预订早餐；老板说“马上好”", linkedTransactionID: nil
            ),
            Txn(
                id: "txn-0002", occurredAt: date("2026-11-03T18:45:00+08:00"), kind: "支出",
                accountID: "acc-cmb-credit", amountMinor: -88_800,
                allocations: [Allocation(categoryID: "cat-shopping", minor: 88_800)],
                tags: ["大件", "网购"], counterparty: "京东自营",
                note: "买了《三体》全集，商家说“明天到货”", linkedTransactionID: nil
            ),
            Txn(
                id: "txn-0003", occurredAt: date("2026-11-05T10:00:00+08:00"), kind: "收入",
                accountID: "acc-cmb-debit", amountMinor: 1_800_000,
                allocations: [Allocation(categoryID: "cat-salary", minor: 1_800_000)],
                tags: ["月度"], counterparty: "某科技有限公司",
                note: "11 月工资，含补贴", linkedTransactionID: nil
            ),
            Txn(
                id: "txn-0004", occurredAt: date("2026-11-07T12:30:00+08:00"), kind: "转账",
                accountID: "acc-cmb-debit", amountMinor: -50_000,
                targetAccountID: "acc-wechat", targetAmountMinor: 50_000,
                allocations: [], tags: ["内部转账"], counterparty: nil,
                note: "储蓄卡转入微信零钱", linkedTransactionID: nil
            ),
            Txn(
                id: "txn-0005", occurredAt: date("2026-11-09T08:15:00+08:00"), kind: "转账",
                accountID: "acc-cmb-debit", amountMinor: -50_000,
                targetAccountID: "acc-aud", targetAmountMinor: 10_500,
                allocations: [], tags: ["跨境", "留学"], counterparty: nil,
                note: "跨币种转账：CNY 500.00 → AUD 105.00（参考汇率 0.21）", linkedTransactionID: nil
            ),
            Txn(
                id: "txn-0006", occurredAt: date("2026-11-09T08:16:00+08:00"), kind: "支出",
                accountID: "acc-cmb-debit", amountMinor: -500,
                allocations: [Allocation(categoryID: "cat-fee", minor: 500)],
                tags: ["手续费"], counterparty: nil,
                note: "跨币种转账手续费", linkedTransactionID: "txn-0005"
            ),
            Txn(
                id: "txn-0007", occurredAt: date("2026-11-12T20:10:00+08:00"), kind: "支出",
                accountID: "acc-cmb-credit", amountMinor: -6_000,
                allocations: [
                    Allocation(categoryID: "cat-food", minor: 3_600),
                    Allocation(categoryID: "cat-daily", minor: 2_400),
                ],
                tags: ["超市", "家庭"], counterparty: "永辉超市",
                note: "= 36.00 + 24.00\n超市采购（餐饮 36.00 / 日用 24.00）", linkedTransactionID: nil
            ),
            Txn(
                id: "txn-0008", occurredAt: date("2026-11-18T14:20:00+08:00"), kind: "退款",
                accountID: "acc-cmb-credit", amountMinor: 3_000,
                allocations: [Allocation(categoryID: "cat-shopping", minor: 3_000)],
                tags: ["售后"], counterparty: "京东自营",
                note: "-30.00 已退回信用卡；\"7 天无理由\"售后", linkedTransactionID: "txn-0002"
            ),
            Txn(
                id: "txn-0009", occurredAt: date("2026-11-25T21:00:00+08:00"), kind: "余额调整",
                accountID: "acc-cash", amountMinor: 2_000,
                allocations: [], tags: [], counterparty: nil,
                note: "@现金盘点：实际 20.00，校准差额 +20.00", linkedTransactionID: nil
            ),
        ]
        let meta = LedgerXLSXExportMeta(
            reportTitle: "Ledger 账单导出｜2026年11月",
            scopeDescription: "账期 2026-11-01 00:00 至 2026-12-01 00:00（Asia/Shanghai）；筛选：全部账户、全部币种、全部分类、全部类型",
            reportingTimeZoneIdentifier: "Asia/Shanghai",
            generatedAt: date("2026-12-21T10:00:00+08:00"),
            creator: "Ledger"
        )
        return build(meta: meta, accounts: accounts, categories: categories, transactions: transactions)
    }

    static func makeEdgeExport() -> LedgerXLSXExport {
        let accounts: [Account] = [
            Account(id: "acc-usd", name: "美元账户", currency: "USD", exponent: 2),
            Account(id: "acc-eur", name: "欧元账户", currency: "EUR", exponent: 2),
            Account(id: "acc-jpy", name: "日元账户", currency: "JPY", exponent: 0),
            Account(id: "acc-kwd", name: "科威特第纳尔账户", currency: "KWD", exponent: 3),
            Account(id: "acc-bhd", name: "巴林第纳尔账户", currency: "BHD", exponent: 3),
            Account(id: "acc-chf", name: "瑞士法郎账户", currency: "CHF", exponent: 2),
            Account(id: "acc-cad", name: "加元账户", currency: "CAD", exponent: 2),
        ]
        let categories: [Category] = [
            Category(id: "cat-edge-income", name: "边界收入", direction: "收入"),
            Category(id: "cat-edge-expense", name: "边界支出", direction: "支出"),
        ]
        let longNote = "控制字符[\u{0001}]应替换为 U+FFFD；CRLF 换行\r\n第二行；长文本："
            + String(repeating: "账", count: 200) + "。"
        let transactions: [Txn] = [
            Txn(
                id: "edge-0001", occurredAt: date("2026-12-01T09:00:00+08:00"), kind: "收入",
                accountID: "acc-usd", amountMinor: 9_007_199_254_740_991,
                allocations: [Allocation(categoryID: "cat-edge-income", minor: 9_007_199_254_740_991)],
                tags: ["公式前缀"], counterparty: "A&B <商家> \"引号\" 'apos'",
                note: "=1+1", linkedTransactionID: nil
            ),
            Txn(
                id: "edge-0002", occurredAt: date("2026-12-02T09:00:00+08:00"), kind: "收入",
                accountID: "acc-eur", amountMinor: 9_007_199_254_740_992,
                allocations: [Allocation(categoryID: "cat-edge-income", minor: 9_007_199_254_740_992)],
                tags: ["公式前缀", "超限"], counterparty: "欧元入账",
                note: "=HYPERLINK(\"http://example.invalid\",\"点我\")", linkedTransactionID: nil
            ),
            Txn(
                id: "edge-0003", occurredAt: date("2026-12-03T09:00:00+08:00"), kind: "收入",
                accountID: "acc-jpy", amountMinor: 9_223_372_036_854_775_807,
                allocations: [Allocation(categoryID: "cat-edge-income", minor: 9_223_372_036_854_775_807)],
                tags: ["=SUM(A1:A2)", "+SUM(A1:A2)", "-2+3", "@SUM(A1:A2)"], counterparty: "日元入账",
                note: "+SUM(A1:A2)", linkedTransactionID: nil
            ),
            Txn(
                id: "edge-0004", occurredAt: date("2026-12-04T09:00:00+08:00"), kind: "支出",
                accountID: "acc-kwd", amountMinor: -10_123,
                allocations: [Allocation(categoryID: "cat-edge-expense", minor: 10_123)],
                tags: ["三位小数"], counterparty: "科威特商户",
                note: "-2+3", linkedTransactionID: nil
            ),
            Txn(
                id: "edge-0005", occurredAt: date("2026-12-05T09:00:00+08:00"), kind: "支出",
                accountID: "acc-bhd", amountMinor: -9_223_372_036_854_775_807,
                allocations: [Allocation(categoryID: "cat-edge-expense", minor: 9_223_372_036_854_775_807)],
                tags: ["超限"], counterparty: "  前后留白  ",
                note: "@SUM(A1:A2)", linkedTransactionID: nil
            ),
            Txn(
                id: "edge-0006", occurredAt: date("2026-12-06T09:00:00+08:00"), kind: "余额调整",
                accountID: "acc-chf", amountMinor: Int64.min,
                allocations: [], tags: ["_x000A_"], counterparty: "瑞士法郎账户",
                note: "\t=1+1 前导制表符", linkedTransactionID: nil
            ),
            Txn(
                id: "edge-0007", occurredAt: date("2026-12-07T09:00:00+08:00"), kind: "支出",
                accountID: "acc-cad", amountMinor: -9_007_199_254_740_991,
                allocations: [Allocation(categoryID: "cat-edge-expense", minor: 9_007_199_254_740_991)],
                tags: ["中文 / 引号"], counterparty: "引号 & 换行",
                note: "“双引号”与‘单引号’ & <tag> \"dq\" 'sq'\n第二行 🍜", linkedTransactionID: nil
            ),
            Txn(
                id: "edge-0008", occurredAt: date("2026-12-08T09:00:00+08:00"), kind: "支出",
                accountID: "acc-usd", amountMinor: -1,
                allocations: [Allocation(categoryID: "cat-edge-expense", minor: 1)],
                tags: ["控制字符", "长文本"], counterparty: "  前导与尾随空格  ",
                note: longNote, linkedTransactionID: nil
            ),
        ]
        let meta = LedgerXLSXExportMeta(
            reportTitle: "Ledger XLSX 边界与文本安全回归样例",
            scopeDescription: "合成边界数据（非真实账本）；覆盖 2^53-1 边界、零/三位小数币种、公式前缀、引号、换行、控制字符",
            reportingTimeZoneIdentifier: "Asia/Shanghai",
            generatedAt: date("2026-12-21T10:05:00+08:00"),
            creator: "Ledger"
        )
        return build(meta: meta, accounts: accounts, categories: categories, transactions: transactions)
    }

    static func makeEmptyExport() -> LedgerXLSXExport {
        let meta = LedgerXLSXExportMeta(
            reportTitle: "Ledger 账单导出｜空结果",
            scopeDescription: "账期 2026-10-01 00:00 至 2026-11-01 00:00（Asia/Shanghai）；筛选：全部账户、全部币种、全部分类、全部类型",
            reportingTimeZoneIdentifier: "Asia/Shanghai",
            generatedAt: date("2026-12-21T10:10:00+08:00"),
            creator: "Ledger"
        )
        return LedgerXLSXExport(meta: meta)
    }

    // MARK: - Fixture model

    private struct Account {
        let id: String
        let name: String
        let currency: String
        let exponent: Int
    }

    private struct Category {
        let id: String
        let name: String
        let direction: String
    }

    private struct Allocation {
        let categoryID: String
        let minor: Int64
    }

    private struct Txn {
        let id: String
        let occurredAt: Date
        let kind: String
        let accountID: String
        let amountMinor: Int64
        var targetAccountID: String? = nil
        var targetAmountMinor: Int64? = nil
        let allocations: [Allocation]
        let tags: [String]
        let counterparty: String?
        let note: String?
        let linkedTransactionID: String?
    }

    // MARK: - Projection from fixture facts to the four export DTO arrays

    private static func build(
        meta: LedgerXLSXExportMeta,
        accounts: [Account],
        categories: [Category],
        transactions: [Txn]
    ) -> LedgerXLSXExport {
        let accountByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let categoryByID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })

        let currencyOrder = orderedUnique(accounts.map(\.currency))

        // MARK: 账单明细 rows

        var transactionRows: [LedgerXLSXTransactionRow] = []
        for txn in transactions {
            guard let account = accountByID[txn.accountID] else {
                preconditionFailure("unknown fixture account \(txn.accountID)")
            }
            let targetAccount = txn.targetAccountID.flatMap { accountByID[$0] }
            precondition(
                (txn.targetAmountMinor == nil) == (targetAccount == nil),
                "fixture \(txn.id): target account and target amount must be supplied together"
            )
            if let targetMinor = txn.targetAmountMinor {
                precondition(targetMinor >= 0, "fixture \(txn.id): target amount must be non-negative")
            }
            let allocationTexts = txn.allocations.map { allocation -> String in
                guard let category = categoryByID[allocation.categoryID] else {
                    preconditionFailure("unknown fixture category \(allocation.categoryID)")
                }
                precondition(allocation.minor > 0, "fixture \(txn.id): allocation must be positive")
                let text = LedgerAmountText.string(fromMinor: allocation.minor, exponent: account.exponent)
                return txn.kind == "退款" ? "\(category.name) \(text)（退款冲减）" : "\(category.name) \(text)"
            }
            transactionRows.append(
                LedgerXLSXTransactionRow(
                    id: txn.id,
                    occurredAt: txn.occurredAt,
                    kind: txn.kind,
                    accountID: account.id,
                    accountName: account.name,
                    currencyCode: account.currency,
                    currencyExponent: account.exponent,
                    amountMinor: txn.amountMinor,
                    targetAccountID: targetAccount?.id,
                    targetAccountName: targetAccount?.name,
                    targetCurrencyCode: targetAccount?.currency,
                    targetAmountMinor: txn.targetAmountMinor,
                    targetCurrencyExponent: targetAccount?.exponent,
                    categoryDetail: allocationTexts.isEmpty ? nil : allocationTexts.joined(separator: "；"),
                    tags: txn.tags,
                    counterparty: txn.counterparty,
                    note: txn.note,
                    linkedTransactionID: txn.linkedTransactionID
                )
            )
        }

        // MARK: 账户资金变动 rows (one per posting)

        var movementRows: [LedgerXLSXAccountMovementRow] = []
        for txn in transactions {
            guard let account = accountByID[txn.accountID] else {
                preconditionFailure("unknown fixture account \(txn.accountID)")
            }
            let categoryNames = txn.allocations.map { allocation -> String in
                guard let category = categoryByID[allocation.categoryID] else {
                    preconditionFailure("unknown fixture category \(allocation.categoryID)")
                }
                return category.name
            }
            let role: String
            if txn.kind == "转账" {
                guard let target = targetAccountFor(txn, accountByID) else {
                    preconditionFailure("fixture \(txn.id): transfer needs a target account")
                }
                role = "转出 → \(target.name)（\(target.currency)）"
            } else if txn.kind == "余额调整" {
                role = "余额调整"
            } else if categoryNames.count > 1 {
                role = "\(txn.kind)（拆分） · \(categoryNames.joined(separator: "、"))"
            } else if let first = categoryNames.first {
                role = "\(txn.kind) · \(first)"
            } else {
                role = txn.kind
            }
            movementRows.append(
                LedgerXLSXAccountMovementRow(
                    transactionID: txn.id,
                    occurredAt: txn.occurredAt,
                    transactionKind: txn.kind,
                    accountID: account.id,
                    accountName: account.name,
                    currencyCode: account.currency,
                    currencyExponent: account.exponent,
                    amountMinor: txn.amountMinor,
                    role: role,
                    note: txn.note
                )
            )
            if let target = targetAccountFor(txn, accountByID), let targetMinor = txn.targetAmountMinor {
                movementRows.append(
                    LedgerXLSXAccountMovementRow(
                        transactionID: txn.id,
                        occurredAt: txn.occurredAt,
                        transactionKind: txn.kind,
                        accountID: target.id,
                        accountName: target.name,
                        currencyCode: target.currency,
                        currencyExponent: target.exponent,
                        amountMinor: targetMinor,
                        role: "转入 ← \(account.name)（\(account.currency)）",
                        note: txn.note
                    )
                )
            }
        }

        // MARK: 分币种收支汇总 rows

        struct CurrencyAccumulator {
            var income: Int64 = 0
            var expense: Int64 = 0
            var refund: Int64 = 0
            var count: Int64 = 0
        }
        var currencyExponents: [String: Int] = [:]
        var currencyAccumulators: [String: CurrencyAccumulator] = [:]
        for account in accounts where currencyAccumulators[account.currency] == nil {
            currencyExponents[account.currency] = account.exponent
            currencyAccumulators[account.currency] = CurrencyAccumulator()
        }
        for txn in transactions {
            guard let account = accountByID[txn.accountID] else {
                preconditionFailure("unknown fixture account \(txn.accountID)")
            }
            switch txn.kind {
            case "收入":
                precondition(txn.amountMinor >= 0, "fixture \(txn.id): income must be non-negative")
                currencyAccumulators[account.currency, default: CurrencyAccumulator()].income += txn.amountMinor
                currencyAccumulators[account.currency, default: CurrencyAccumulator()].count += 1
            case "支出":
                precondition(txn.amountMinor <= 0, "fixture \(txn.id): expense must be non-positive")
                currencyAccumulators[account.currency, default: CurrencyAccumulator()].expense += -txn.amountMinor
                currencyAccumulators[account.currency, default: CurrencyAccumulator()].count += 1
            case "退款":
                precondition(txn.amountMinor >= 0, "fixture \(txn.id): refund must be non-negative")
                currencyAccumulators[account.currency, default: CurrencyAccumulator()].refund += txn.amountMinor
                currencyAccumulators[account.currency, default: CurrencyAccumulator()].count += 1
            default:
                // Transfers and balance adjustments never contribute to 收支汇总.
                break
            }
        }
        let currencyRows: [LedgerXLSXCurrencySummaryRow] = currencyOrder.map { currency in
            let accumulator = currencyAccumulators[currency] ?? CurrencyAccumulator()
            return LedgerXLSXCurrencySummaryRow(
                currencyCode: currency,
                currencyExponent: currencyExponents[currency] ?? 2,
                incomeMinor: accumulator.income,
                expenseMinor: accumulator.expense,
                refundMinor: accumulator.refund,
                transactionCount: accumulator.count
            )
        }

        // MARK: 分类汇总 rows

        struct CategoryKey: Hashable {
            let currency: String
            let categoryID: String
        }
        struct CategoryAccumulator {
            var income: Int64 = 0
            var expense: Int64 = 0
            var refund: Int64 = 0
            var count: Int64 = 0
        }
        var categoryAccumulators: [CategoryKey: CategoryAccumulator] = [:]
        for txn in transactions {
            guard let account = accountByID[txn.accountID] else {
                preconditionFailure("unknown fixture account \(txn.accountID)")
            }
            for allocation in txn.allocations {
                guard let category = categoryByID[allocation.categoryID] else {
                    preconditionFailure("unknown fixture category \(allocation.categoryID)")
                }
                precondition(allocation.minor > 0, "fixture \(txn.id): allocation must be positive")
                let key = CategoryKey(currency: account.currency, categoryID: category.id)
                var accumulator = categoryAccumulators[key] ?? CategoryAccumulator()
                if txn.kind == "退款" {
                    accumulator.refund += allocation.minor
                } else if category.direction == "收入" {
                    accumulator.income += allocation.minor
                } else {
                    accumulator.expense += allocation.minor
                }
                accumulator.count += 1
                categoryAccumulators[key] = accumulator
            }
        }
        var categoryRows: [LedgerXLSXCategorySummaryRow] = []
        for currency in currencyOrder {
            for category in categories {
                let key = CategoryKey(currency: currency, categoryID: category.id)
                guard let accumulator = categoryAccumulators[key] else { continue }
                categoryRows.append(
                    LedgerXLSXCategorySummaryRow(
                        currencyCode: currency,
                        currencyExponent: currencyExponents[currency] ?? 2,
                        categoryName: category.name,
                        direction: category.direction,
                        incomeMinor: accumulator.income,
                        expenseMinor: accumulator.expense,
                        refundMinor: accumulator.refund,
                        entryCount: accumulator.count
                    )
                )
            }
        }

        return LedgerXLSXExport(
            meta: meta,
            transactions: transactionRows,
            movements: movementRows,
            currencySummaries: currencyRows,
            categorySummaries: categoryRows
        )
    }

    private static func targetAccountFor(_ txn: Txn, _ accountByID: [String: Account]) -> Account? {
        txn.targetAccountID.flatMap { accountByID[$0] }
    }

    private static func orderedUnique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values where seen.insert(value).inserted {
            result.append(value)
        }
        return result
    }

    private static func date(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let value = formatter.date(from: iso) else {
            preconditionFailure("invalid fixture date: \(iso)")
        }
        return value
    }
}
