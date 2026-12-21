//  LedgerXLSXExporter.swift
//  Ledger — four-sheet Ledger export built on XLSXWriter.
//
//  Self-contained: Foundation + XLSXWriter (same directory). Intended integration target:
//      Packages/LedgerCore/Sources/LedgerCore/Export/LedgerXLSXExporter.swift
//
//  The exporter is a pure mapping layer. It does NOT recompute Ledger balances or
//  summaries: LedgerCore's shared report projection must supply the four row lists so
//  Excel, PDF, CSV and on-screen reports all derive from the same business definitions
//  (PRD §20.4). `SampleFixture.swift` is fixture-only code showing one consistent set
//  of inputs.
//
//  Sheets (fixed order and names)
//  ------------------------------
//  1. 账单明细          one row per logical transaction
//  2. 账户资金变动      one row per account posting (a transfer has two rows)
//  3. 分币种收支汇总    one row per currency, never a mixed-currency total
//  4. 分类汇总          one row per (currency, category); refunds offset the expense
//
//  Numeric amount policy
//  ---------------------
//  Every amount is exported twice:
//      * numeric column: signed Int64 in currency minor units, written only when
//        |value| <= 9007199254740991 (2^53 - 1), Excel's exact-integer limit;
//      * exact text column: canonical decimal major-unit string, e.g. 1234 -> "12.34"
//        using the currency exponent (CNY 2, JPY 0, KWD 3, ...).
//  When a value exceeds the safe integer range the numeric cell is left blank (styled),
//  the exact text column still carries the value and 数值状态 says 超限，仅精确文本.
//  The writer rejects any numeric cell outside the limit, so an out-of-range amount can
//  never be silently rounded or truncated.
//
//  Text safety
//  -----------
//  All user-controlled text is written as inline strings (XLSXWriter.cellText), so
//  leading = + - @ or tab never becomes a formula and the original spelling is kept
//  byte-for-byte (apart from XML-invalid controls and CR normalisation, documented in
//  XLSXWriter.swift). No cell content is prefixed with an apostrophe or zero-width char.

import Foundation

// MARK: - Errors

public enum LedgerXLSXExportError: Error, Equatable, CustomStringConvertible, Sendable {
    case invalidReportingTimeZone(String)
    case invalidCurrencyExponent(currencyCode: String, exponent: Int)
    case negativeAggregate(currencyCode: String, field: String, value: Int64)
    case amountOverflow(currencyCode: String, field: String)
    case invalidCount(currencyCode: String, field: String, value: Int64)
    case missingTargetCurrencyExponent(transactionID: String)
    case inconsistentAggregate(currencyCode: String, field: String, declared: Int64, expected: Int64)
    case invalidCategoryLevel(currencyCode: String, categoryName: String, level: Int)
    case missingParentCategoryName(currencyCode: String, categoryName: String)

    public var description: String {
        switch self {
        case .invalidReportingTimeZone(let identifier):
            return "Unknown reporting time zone identifier '\(identifier)'."
        case .invalidCurrencyExponent(let currencyCode, let exponent):
            return "Currency '\(currencyCode)' has unsupported minor-unit exponent \(exponent); expected 0...6."
        case .negativeAggregate(let currencyCode, let field, let value):
            return "Currency '\(currencyCode)' field '\(field)' must not be negative (got \(value))."
        case .amountOverflow(let currencyCode, let field):
            return "Currency '\(currencyCode)' field '\(field)' overflowed Int64 while computing net income."
        case .invalidCount(let currencyCode, let field, let value):
            return "Currency '\(currencyCode)' count field '\(field)' is invalid (\(value)); expected 0...\(XLSXWriter.safeIntegerLimit)."
        case .missingTargetCurrencyExponent(let transactionID):
            return "Transaction '\(transactionID)' has a target amount but no target currency exponent."
        case .inconsistentAggregate(let currencyCode, let field, let declared, let expected):
            return "Currency '\(currencyCode)' field '\(field)' is inconsistent: declared \(declared), expected \(expected)."
        case .invalidCategoryLevel(let currencyCode, let categoryName, let level):
            return "Currency '\(currencyCode)' category '\(categoryName)' has invalid level \(level); expected 1 or 2."
        case .missingParentCategoryName(let currencyCode, let categoryName):
            return "Currency '\(currencyCode)' level-2 category '\(categoryName)' is missing its parent category name."
        }
    }
}

// MARK: - Exact decimal text for Int64 minor units

