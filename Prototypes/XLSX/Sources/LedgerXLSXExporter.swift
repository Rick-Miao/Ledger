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

/// One row of 分币种收支汇总. `expenseMinor` and `refundMinor` are positive magnitudes.
/// `net = income - expense + refund` (negative = net expense); transfers and balance
/// adjustments never contribute. `transactionCount` counts income/expense/refund events.
public struct LedgerXLSXCurrencySummaryRow: Sendable {
    public var currencyCode: String
    public var currencyExponent: Int
    public var incomeMinor: Int64
    public var expenseMinor: Int64
    public var refundMinor: Int64
    public var transactionCount: Int64

    public init(
        currencyCode: String,
        currencyExponent: Int,
        incomeMinor: Int64,
        expenseMinor: Int64,
        refundMinor: Int64,
        transactionCount: Int64
    ) {
        self.currencyCode = currencyCode
        self.currencyExponent = currencyExponent
        self.incomeMinor = incomeMinor
        self.expenseMinor = expenseMinor
        self.refundMinor = refundMinor
        self.transactionCount = transactionCount
    }
}

/// One row of 分类汇总. `expenseMinor` and `refundMinor` are positive magnitudes;
/// `net = income - expense + refund` (negative = net expense). `entryCount` counts
/// allocation lines (a split expense contributes one line per category).
public struct LedgerXLSXCategorySummaryRow: Sendable {
    public var currencyCode: String
    public var currencyExponent: Int
    public var categoryName: String
    /// 收入 or 支出 (the category's fixed direction).
    public var direction: String
    public var incomeMinor: Int64
    public var expenseMinor: Int64
    public var refundMinor: Int64
    public var entryCount: Int64

    public init(
        currencyCode: String,
        currencyExponent: Int,
        categoryName: String,
        direction: String,
        incomeMinor: Int64,
        expenseMinor: Int64,
        refundMinor: Int64,
        entryCount: Int64
    ) {
        self.currencyCode = currencyCode
        self.currencyExponent = currencyExponent
        self.categoryName = categoryName
        self.direction = direction
        self.incomeMinor = incomeMinor
        self.expenseMinor = expenseMinor
        self.refundMinor = refundMinor
        self.entryCount = entryCount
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
            XLSXColumn("交易ID", width: 13),
            XLSXColumn("发生时间(ISO 8601)", width: 25),
            XLSXColumn("类型", width: 10),
            XLSXColumn("账户ID", width: 17),
            XLSXColumn("账户名称", width: 18),
            XLSXColumn("币种", width: 7),
            XLSXColumn("金额(数值,最小单位)", width: 21),
            XLSXColumn("金额(精确,原币)", width: 17),
            XLSXColumn("目标账户ID", width: 17),
            XLSXColumn("目标账户名称", width: 18),
            XLSXColumn("目标币种", width: 9),
            XLSXColumn("目标金额(数值,最小单位)", width: 25),
            XLSXColumn("目标金额(精确,原币)", width: 21),
            XLSXColumn("分类明细", width: 30),
            XLSXColumn("标签", width: 24),
            XLSXColumn("商家/交易对象", width: 20),
            XLSXColumn("备注", width: 46),
            XLSXColumn("关联ID", width: 13),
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
            XLSXColumn("交易ID", width: 13),
            XLSXColumn("发生时间(ISO 8601)", width: 25),
            XLSXColumn("交易类型", width: 10),
            XLSXColumn("账户ID", width: 17),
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
            XLSXColumn("支出(数值,最小单位)", width: 21),
            XLSXColumn("支出(精确)", width: 15),
            XLSXColumn("退款冲减(数值,最小单位)", width: 25),
            XLSXColumn("退款冲减(精确)", width: 17),
            XLSXColumn("净收支(数值,最小单位)", width: 23),
            XLSXColumn("净收支(精确)", width: 17),
            XLSXColumn("收支笔数", width: 10),
            XLSXColumn("数值状态", width: 24),
        ]