/// Converts Int64 minor units to a canonical, locale-independent decimal string without
/// ever going through BinaryFloatingPoint. Handles Int64.min via `magnitude`.
public enum LedgerAmountText {
    /// Currencies in scope need at most 3 minor-unit digits (PRD §5.1); 6 leaves room.
    public static let exporterSupportedExponents = 0...6

    /// Canonical major-unit text: 1234 / 2 -> "12.34", -1234 / 2 -> "-12.34",
    /// 100 / 0 -> "100", 10123 / 3 -> "10.123", 5 / 3 -> "0.005", 0 / 2 -> "0.00".
    ///
    /// - Parameter exponent: number of minor-unit digits; must be within 0...18.
    ///   The exporter validates 0...6 before calling this helper.
    public static func string(fromMinor minor: Int64, exponent: Int) -> String {
        precondition((0...18).contains(exponent), "currency exponent must be within 0...18")
        let magnitude = minor.magnitude
        let sign = minor < 0 ? "-" : ""
        guard exponent > 0 else { return sign + String(magnitude) }

        var divisor: UInt64 = 1
        for _ in 0..<exponent { divisor *= 10 }
        let whole = magnitude / divisor
        let fraction = magnitude % divisor
        var fractionText = String(fraction)
        if fractionText.count < exponent {
            fractionText = String(repeating: "0", count: exponent - fractionText.count) + fractionText
        }
        return sign + String(whole) + "." + fractionText
    }

    /// True when `minor` can be stored as an Excel numeric cell without losing precision.
    public static func isSafeNumeric(_ minor: Int64) -> Bool {
        minor.magnitude <= UInt64(XLSXWriter.safeIntegerLimit)
    }
}

// MARK: - Export DTOs (filled from LedgerCore's shared report projection)

/// File-level metadata: title, human-readable scope/filter summary, report time zone.
public struct LedgerXLSXExportMeta: Sendable {
    /// e.g. "Ledger 账单导出｜2026年11月"
    public var reportTitle: String
    /// e.g. "账期 2026-11-01 00:00 至 2026-12-01 00:00（Asia/Shanghai）；筛选：全部账户、全部币种、全部分类、全部类型"
    public var scopeDescription: String
    /// IANA identifier used for every 发生时间 string in the workbook (PRD §5.2).
    public var reportingTimeZoneIdentifier: String
    /// Also written as docProps created/modified and the ZIP timestamps.
    public var generatedAt: Date
    public var creator: String

    public init(
        reportTitle: String,
        scopeDescription: String,
        reportingTimeZoneIdentifier: String,
        generatedAt: Date,
        creator: String = "Ledger"
    ) {
        self.reportTitle = reportTitle
        self.scopeDescription = scopeDescription
        self.reportingTimeZoneIdentifier = reportingTimeZoneIdentifier
        self.generatedAt = generatedAt
        self.creator = creator
    }
}

/// One row of 账单明细. `amountMinor` is signed from the primary account's perspective
/// (money in positive, money out negative). `targetAmountMinor`, when present, is the
/// receiving side of a transfer in its own currency (positive magnitude).
public struct LedgerXLSXTransactionRow: Sendable {
    public var id: String
    public var occurredAt: Date
    /// Localised type label: 支出 / 收入 / 转账 / 退款 / 余额调整 / ...
    public var kind: String
    public var accountID: String
    public var accountName: String
    public var currencyCode: String
    public var currencyExponent: Int
    public var amountMinor: Int64
    public var targetAccountID: String?
    public var targetAccountName: String?
    public var targetCurrencyCode: String?
    public var targetAmountMinor: Int64?
    public var targetCurrencyExponent: Int?
    /// Human-readable allocation breakdown, e.g. "餐饮 36.00；日用 24.00".
    public var categoryDetail: String?
    public var tags: [String]
    public var counterparty: String?
    public var note: String?
    public var linkedTransactionID: String?

    public init(
        id: String,
        occurredAt: Date,
        kind: String,
        accountID: String,
        accountName: String,
        currencyCode: String,
        currencyExponent: Int,
        amountMinor: Int64,
        targetAccountID: String? = nil,
        targetAccountName: String? = nil,
        targetCurrencyCode: String? = nil,
        targetAmountMinor: Int64? = nil,
        targetCurrencyExponent: Int? = nil,
        categoryDetail: String? = nil,
        tags: [String] = [],
        counterparty: String? = nil,
        note: String? = nil,
        linkedTransactionID: String? = nil
    ) {
        self.id = id
        self.occurredAt = occurredAt
        self.kind = kind
        self.accountID = accountID
        self.accountName = accountName
        self.currencyCode = currencyCode
        self.currencyExponent = currencyExponent
        self.amountMinor = amountMinor
        self.targetAccountID = targetAccountID
        self.targetAccountName = targetAccountName
        self.targetCurrencyCode = targetCurrencyCode
        self.targetAmountMinor = targetAmountMinor
        self.targetCurrencyExponent = targetCurrencyExponent
        self.categoryDetail = categoryDetail
        self.tags = tags
        self.counterparty = counterparty
        self.note = note
        self.linkedTransactionID = linkedTransactionID
    }
}

/// One row of 账户资金变动: one signed posting (transfer = separate source and target rows).
public struct LedgerXLSXAccountMovementRow: Sendable {
    public var transactionID: String
    public var occurredAt: Date
    public var transactionKind: String
    public var accountID: String
    public var accountName: String
    public var currencyCode: String
    public var currencyExponent: Int
    /// Signed change to this account in minor units: inflow positive, outflow negative.
    public var amountMinor: Int64
    /// e.g. "支出 · 餐饮", "转出 → 微信零钱", "转入 ← 招商银行储蓄卡（CNY）", "退款 · 购物".
    public var role: String
    public var note: String?

    public init(
        transactionID: String,
        occurredAt: Date,
        transactionKind: String,
        accountID: String,
        accountName: String,
        currencyCode: String,
        currencyExponent: Int,
        amountMinor: Int64,
        role: String,
        note: String? = nil
    ) {
        self.transactionID = transactionID
        self.occurredAt = occurredAt
        self.transactionKind = transactionKind
        self.accountID = accountID
        self.accountName = accountName
        self.currencyCode = currencyCode
        self.currencyExponent = currencyExponent
        self.amountMinor = amountMinor
        self.role = role
        self.note = note
    }
}

/// One row of 分币种收支汇总: one currency per row, never a mixed-currency total.
///
/// All seven amounts use the shared `CashFlowOverview` / `CurrencyFlowSummary` definitions
/// (derived from allocations only; transfers, balance adjustments, shared-settlement
/// principals and the other participants' shares never contribute):
///   * `grossIncomeMinor`     总收入 = positive income allocations
///   * `incomeReversalMinor`  收入冲回 = absolute value of negative income allocations
///   * `netIncomeMinor`       净收入 = 总收入 − 收入冲回 (may be negative)
///   * `grossExpenseMinor`    总支出 = positive expense allocations
///   * `refundMinor`          退款 = absolute value of negative expense allocations
///   * `netExpenseMinor`      净支出 = 总支出 − 退款 (may be negative)
///   * `balanceMinor`         结余 = 净收入 − 净支出 (may be negative)
/// `transactionCount` counts distinct transactions with at least one allocation in this
/// currency (the shared statistics definition, including refund/reversal transactions).
///
/// The exporter validates non-negativity, overflow and internal consistency of these
/// fields; it never silently rewrites a declared net amount.
public struct LedgerXLSXCurrencySummaryRow: Sendable {
    public var currencyCode: String
    public var currencyExponent: Int
    public var grossIncomeMinor: Int64
    public var incomeReversalMinor: Int64
    public var netIncomeMinor: Int64
    public var grossExpenseMinor: Int64
    public var refundMinor: Int64
    public var netExpenseMinor: Int64
    public var balanceMinor: Int64
    public var transactionCount: Int64

    public init(
        currencyCode: String,
        currencyExponent: Int,
        grossIncomeMinor: Int64,
        incomeReversalMinor: Int64,
        netIncomeMinor: Int64,
        grossExpenseMinor: Int64,
        refundMinor: Int64,
        netExpenseMinor: Int64,
        balanceMinor: Int64,
        transactionCount: Int64
    ) {
        self.currencyCode = currencyCode
        self.currencyExponent = currencyExponent
        self.grossIncomeMinor = grossIncomeMinor
        self.incomeReversalMinor = incomeReversalMinor
        self.netIncomeMinor = netIncomeMinor
        self.grossExpenseMinor = grossExpenseMinor
        self.refundMinor = refundMinor
        self.netExpenseMinor = netExpenseMinor
        self.balanceMinor = balanceMinor
        self.transactionCount = transactionCount
    }
}