        let currencyRows: [[XLSXCell]] = try export.currencySummaries.map { summary in
            try validateExponent(summary.currencyExponent, currencyCode: summary.currencyCode)
            let net = try netMinor(
                income: summary.incomeMinor,
                expense: summary.expenseMinor,
                refund: summary.refundMinor,
                currencyCode: summary.currencyCode
            )
            let count = try validatedCount(
                summary.transactionCount,
                currencyCode: summary.currencyCode,
                field: "收支笔数"
            )
            let income = amountCells(summary.incomeMinor, exponent: summary.currencyExponent, numericStyle: .integer)
            let expense = amountCells(summary.expenseMinor, exponent: summary.currencyExponent, numericStyle: .integer)
            let refund = amountCells(summary.refundMinor, exponent: summary.currencyExponent, numericStyle: .integer)
            let netCells = amountCells(net, exponent: summary.currencyExponent, numericStyle: .signedInteger)
            let safe = income.safe && expense.safe && refund.safe && netCells.safe
            return [
                textCell(summary.currencyCode),
                income.numeric,
                income.exact,
                expense.numeric,
                expense.exact,
                refund.numeric,
                refund.exact,
                netCells.numeric,
                netCells.exact,
                XLSXCell.integer(count, style: .count),
                statusCell(safe),
            ]
        }

        // MARK: 分类汇总

        let categoryColumns: [XLSXColumn] = [
            XLSXColumn("币种", width: 8),
            XLSXColumn("分类", width: 16),
            XLSXColumn("分类方向", width: 10),
            XLSXColumn("收入(数值,最小单位)", width: 21),
            XLSXColumn("收入(精确)", width: 15),
            XLSXColumn("支出(数值,最小单位)", width: 21),
            XLSXColumn("支出(精确)", width: 15),
            XLSXColumn("退款冲减(数值,最小单位)", width: 25),
            XLSXColumn("退款冲减(精确)", width: 17),
            XLSXColumn("净收支(数值,最小单位)", width: 23),
            XLSXColumn("净收支(精确)", width: 17),
            XLSXColumn("明细笔数", width: 10),
            XLSXColumn("数值状态", width: 24),
        ]

        let categoryRows: [[XLSXCell]] = try export.categorySummaries.map { summary in
            try validateExponent(summary.currencyExponent, currencyCode: summary.currencyCode)
            let net = try netMinor(
                income: summary.incomeMinor,
                expense: summary.expenseMinor,
                refund: summary.refundMinor,
                currencyCode: summary.currencyCode
            )
            let count = try validatedCount(
                summary.entryCount,
                currencyCode: summary.currencyCode,
                field: "明细笔数"
            )
            let income = amountCells(summary.incomeMinor, exponent: summary.currencyExponent, numericStyle: .integer)
            let expense = amountCells(summary.expenseMinor, exponent: summary.currencyExponent, numericStyle: .integer)
            let refund = amountCells(summary.refundMinor, exponent: summary.currencyExponent, numericStyle: .integer)
            let netCells = amountCells(net, exponent: summary.currencyExponent, numericStyle: .signedInteger)
            let safe = income.safe && expense.safe && refund.safe && netCells.safe
            return [
                textCell(summary.currencyCode),
                textCell(summary.categoryName),
                textCell(summary.direction),
                income.numeric,
                income.exact,
                expense.numeric,
                expense.exact,
                refund.numeric,
                refund.exact,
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

    private static func netMinor(
        income: Int64,
        expense: Int64,
        refund: Int64,
        currencyCode: String
    ) throws -> Int64 {
        guard income >= 0 else {
            throw LedgerXLSXExportError.negativeAggregate(currencyCode: currencyCode, field: "收入", value: income)
        }
        guard expense >= 0 else {
            throw LedgerXLSXExportError.negativeAggregate(currencyCode: currencyCode, field: "支出", value: expense)
        }
        guard refund >= 0 else {
            throw LedgerXLSXExportError.negativeAggregate(currencyCode: currencyCode, field: "退款冲减", value: refund)
        }
        let (afterExpense, subtractOverflow) = income.subtractingReportingOverflow(expense)
        guard !subtractOverflow else {
            throw LedgerXLSXExportError.amountOverflow(currencyCode: currencyCode, field: "净收支")
        }
        let (net, addOverflow) = afterExpense.addingReportingOverflow(refund)
        guard !addOverflow else {
            throw LedgerXLSXExportError.amountOverflow(currencyCode: currencyCode, field: "净收支")
        }
        return net
    }

    private static func validatedCount(_ value: Int64, currencyCode: String, field: String) throws -> Int64 {
        guard value >= 0, value.magnitude <= UInt64(XLSXWriter.safeIntegerLimit) else {
            throw LedgerXLSXExportError.invalidCount(currencyCode: currencyCode, field: field, value: value)
        }
        return value
    }
}