/// One row of 分类汇总: one (currency, category node) per row, for both levels.
///
/// `direction` is the category's fixed direction. The four gross/offset fields are positive
/// magnitudes and are only meaningful for the matching direction:
///   * income category: `grossIncomeMinor` = positive income allocations,
///     `incomeReversalMinor` = absolute value of negative income allocations.
///   * expense category: `grossExpenseMinor` = positive expense allocations,
///     `refundMinor` = absolute value of negative expense allocations.
/// The opposite-direction fields must be zero.
///
/// `netMinor` is the signed P&L effect of the row:
///   income:  grossIncome − incomeReversal
///   expense: −(grossExpense − refund)
/// so the sum over level-1 rows equals the currency summary's 结余 (`balanceMinor`).
///
/// `level` is 1 or 2. A level-1 row includes direct allocations on the parent plus all of its
/// level-2 children; a level-2 row contains only its own allocations. Do not sum both levels
/// together. `allocationCount` counts allocation lines (a split expense contributes one per
/// category; refund/reversal lines are counted too).
public struct LedgerXLSXCategorySummaryRow: Sendable {
    public var currencyCode: String
    public var currencyExponent: Int
    public var categoryName: String
    /// 收入 or 支出 (the category's fixed direction).
    public var direction: CategoryDirection
    /// 1 = 一级分类, 2 = 二级分类.
    public var level: Int
    /// Parent category name for level-2 rows; nil for level-1 rows.
    public var parentCategoryName: String?
    public var grossIncomeMinor: Int64
    public var incomeReversalMinor: Int64
    public var grossExpenseMinor: Int64
    public var refundMinor: Int64
    public var netMinor: Int64
    public var allocationCount: Int64

    public init(
        currencyCode: String,
        currencyExponent: Int,
        categoryName: String,
        direction: CategoryDirection,
        level: Int,
        parentCategoryName: String? = nil,
        grossIncomeMinor: Int64 = 0,
        incomeReversalMinor: Int64 = 0,
        grossExpenseMinor: Int64 = 0,
        refundMinor: Int64 = 0,
        netMinor: Int64,
        allocationCount: Int64
    ) {
        self.currencyCode = currencyCode
        self.currencyExponent = currencyExponent
        self.categoryName = categoryName
        self.direction = direction
        self.level = level
        self.parentCategoryName = parentCategoryName
        self.grossIncomeMinor = grossIncomeMinor
        self.incomeReversalMinor = incomeReversalMinor
        self.grossExpenseMinor = grossExpenseMinor
        self.refundMinor = refundMinor
        self.netMinor = netMinor
        self.allocationCount = allocationCount
    }
}

/// Everything the exporter needs. Each array maps 1:1 to one sheet, already filtered and
/// aggregated by LedgerCore's shared report projection. Empty arrays are valid and
/// produce header-only sheets.
public struct LedgerXLSXExport: Sendable {
    public var meta: LedgerXLSXExportMeta
    public var transactions: [LedgerXLSXTransactionRow]
    public var movements: [LedgerXLSXAccountMovementRow]
    public var currencySummaries: [LedgerXLSXCurrencySummaryRow]
    public var categorySummaries: [LedgerXLSXCategorySummaryRow]

    public init(
        meta: LedgerXLSXExportMeta,
        transactions: [LedgerXLSXTransactionRow] = [],
        movements: [LedgerXLSXAccountMovementRow] = [],
        currencySummaries: [LedgerXLSXCurrencySummaryRow] = [],
        categorySummaries: [LedgerXLSXCategorySummaryRow] = []
    ) {
        self.meta = meta
        self.transactions = transactions
        self.movements = movements
        self.currencySummaries = currencySummaries
        self.categorySummaries = categorySummaries
    }
}

// MARK: - Exporter

public enum LedgerXLSXExporter {
    public static let transactionSheetName = "账单明细"
    public static let movementSheetName = "账户资金变动"
    public static let currencySummarySheetName = "分币种收支汇总"
    public static let categorySummarySheetName = "分类汇总"

    public static let numericStatusOK = "正常"
    public static let numericStatusOverflow = "超限，仅精确文本"

    /// Serialises the export to .xlsx bytes. Pure and synchronous; run it off the main
    /// actor (e.g. `Task.detached` or a background actor) for large exports.
    public static func data(for export: LedgerXLSXExport) throws -> Data {
        try XLSXWriter.write(workbook(for: export))
    }

    /// Convenience: writes atomically to a caller-owned URL.
    public static func write(_ export: LedgerXLSXExport, to url: URL) throws {
        try data(for: export).write(to: url, options: .atomic)
    }

    /// Builds the four-sheet workbook without serialising it.
    public static func workbook(for export: LedgerXLSXExport) throws -> XLSXWorkbook {
        guard let timeZone = TimeZone(identifier: export.meta.reportingTimeZoneIdentifier) else {
            throw LedgerXLSXExportError.invalidReportingTimeZone(export.meta.reportingTimeZoneIdentifier)
        }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]

        func dateText(_ date: Date) -> String { formatter.string(from: date) }
        func textCell(_ value: String?) -> XLSXCell {
            guard let value, !value.isEmpty else { return .blank(style: .body) }
            return .text(value)
        }
        func statusCell(_ isSafe: Bool) -> XLSXCell {
            XLSXCell.text(
                isSafe ? numericStatusOK : numericStatusOverflow,
                style: isSafe ? .body : .warning
            )
        }
        func validateExponent(_ exponent: Int, currencyCode: String) throws {
            guard LedgerAmountText.exporterSupportedExponents.contains(exponent) else {
                throw LedgerXLSXExportError.invalidCurrencyExponent(currencyCode: currencyCode, exponent: exponent)
            }
        }
        func amountCells(
            _ minor: Int64,
            exponent: Int,
            numericStyle: XLSXCellStyle
        ) -> (numeric: XLSXCell, exact: XLSXCell, safe: Bool) {
            let safe = LedgerAmountText.isSafeNumeric(minor)
            let numeric: XLSXCell = safe ? .integer(minor, style: numericStyle) : .blank(style: numericStyle)
            let exact = XLSXCell.text(LedgerAmountText.string(fromMinor: minor, exponent: exponent))
            return (numeric, exact, safe)
        }

        // MARK: 账单明细

        let transactionColumns: [XLSXColumn] = [
            XLSXColumn("交易ID", width: 38),
            XLSXColumn("发生时间(ISO 8601)", width: 25),
            XLSXColumn("类型", width: 10),
            XLSXColumn("账户ID", width: 38),
            XLSXColumn("账户名称", width: 18),
            XLSXColumn("币种", width: 7),
            XLSXColumn("金额(数值,最小单位)", width: 21),
            XLSXColumn("金额(精确,原币)", width: 17),
            XLSXColumn("目标账户ID", width: 38),
            XLSXColumn("目标账户名称", width: 18),
            XLSXColumn("目标币种", width: 9),
            XLSXColumn("目标金额(数值,最小单位)", width: 25),
            XLSXColumn("目标金额(精确,原币)", width: 21),
            XLSXColumn("分类明细", width: 30),
            XLSXColumn("标签", width: 24),
            XLSXColumn("商家/交易对象", width: 20),
            XLSXColumn("备注", width: 46),
            XLSXColumn("关联ID", width: 38),
            XLSXColumn("数值状态", width: 24),
        ]

        let transactionRows: [[XLSXCell]] = try export.transactions.map { transaction in
            try validateExponent(transaction.currencyExponent, currencyCode: transaction.currencyCode)
            let primary = amountCells(
                transaction.amountMinor,
                exponent: transaction.currencyExponent,
                numericStyle: .signedInteger
            )

            var targetNumeric = XLSXCell.blank(style: .signedInteger)
            var targetExact = XLSXCell.blank(style: .body)
            var targetSafe = true
            if let targetMinor = transaction.targetAmountMinor {
                guard let targetExponent = transaction.targetCurrencyExponent else {
                    throw LedgerXLSXExportError.missingTargetCurrencyExponent(transactionID: transaction.id)
                }
                try validateExponent(targetExponent, currencyCode: transaction.targetCurrencyCode ?? "")
                let target = amountCells(targetMinor, exponent: targetExponent, numericStyle: .signedInteger)
                targetNumeric = target.numeric
                targetExact = target.exact
                targetSafe = target.safe
            }

            return [
                textCell(transaction.id),
                textCell(dateText(transaction.occurredAt)),
                textCell(transaction.kind),
                textCell(transaction.accountID),
                textCell(transaction.accountName),
                textCell(transaction.currencyCode),
                primary.numeric,
                primary.exact,
                textCell(transaction.targetAccountID),
                textCell(transaction.targetAccountName),
                textCell(transaction.targetCurrencyCode),
                targetNumeric,
                targetExact,
                textCell(transaction.categoryDetail),
                textCell(transaction.tags.joined(separator: ", ")),
                textCell(transaction.counterparty),
                textCell(transaction.note),
                textCell(transaction.linkedTransactionID),
                statusCell(primary.safe && targetSafe),
            ]
        }

        // MARK: 账户资金变动

        let movementColumns: [XLSXColumn] = [
            XLSXColumn("交易ID", width: 38),
            XLSXColumn("发生时间(ISO 8601)", width: 25),
            XLSXColumn("交易类型", width: 10),
            XLSXColumn("账户ID", width: 38),
            XLSXColumn("账户名称", width: 18),
            XLSXColumn("币种", width: 7),
            XLSXColumn("资金变动(数值,最小单位)", width: 24),
            XLSXColumn("资金变动(精确,原币)", width: 20),
            XLSXColumn("方向", width: 8),
            XLSXColumn("业务角色", width: 30),
            XLSXColumn("备注", width: 46),
            XLSXColumn("数值状态", width: 24),
        ]

        let movementRows: [[XLSXCell]] = try export.movements.map { movement in
            try validateExponent(movement.currencyExponent, currencyCode: movement.currencyCode)
            let amount = amountCells(
                movement.amountMinor,
                exponent: movement.currencyExponent,
                numericStyle: .signedInteger
            )
            let direction: String
            if movement.amountMinor < 0 {
                direction = "流出"
            } else if movement.amountMinor > 0 {
                direction = "流入"
            } else {
                direction = "无变动"
            }
            return [
                textCell(movement.transactionID),
                textCell(dateText(movement.occurredAt)),
                textCell(movement.transactionKind),
                textCell(movement.accountID),
                textCell(movement.accountName),
                textCell(movement.currencyCode),
                amount.numeric,
                amount.exact,
                textCell(direction),
                textCell(movement.role),
                textCell(movement.note),
                statusCell(amount.safe),
            ]
        }

        // MARK: 分币种收支汇总

        let currencyColumns: [XLSXColumn] = [
            XLSXColumn("币种", width: 8),
            XLSXColumn("收入(数值,最小单位)", width: 21),
            XLSXColumn("收入(精确)", width: 15),
            XLSXColumn("收入冲回(数值,最小单位)", width: 25),
            XLSXColumn("收入冲回(精确)", width: 17),
            XLSXColumn("净收入(数值,最小单位)", width: 23),
            XLSXColumn("净收入(精确)", width: 17),
            XLSXColumn("支出(数值,最小单位)", width: 21),
            XLSXColumn("支出(精确)", width: 15),
            XLSXColumn("退款冲减(数值,最小单位)", width: 25),
            XLSXColumn("退款冲减(精确)", width: 17),
            XLSXColumn("净支出(数值,最小单位)", width: 23),
            XLSXColumn("净支出(精确)", width: 17),
            XLSXColumn("结余(数值,最小单位)", width: 23),
            XLSXColumn("结余(精确)", width: 17),
            XLSXColumn("收支笔数", width: 10),
            XLSXColumn("数值状态", width: 24),
        ]

        let currencyRows: [[XLSXCell]] = try export.currencySummaries.map { summary in
            try validateExponent(summary.currencyExponent, currencyCode: summary.currencyCode)
            let grossIncome = try checkedNonNegative(
                summary.grossIncomeMinor, currencyCode: summary.currencyCode, field: "收入"
            )
            let reversal = try checkedNonNegative(
                summary.incomeReversalMinor, currencyCode: summary.currencyCode, field: "收入冲回"
            )
            let grossExpense = try checkedNonNegative(
                summary.grossExpenseMinor, currencyCode: summary.currencyCode, field: "支出"
            )
            let refund = try checkedNonNegative(
                summary.refundMinor, currencyCode: summary.currencyCode, field: "退款冲减"
            )
            let expectedNetIncome = try checkedSubtract(
                grossIncome, reversal, currencyCode: summary.currencyCode, field: "净收入"
            )
            try validateConsistency(
                declared: summary.netIncomeMinor,
                expected: expectedNetIncome,
                currencyCode: summary.currencyCode,
                field: "净收入"
            )
            let expectedNetExpense = try checkedSubtract(
                grossExpense, refund, currencyCode: summary.currencyCode, field: "净支出"
            )
            try validateConsistency(
                declared: summary.netExpenseMinor,
                expected: expectedNetExpense,
                currencyCode: summary.currencyCode,
                field: "净支出"
            )
            let expectedBalance = try checkedSubtract(
                expectedNetIncome, expectedNetExpense, currencyCode: summary.currencyCode, field: "结余"
            )
            try validateConsistency(
                declared: summary.balanceMinor,
                expected: expectedBalance,
                currencyCode: summary.currencyCode,
                field: "结余"
            )
            let count = try validatedCount(
                summary.transactionCount,
                currencyCode: summary.currencyCode,
                field: "收支笔数"
            )
            let income = amountCells(grossIncome, exponent: summary.currencyExponent, numericStyle: .integer)
            let reversalCells = amountCells(reversal, exponent: summary.currencyExponent, numericStyle: .integer)
            let netIncome = amountCells(expectedNetIncome, exponent: summary.currencyExponent, numericStyle: .signedInteger)
            let expense = amountCells(grossExpense, exponent: summary.currencyExponent, numericStyle: .integer)
            let refundCells = amountCells(refund, exponent: summary.currencyExponent, numericStyle: .integer)
            let netExpense = amountCells(expectedNetExpense, exponent: summary.currencyExponent, numericStyle: .signedInteger)
            let balance = amountCells(expectedBalance, exponent: summary.currencyExponent, numericStyle: .signedInteger)
            let safe = income.safe && reversalCells.safe && netIncome.safe
                && expense.safe && refundCells.safe && netExpense.safe && balance.safe
            return [
                textCell(summary.currencyCode),
                income.numeric,
                income.exact,
                reversalCells.numeric,
                reversalCells.exact,
                netIncome.numeric,
                netIncome.exact,
                expense.numeric,
                expense.exact,
                refundCells.numeric,
                refundCells.exact,
                netExpense.numeric,
                netExpense.exact,
                balance.numeric,
                balance.exact,
                XLSXCell.integer(count, style: .count),
                statusCell(safe),
            ]
        }

        // MARK: 分类汇总

        let categoryColumns: [XLSXColumn] = [
            XLSXColumn("币种", width: 8),
            XLSXColumn("分类", width: 18),
            XLSXColumn("分类方向", width: 10),
            XLSXColumn("分类层级", width: 10),
            XLSXColumn("父分类", width: 16),
            XLSXColumn("收入(数值,最小单位)", width: 21),
            XLSXColumn("收入(精确)", width: 15),
            XLSXColumn("收入冲回(数值,最小单位)", width: 25),
            XLSXColumn("收入冲回(精确)", width: 17),
            XLSXColumn("支出(数值,最小单位)", width: 21),
            XLSXColumn("支出(精确)", width: 15),
            XLSXColumn("退款冲减(数值,最小单位)", width: 25),
            XLSXColumn("退款冲减(精确)", width: 17),
            XLSXColumn("净额(数值,最小单位)", width: 23),
            XLSXColumn("净额(精确)", width: 17),
            XLSXColumn("明细笔数(一级含子类)", width: 20),
            XLSXColumn("数值状态", width: 24),
        ]

        let categoryRows: [[XLSXCell]] = try export.categorySummaries.map { summary in
            try validateExponent(summary.currencyExponent, currencyCode: summary.currencyCode)
            guard summary.level == 1 || summary.level == 2 else {
                throw LedgerXLSXExportError.invalidCategoryLevel(
                    currencyCode: summary.currencyCode,
                    categoryName: summary.categoryName,
                    level: summary.level
                )
            }
            if summary.level == 2,
               (summary.parentCategoryName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw LedgerXLSXExportError.missingParentCategoryName(
                    currencyCode: summary.currencyCode,
                    categoryName: summary.categoryName
                )
            }
            let grossIncome = try checkedNonNegative(
                summary.grossIncomeMinor, currencyCode: summary.currencyCode, field: "收入"
            )
            let reversal = try checkedNonNegative(
                summary.incomeReversalMinor, currencyCode: summary.currencyCode, field: "收入冲回"
            )
            let grossExpense = try checkedNonNegative(
                summary.grossExpenseMinor, currencyCode: summary.currencyCode, field: "支出"
            )
            let refund = try checkedNonNegative(
                summary.refundMinor, currencyCode: summary.currencyCode, field: "退款冲减"
            )
            let expectedNet: Int64
            switch summary.direction {
            case .income:
                guard grossExpense == 0, refund == 0 else {
                    throw LedgerXLSXExportError.inconsistentAggregate(
                        currencyCode: summary.currencyCode,
                        field: "分类汇总(\(summary.categoryName)) 收入方向的支出/退款",
                        declared: grossExpense == 0 ? refund : grossExpense,
                        expected: 0
                    )
                }
                expectedNet = try checkedSubtract(
                    grossIncome, reversal, currencyCode: summary.currencyCode, field: "净额"
                )
            case .expense:
                guard grossIncome == 0, reversal == 0 else {
                    throw LedgerXLSXExportError.inconsistentAggregate(
                        currencyCode: summary.currencyCode,
                        field: "分类汇总(\(summary.categoryName)) 支出方向的收入/收入冲回",
                        declared: grossIncome == 0 ? reversal : grossIncome,
                        expected: 0
                    )
                }
                let netExpense = try checkedSubtract(
                    grossExpense, refund, currencyCode: summary.currencyCode, field: "净额"
                )
                let (negated, overflow) = Int64(0).subtractingReportingOverflow(netExpense)
                guard !overflow else {
                    throw LedgerXLSXExportError.amountOverflow(currencyCode: summary.currencyCode, field: "净额")
                }
                expectedNet = negated
            }
            try validateConsistency(
                declared: summary.netMinor,
                expected: expectedNet,
                currencyCode: summary.currencyCode,
                field: "分类汇总(\(summary.categoryName)) 净额"
            )
            let count = try validatedCount(
                summary.allocationCount,
                currencyCode: summary.currencyCode,
                field: "明细笔数"
            )
            let income = amountCells(grossIncome, exponent: summary.currencyExponent, numericStyle: .integer)
            let reversalCells = amountCells(reversal, exponent: summary.currencyExponent, numericStyle: .integer)
            let expense = amountCells(grossExpense, exponent: summary.currencyExponent, numericStyle: .integer)
            let refundCells = amountCells(refund, exponent: summary.currencyExponent, numericStyle: .integer)
            let netCells = amountCells(expectedNet, exponent: summary.currencyExponent, numericStyle: .signedInteger)
            let safe = income.safe && reversalCells.safe && expense.safe && refundCells.safe && netCells.safe
            return [
                textCell(summary.currencyCode),
                textCell(summary.categoryName),
                textCell(summary.direction.title),
                textCell(summary.level == 1 ? "一级" : "二级"),
                textCell(summary.parentCategoryName),
                income.numeric,
                income.exact,
                reversalCells.numeric,
                reversalCells.exact,
                expense.numeric,
                expense.exact,
                refundCells.numeric,
                refundCells.exact,
                netCells.numeric,
                netCells.exact,
                XLSXCell.integer(count, style: .count),
                statusCell(safe),
            ]
        }

        let sheets: [XLSXSheet] = [
            XLSXSheet(name: transactionSheetName, columns: transactionColumns, rows: transactionRows),
            XLSXSheet(name: movementSheetName, columns: movementColumns, rows: movementRows),
            XLSXSheet(name: currencySummarySheetName, columns: currencyColumns, rows: currencyRows),
            XLSXSheet(name: categorySummarySheetName, columns: categoryColumns, rows: categoryRows),
        ]

        let utcFormatter = ISO8601DateFormatter()
        utcFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        utcFormatter.formatOptions = [.withInternetDateTime]
        let generatedUTC = utcFormatter.string(from: export.meta.generatedAt)
        let properties = XLSXDocumentProperties(
            title: export.meta.reportTitle,
            subject: "导出范围与筛选：\(export.meta.scopeDescription)",
            description: "由 Ledger 在本机生成，含敏感财务信息，请妥善保管。金额数值列为币种最小单位整数（安全整数范围 ±\(XLSXWriter.safeIntegerLimit)）；金额精确列为规范十进制文本；数值列留空时以精确列为准。生成时间（UTC）：\(generatedUTC)。",
            creator: export.meta.creator,
            keywords: "Ledger, 账单导出, XLSX",
            createdAt: export.meta.generatedAt
        )
        return XLSXWorkbook(properties: properties, sheets: sheets)
    }

    // MARK: Arithmetic helpers (overflow-checked)

    private static func checkedNonNegative(_ value: Int64, currencyCode: String, field: String) throws -> Int64 {
        guard value >= 0 else {
            throw LedgerXLSXExportError.negativeAggregate(currencyCode: currencyCode, field: field, value: value)
        }
        return value
    }

    private static func checkedSubtract(
        _ lhs: Int64,
        _ rhs: Int64,
        currencyCode: String,
        field: String
    ) throws -> Int64 {
        let (value, overflow) = lhs.subtractingReportingOverflow(rhs)
        guard !overflow else {
            throw LedgerXLSXExportError.amountOverflow(currencyCode: currencyCode, field: field)
        }
        return value
    }

    private static func validateConsistency(
        declared: Int64,
        expected: Int64,
        currencyCode: String,
        field: String
    ) throws {
        guard declared == expected else {
            throw LedgerXLSXExportError.inconsistentAggregate(
                currencyCode: currencyCode,
                field: field,
                declared: declared,
                expected: expected
            )
        }
    }

    private static func validatedCount(_ value: Int64, currencyCode: String, field: String) throws -> Int64 {
        guard value >= 0, value.magnitude <= UInt64(XLSXWriter.safeIntegerLimit) else {
            throw LedgerXLSXExportError.invalidCount(currencyCode: currencyCode, field: field, value: value)
        }
        return value
    }
}
