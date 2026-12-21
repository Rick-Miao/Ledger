//  LedgerExportDataBuilder.swift
//  Ledger — shared export data builder for the four-sheet XLSX workbook and the PDF report.
//
//  Integration target:
//      Packages/LedgerCore/Sources/LedgerCore/Export/LedgerExportDataBuilder.swift
//
//  Responsibilities
//  ----------------
//  * Validate the export request (report range, currencies, effective transactions).
//  * Map real `[TransactionAggregate]` + master data (accounts / categories / tags /
//    counterparties) + `ReportingCalendar` into the four XLSX row DTOs:
//        - 账单明细       one row per logical transaction
//        - 账户资金变动   one row per posting (a transfer has separate source/target rows)
//        - 分币种收支汇总 one row per currency (never a mixed-currency total), using the
//                         shared `BillQueryEngine.summaries(for:)` definitions
//        - 分类汇总       one row per (currency, category node), both levels, using the
//                         shared `StatisticsEngine.categoryBreakdown(...)` definitions
//  * Build the `PDFReportRequest` consumed by `PDFReportBuilder`.
//
//  Shared business definitions
//  ---------------------------
//  This builder never invents its own P&L arithmetic for the workbook:
//  * currency summaries come from `BillQueryEngine.summaries(for:)` (income / income
//    reversal / net income / expense / refund / net expense / balance, allocation-only);
//  * category summaries come from `StatisticsEngine.categoryBreakdown(...)` for both
//    directions (level-1 rows include their level-2 children; level-2 rows contain only
//    their own allocations);
//  * the PDF request is handed to `PDFReportBuilder`, which uses the same two engines.
//  Only the row ordering, display text (category paths, role descriptions, tags) and
//  presentation-level amounts (e.g. the primary account's signed posting) are assembled
//  here.
//
//  Contract for callers
//  --------------------
//  * `transactions` must contain the **effective** transactions already filtered by the
//    same predicate as the export UI (range / accounts / currency / categories / tags /
//    types / search). `deletedAt != nil` tombstones are ignored defensively.
//  * Every active transaction must fall inside `options.range`; otherwise
//    `LedgerExportError.transactionOutsideRange` is thrown, so the worksheet rows and the
//    range-based summaries can never silently disagree.
//  * Rows are emitted in chronological order (`occurredAt` ascending, then `logicalID`
//    ascending) regardless of the order passed in. The same order is used for PDF details.
//  * `options.currencyCode == nil` means "all currencies" for XLSX (each currency gets its
//    own summary row; no cross-currency total). PDF is always a single-currency report, so
//    `currencyCode` is required there and an empty-currency request throws
//    `LedgerExportError.missingCurrencyForPDF`.
//  * For a filtered export, pass the full effective transaction list as
//    `options.netWorthTransactions` so the PDF's 净资产 is the true as-of-range-end balance
//    of every account in the selected currency. When nil, the PDF computes net worth from
//    the exported transactions and says so on the report.
//  * The builder performs no I/O and does not enforce app-lock / user confirmation; the app
//    layer is responsible for gating and for writing to protected temporary storage.

import Foundation

// MARK: - Options

/// Presentation and scope options shared by the XLSX and PDF exports.
public struct LedgerExportOptions: Sendable {
    /// Report title (`dc:title` in XLSX, big heading in PDF).
    public var title: String
    /// Optional PDF subtitle (e.g. "2026年6月账单报表").
    public var subtitle: String?
    /// Report range `[start, end)` in the reporting calendar. Required.
    public var range: DateRange
    /// Human-readable range label (e.g. "2026年6月1日 – 2026年6月30日"). nil → derived from `range`.
    public var rangeLabel: String?
    /// `nil` = all currencies (XLSX only; each currency stays independent). PDF requires a code.
    public var currencyCode: String?
    /// Human-readable filter summary (e.g. "账户：全部；分类：全部；类型：全部"). Shown on both outputs.
    public var filterDescription: String?
    public var generatedAt: Date
    public var appVersion: String
    /// PDF: include the transaction detail table. Ignored by XLSX (always contains details).
    public var includeDetails: Bool
    /// PDF: include the trend chart + trend table section. Ignored by XLSX.
    public var includeCharts: Bool
    /// PDF trend bucket unit. nil → `ReportingCalendar.autoGranularity`, coarsened if needed.
    public var trendUnit: DateBucketUnit?
    /// Full effective transactions used to compute the PDF's as-of-range-end net worth.
    /// nil → use `transactions` (correct for unfiltered exports; the PDF states the basis).
    public var netWorthTransactions: [TransactionAggregate]?
    public var creator: String

    public init(
        title: String = "Ledger 财务报表",
        subtitle: String? = nil,
        range: DateRange,
        rangeLabel: String? = nil,
        currencyCode: String? = nil,
        filterDescription: String? = nil,
        generatedAt: Date = Date(),
        appVersion: String = "1.0",
        includeDetails: Bool = true,
        includeCharts: Bool = true,
        trendUnit: DateBucketUnit? = nil,
        netWorthTransactions: [TransactionAggregate]? = nil,
        creator: String = "Ledger"
    ) {
        self.title = title
        self.subtitle = subtitle
        self.range = range
        self.rangeLabel = rangeLabel
        self.currencyCode = currencyCode
        self.filterDescription = filterDescription
        self.generatedAt = generatedAt
        self.appVersion = appVersion
        self.includeDetails = includeDetails
        self.includeCharts = includeCharts
        self.trendUnit = trendUnit
        self.netWorthTransactions = netWorthTransactions
        self.creator = creator
    }
}

// MARK: - Errors

public enum LedgerExportError: Error, LocalizedError, Equatable, Sendable {
    /// `range.start > range.end`.
    case invalidRange
    /// A currency code is not in `CurrencyCatalog.supported`.
    case unsupportedCurrency(code: String)
    /// PDF reports are single-currency reports; `options.currencyCode` was nil or empty.
    case missingCurrencyForPDF
    /// An active transaction passed to the builder falls outside `options.range`.
    case transactionOutsideRange(transactionID: UUID, occurredAt: Date)
    /// A transaction is structurally incomplete for export (no posting, missing transfer details, ...).
    case invalidTransaction(transactionID: UUID, reason: String)
    /// Shared aggregation returned inconsistent numbers.
    case aggregationFailed(String)
    /// CoreGraphics / CoreText could not produce the PDF document.
    case pdfRenderFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRange:
            return "报表时间范围无效：起点不能晚于终点。"
        case .unsupportedCurrency(let code):
            return "不支持的币种：\(code)。导出不会把未知币种静默按两位小数处理。"
        case .missingCurrencyForPDF:
            return "PDF 报表为单币种报表，必须明确指定币种（currencyCode）。"
        case .transactionOutsideRange(let transactionID, let occurredAt):
            return "交易 \(transactionID.uuidString) 不在报表时间范围内（\(occurredAt)）。请确保只导出与报表范围一致的交易。"
        case .invalidTransaction(let transactionID, let reason):
            return "交易 \(transactionID.uuidString) 无法导出：\(reason)。"
        case .aggregationFailed(let message):
            return "导出汇总失败：\(message)"
        case .pdfRenderFailed(let message):
            return "PDF 生成失败：\(message)"
        }
    }
}

// MARK: - Date/time presentation helpers

/// Deterministic reporting-time-zone date formatting used by export scope text and PDF rows.
public enum LedgerExportDateFormatting {
    /// `yyyy-MM-dd HH:mm` in the reporting calendar's time zone.
    public static func dateTimeText(_ date: Date, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%04d-%02d-%02d %02d:%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0
        )
    }

    /// `yyyy-MM-dd` in the reporting calendar's time zone.
    public static func dayText(_ date: Date, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// `yyyy-MM-dd HH:mm:ss` in the reporting calendar's time zone (generated-at stamp).
    public static func timestampText(_ date: Date, calendar: ReportingCalendar) -> String {
        let c = calendar.calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d-%02d-%02d %02d:%02d:%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }

    /// Default human-readable range label. For a `[startOfDay, nextStartOfDay)` style range the
    /// exclusive end is shown as the last included calendar day.
    public static func rangeLabel(for range: DateRange, calendar: ReportingCalendar) -> String {
        let startIsMidnight = calendar.startOfDay(range.start) == range.start
        let endIsMidnight = calendar.startOfDay(range.end) == range.end
        if startIsMidnight, endIsMidnight, range.end > range.start {
            let lastIncluded = calendar.addingDays(-1, to: range.end)
            return "\(dayText(range.start, calendar: calendar)) 至 \(dayText(lastIncluded, calendar: calendar))"
        }
        return "\(dateTimeText(range.start, calendar: calendar)) 至 \(dateTimeText(range.end, calendar: calendar))"
    }
}

// MARK: - Builder

public struct LedgerExportDataBuilder: Sendable {
    /// Effective transactions already filtered by the export predicate. Tombstones are ignored.
    public let transactions: [TransactionAggregate]
    public let accounts: [Account]
    public let categories: [Category]
    public let tags: [Tag]
    public let counterparties: [Counterparty]
    public let calendar: ReportingCalendar

    public init(
        transactions: [TransactionAggregate],
        accounts: [Account],
        categories: [Category],
        tags: [Tag],
        counterparties: [Counterparty],
        calendar: ReportingCalendar
    ) {
        self.transactions = transactions
        self.accounts = accounts
        self.categories = categories
        self.tags = tags
        self.counterparties = counterparties
        self.calendar = calendar
    }

    // MARK: Public entry points

    /// Maps the real Ledger data into the four-sheet XLSX DTO.
    public func makeXLSXExport(options: LedgerExportOptions) throws -> LedgerXLSXExport {
        let prepared = try prepare(options: options, requireCurrency: false)
        let txns = prepared.transactions
        let accountsByID = Self.dictionary(accounts, key: \.id)
        let categoriesByID = Self.dictionary(categories, key: \.id)
        let tagsByID = Self.dictionary(tags, key: \.id)
        let counterpartiesByID = Self.dictionary(counterparties, key: \.id)

        // MARK: 账单明细 + 账户资金变动 (one pass, chronological transaction order)

        var transactionRows: [LedgerXLSXTransactionRow] = []
        var movementRows: [LedgerXLSXAccountMovementRow] = []
        transactionRows.reserveCapacity(txns.count)
        movementRows.reserveCapacity(txns.reduce(0) { $0 + $1.postings.count })

        for tx in txns {
            let primary = try primaryLeg(for: tx, accountsByID: accountsByID)

            var target: TargetLeg?
            if tx.kind == .transfer {
                guard let details = tx.transferDetails else {
                    throw LedgerExportError.invalidTransaction(
                        transactionID: tx.logicalID,
                        reason: "转账缺少 transferDetails"
                    )
                }
                let info = try currencyInfo(details.targetCurrencyCode)
                target = TargetLeg(
                    accountID: details.targetAccountID,
                    accountName: Self.accountName(details.targetAccountID, accountsByID),
                    currencyCode: info.code,
                    currencyExponent: info.currency.minorUnit,
                    amountMinor: details.targetAmountMinor
                )
            }

            let tagNames = tx.tagIDs.map { tagsByID[$0]?.name ?? "未知标签" }
            let counterpartyName = resolvedCounterpartyID(for: tx)
                .flatMap { counterpartiesByID[$0]?.name }

            transactionRows.append(LedgerXLSXTransactionRow(
                id: tx.logicalID.uuidString,
                occurredAt: tx.occurredAt,
                kind: tx.kind.title,
                accountID: primary.accountID?.uuidString ?? "",
                accountName: primary.accountName,
                currencyCode: primary.currencyCode,
                currencyExponent: primary.currencyExponent,
                amountMinor: primary.amountMinor,
                targetAccountID: target?.accountID.uuidString,
                targetAccountName: target?.accountName,
                targetCurrencyCode: target?.currencyCode,
                targetAmountMinor: target?.amountMinor,
                targetCurrencyExponent: target?.currencyExponent,
                categoryDetail: try categoryDetailText(
                    for: tx,
                    categoriesByID: categoriesByID,
                    primaryCurrencyCode: primary.currencyCode
                ),
                tags: tagNames,
                counterparty: counterpartyName,
                note: tx.note,
                linkedTransactionID: Self.linkedTransactionID(for: tx)?.uuidString
            ))

            for posting in tx.postings {
                let info = try currencyInfo(posting.currencyCode)
                movementRows.append(LedgerXLSXAccountMovementRow(
                    transactionID: tx.logicalID.uuidString,
                    occurredAt: tx.occurredAt,
                    transactionKind: tx.kind.title,
                    accountID: posting.accountID.uuidString,
                    accountName: Self.accountName(posting.accountID, accountsByID),
                    currencyCode: info.code,
                    currencyExponent: info.currency.minorUnit,
                    amountMinor: posting.signedAmountMinor,
                    role: movementRole(
                        for: posting,
                        in: tx,
                        accountsByID: accountsByID,
                        categoriesByID: categoriesByID,
                        counterpartiesByID: counterpartiesByID
                    ),
                    note: tx.note
                ))
            }
        }

        // MARK: Currency list (explicit single currency or every currency present in the data)

        let currencyCodes: [String]
        if let explicit = prepared.currencyCode {
            currencyCodes = [explicit]
        } else {
            var present = Set<String>()
            for tx in txns {
                for allocation in tx.allocations {
                    present.insert(try currencyInfo(allocation.currencyCode).code)
                }
                for posting in tx.postings {
                    present.insert(try currencyInfo(posting.currencyCode).code)
                }
            }
            currencyCodes = CurrencyCatalog.supported.map(\.code).filter { present.contains($0) }
        }

        // MARK: 分币种收支汇总 (shared BillQueryEngine definitions, one row per currency)

        let billEngine = BillQueryEngine(
            transactions: txns,
            accounts: accounts,
            categories: categories,
            tags: tags,
            counterparties: counterparties,
            calendar: calendar
        )
        let flows: [CurrencyFlowSummary]
        do {
            flows = try billEngine.summaries(for: txns)
        } catch {
            throw LedgerExportError.aggregationFailed("分币种收支汇总：\(error.localizedDescription)")
        }
        var flowByCode: [String: CurrencyFlowSummary] = [:]
        for flow in flows {
            let code = try currencyInfo(flow.currencyCode).code
            if flowByCode[code] == nil { flowByCode[code] = flow }
        }
        var transactionCountByCode: [String: Int64] = [:]
        for tx in txns {
            var seen = Set<String>()
            for allocation in tx.allocations {
                let code = try currencyInfo(allocation.currencyCode).code
                if seen.insert(code).inserted {
                    transactionCountByCode[code, default: 0] += 1
                }
            }
        }

        let currencyRows: [LedgerXLSXCurrencySummaryRow] = try currencyCodes.map { code in
            let currency = try currencyInfo(code).currency
            let flow = flowByCode[code]
            return LedgerXLSXCurrencySummaryRow(
                currencyCode: code,
                currencyExponent: currency.minorUnit,
                grossIncomeMinor: flow?.grossIncomeMinor ?? 0,
                incomeReversalMinor: flow?.incomeReversalMinor ?? 0,
                netIncomeMinor: flow?.netIncomeMinor ?? 0,
                grossExpenseMinor: flow?.grossExpenseMinor ?? 0,
                refundMinor: flow?.refundMinor ?? 0,
                netExpenseMinor: flow?.netExpenseMinor ?? 0,
                balanceMinor: flow?.balanceMinor ?? 0,
                transactionCount: transactionCountByCode[code] ?? 0
            )
        }

        // MARK: 分类汇总 (shared StatisticsEngine definitions, per currency, both directions)

        let statisticsEngine = StatisticsEngine(
            transactions: txns,
            accounts: accounts,
            categories: categories,
            tags: tags,
            counterparties: counterparties,
            calendar: calendar
        )
        var categoryRows: [LedgerXLSXCategorySummaryRow] = []
        for code in currencyCodes {
            let currency = try currencyInfo(code).currency
            // Expense rows first, then income rows; each group follows the category master
            // order (sortOrder, name, id) with level-1 rows followed by their children.
            for direction in [CategoryDirection.expense, CategoryDirection.income] {
                let breakdown: CategoryBreakdown
                do {
                    breakdown = try statisticsEngine.categoryBreakdown(
                        range: options.range,
                        currency: code,
                        direction: direction
                    )
                } catch {
                    throw LedgerExportError.aggregationFailed("分类汇总（\(code)）：\(error.localizedDescription)")
                }
                categoryRows.append(contentsOf: try Self.categoryRows(
                    from: breakdown,
                    currencyCode: code,
                    exponent: currency.minorUnit
                ))
            }
        }

        // MARK: Scope / metadata

        var scopeParts: [String] = []
        scopeParts.append(
            "账期 \(LedgerExportDateFormatting.dateTimeText(options.range.start, calendar: calendar)) 至 "
                + "\(LedgerExportDateFormatting.dateTimeText(options.range.end, calendar: calendar))"
                + "（\(calendar.timeZoneID)，左闭右开）"
        )
        if let explicit = prepared.currencyCode {
            let currency = try currencyInfo(explicit).currency
            scopeParts.append("币种：\(explicit)（\(currency.name)）")
        } else {
            scopeParts.append("币种：全部（各币种独立，无混币种合计）")
        }
        scopeParts.append(Self.filterScopeText(options.filterDescription))
        scopeParts.append("共 \(transactionRows.count) 笔交易、\(movementRows.count) 条账户资金变动")
        if transactionRows.isEmpty {
            scopeParts.append("空结果（仅表头，无数据行）")
        }
        let scope = scopeParts.joined(separator: "；")

        let meta = LedgerXLSXExportMeta(
            reportTitle: options.title,
            scopeDescription: scope,
            reportingTimeZoneIdentifier: calendar.timeZoneID,
            generatedAt: options.generatedAt,
            creator: options.creator
        )

        return LedgerXLSXExport(
            meta: meta,
            transactions: transactionRows,
            movements: movementRows,
            currencySummaries: currencyRows,
            categorySummaries: categoryRows
        )
    }

    /// Builds the PDF request. `options.currencyCode` is required (single-currency report).
    public func makePDFRequest(options: LedgerExportOptions) throws -> PDFReportRequest {
        let prepared = try prepare(options: options, requireCurrency: true)
        guard let currencyCode = prepared.currencyCode else {
            throw LedgerExportError.missingCurrencyForPDF
        }
        let netWorthTransactions = options.netWorthTransactions ?? transactions
        return PDFReportRequest(
            title: options.title,
            subtitle: options.subtitle,
            transactions: prepared.transactions,
            accounts: accounts,
            categories: categories,
            tags: tags,
            counterparties: counterparties,
            calendar: calendar,
            currencyCode: currencyCode,
            range: options.range,
            rangeLabel: prepared.rangeLabel,
            generatedAt: options.generatedAt,
            appVersion: options.appVersion,
            includeDetails: options.includeDetails,
            includeCharts: options.includeCharts,
            filterDescription: options.filterDescription,
            trendUnit: options.trendUnit,
            netWorthTransactions: netWorthTransactions,
            creator: options.creator
        )
    }

    /// Convenience: build + serialise the four-sheet workbook in one call.
    public func xlsxData(options: LedgerExportOptions) throws -> Data {
        let export = try makeXLSXExport(options: options)
        do {
            return try LedgerXLSXExporter.data(for: export)
        } catch let error as LedgerXLSXExportError {
            throw LedgerExportError.aggregationFailed(error.description)
        } catch let error as XLSXError {
            throw LedgerExportError.aggregationFailed(error.description)
        } catch {
            throw LedgerExportError.aggregationFailed(error.localizedDescription)
        }
    }

    /// Convenience: build + render the PDF report in one call.
    public func pdfData(options: LedgerExportOptions) throws -> PDFReportResult {
        try PDFReportBuilder.build(makePDFRequest(options: options))
    }

    /// Suggested `[startOfDay(first), startOfNextDay(last))` range for an "全部" export.
    /// When there are no transactions, returns the calendar day containing `fallback`.
    public static func derivedRange(
        transactions: [TransactionAggregate],
        calendar: ReportingCalendar,
        fallback: Date = Date()
    ) -> DateRange {
        let active = transactions.filter { $0.deletedAt == nil }
        guard let first = active.map(\.occurredAt).min(), let last = active.map(\.occurredAt).max() else {
            return calendar.dayRange(containing: fallback)
        }
        let start = calendar.startOfDay(first)
        let end = calendar.end(of: .day, containing: last)
        return DateRange(start: start, end: end)
    }

    // MARK: - Preparation / validation

    private struct PreparedExport {
        let transactions: [TransactionAggregate]
        let currencyCode: String?
        let rangeLabel: String
    }

    private func prepare(options: LedgerExportOptions, requireCurrency: Bool) throws -> PreparedExport {
        guard options.range.start <= options.range.end else { throw LedgerExportError.invalidRange }

        var explicitCurrency: String?
        if let raw = options.currencyCode {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if requireCurrency { throw LedgerExportError.missingCurrencyForPDF }
            } else {
                explicitCurrency = try currencyInfo(trimmed).code
            }
        }
        if requireCurrency, explicitCurrency == nil {
            throw LedgerExportError.missingCurrencyForPDF
        }

        let active = transactions.filter { $0.deletedAt == nil }
        for tx in active {
            guard options.range.contains(tx.occurredAt) else {
                throw LedgerExportError.transactionOutsideRange(
                    transactionID: tx.logicalID,
                    occurredAt: tx.occurredAt
                )
            }
            for code in tx.postings.map(\.currencyCode) + tx.allocations.map(\.currencyCode) {
                _ = try currencyInfo(code)
            }
        }

        let sorted = active.sorted { lhs, rhs in
            if lhs.occurredAt != rhs.occurredAt { return lhs.occurredAt < rhs.occurredAt }
            return lhs.logicalID.uuidString < rhs.logicalID.uuidString
        }

        let trimmedLabel = options.rangeLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = trimmedLabel.isEmpty
            ? LedgerExportDateFormatting.rangeLabel(for: options.range, calendar: calendar)
            : trimmedLabel

        return PreparedExport(transactions: sorted, currencyCode: explicitCurrency, rangeLabel: label)
    }

    private func currencyInfo(_ raw: String) throws -> (code: String, currency: Currency) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let currency = CurrencyCatalog.currency(for: trimmed) else {
            throw LedgerExportError.unsupportedCurrency(code: raw)
        }
        return (currency.code, currency)
    }

    private static func dictionary<Value>(_ values: [Value], key: KeyPath<Value, UUID>) -> [UUID: Value] {
        var result: [UUID: Value] = [:]
        result.reserveCapacity(values.count)
        for value in values where result[value[keyPath: key]] == nil {
            result[value[keyPath: key]] = value
        }
        return result
    }

    private static func accountName(_ id: UUID, _ accountsByID: [UUID: Account]) -> String {
        accountsByID[id]?.name ?? "未知账户"
    }

    private static func linkedTransactionID(for tx: TransactionAggregate) -> UUID? {
        tx.originalTransactionID
            ?? tx.refundDetails?.originalTransactionID
            ?? tx.settlementDetails?.originalTransactionID
    }

    private func resolvedCounterpartyID(for tx: TransactionAggregate) -> UUID? {
        if let id = tx.counterpartyID { return id }
        if let id = tx.sharedExpenseDetails?.payerCounterpartyID { return id }
        if tx.kind == .sharedSettlement, let id = tx.settlementDetails?.counterpartyID { return id }
        return nil
    }

    private static func filterScopeText(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "筛选：全部有效交易" }
        return trimmed.hasPrefix("筛选") ? trimmed : "筛选：\(trimmed)"
    }

    // MARK: - Primary / target legs

    private struct PrimaryLeg {
        let accountID: UUID?
        let accountName: String
        let currencyCode: String
        let currencyExponent: Int
        let amountMinor: Int64
    }

    private struct TargetLeg {
        let accountID: UUID
        let accountName: String
        let currencyCode: String
        let currencyExponent: Int
        let amountMinor: Int64
    }

    /// Signed primary-account leg of a logical transaction.
    ///
    /// * expense / income / refund / adjustment / sharedExpense (我先付) / settlement: the
    ///   `.account` posting (or the first posting when there is no user account leg, e.g.
    ///   "别人先付" only moves the system payable account).
    /// * transfer: the source account's posting, whose signed amount already includes a fee
    ///   merged onto the same account by the validator (the separate-fee case is its own
    ///   `.fee` posting row in 账户资金变动). An absent posting falls back to −source amount.
    private func primaryLeg(
        for tx: TransactionAggregate,
        accountsByID: [UUID: Account]
    ) throws -> PrimaryLeg {
        switch tx.kind {
        case .transfer:
            guard let details = tx.transferDetails else {
                throw LedgerExportError.invalidTransaction(
                    transactionID: tx.logicalID,
                    reason: "转账缺少 transferDetails"
                )
            }
            let posting = tx.postings.first(where: { $0.accountID == details.sourceAccountID && $0.role == .account })
                ?? tx.postings.first(where: { $0.accountID == details.sourceAccountID })
            let amount: Int64
            if let posting {
                amount = posting.signedAmountMinor
            } else {
                amount = details.sourceAmountMinor > 0 ? -details.sourceAmountMinor : details.sourceAmountMinor
            }
            let info = try currencyInfo(details.sourceCurrencyCode)
            return PrimaryLeg(
                accountID: details.sourceAccountID,
                accountName: Self.accountName(details.sourceAccountID, accountsByID),
                currencyCode: info.code,
                currencyExponent: info.currency.minorUnit,
                amountMinor: amount
            )
        default:
            guard let posting = tx.postings.first(where: { $0.role == .account }) ?? tx.postings.first else {
                throw LedgerExportError.invalidTransaction(
                    transactionID: tx.logicalID,
                    reason: "交易没有任何 posting"
                )
            }
            let info = try currencyInfo(posting.currencyCode)
            return PrimaryLeg(
                accountID: posting.accountID,
                accountName: Self.accountName(posting.accountID, accountsByID),
                currencyCode: info.code,
                currencyExponent: info.currency.minorUnit,
                amountMinor: posting.signedAmountMinor
            )
        }
    }

    // MARK: - Category / allocation display text

    private func categoryPath(_ id: UUID, _ categoriesByID: [UUID: Category]) -> String {
        guard let category = categoriesByID[id] else { return "未知分类" }
        if let parentID = category.parentID, let parent = categoriesByID[parentID] {
            return "\(parent.name) / \(category.name)"
        }
        return category.name
    }

    private func uniqueCategoryPaths(_ tx: TransactionAggregate, _ categoriesByID: [UUID: Category]) -> [String] {
        var paths: [String] = []
        for allocation in tx.allocations {
            let path = categoryPath(allocation.categoryID, categoriesByID)
            if !paths.contains(path) { paths.append(path) }
        }
        return paths
    }

    /// Human-readable `分类明细` for one logical transaction, e.g.
    /// "餐饮 / 早餐 36.00；购物 -30.00（退款冲减）；手续费：手续费 2.00（CNY）".
    private func categoryDetailText(
        for tx: TransactionAggregate,
        categoriesByID: [UUID: Category],
        primaryCurrencyCode: String
    ) throws -> String? {
        guard !tx.allocations.isEmpty else { return nil }
        var parts: [String] = []
        for allocation in tx.allocations {
            let info = try currencyInfo(allocation.currencyCode)
            let path = categoryPath(allocation.categoryID, categoriesByID)
            let amountText = LedgerAmountText.string(
                fromMinor: allocation.signedAmountMinor,
                exponent: info.currency.minorUnit
            )
            var text = "\(path) \(amountText)"
            if info.code != primaryCurrencyCode {
                text += " \(info.code)"
            }
            switch allocation.direction {
            case .expense:
                if tx.kind == .transfer {
                    text = "手续费：\(text)"
                }
                if allocation.signedAmountMinor < 0 {
                    text += "（退款冲减）"
                }
            case .income:
                if allocation.signedAmountMinor < 0 {
                    text += "（收入冲回）"
                }
            }
            parts.append(text)
        }
        return parts.joined(separator: "；")
    }

    // MARK: - Movement role text

    private func movementRole(
        for posting: Posting,
        in tx: TransactionAggregate,
        accountsByID: [UUID: Account],
        categoriesByID: [UUID: Category],
        counterpartiesByID: [UUID: Counterparty]
    ) -> String {
        func counterpartyName(_ id: UUID?) -> String {
            guard let id else { return "未知交易对象" }
            return counterpartiesByID[id]?.name ?? "未知交易对象"
        }
        func sharedAmountText(_ minor: Int64, _ currencyCode: String) -> String {
            let exponent = CurrencyCatalog.currency(for: currencyCode)?.minorUnit ?? 2
            let code = currencyCode.uppercased()
            let text = LedgerAmountText.string(fromMinor: minor, exponent: exponent)
            return "\(text) \(code)"
        }

        switch posting.role {
        case .fee:
            let paths = uniqueCategoryPaths(tx, categoriesByID)
            return paths.isEmpty ? "手续费" : "手续费 · \(paths.joined(separator: "、"))"

        case .receivable:
            if tx.kind == .sharedExpense, let shared = tx.sharedExpenseDetails {
                let names = shared.participants.compactMap { counterpartiesByID[$0.counterpartyID]?.name }
                return names.isEmpty ? "分账应收 · 代垫" : "分账应收 · 代垫 \(names.joined(separator: "、"))"
            }
            if tx.kind == .sharedSettlement, let settlement = tx.settlementDetails {
                return "分账结算 · 应收冲减（\(counterpartyName(settlement.counterpartyID))）"
            }
            return "分账应收 · \(tx.kind.title)"

        case .payable:
            if tx.kind == .sharedExpense, let shared = tx.sharedExpenseDetails {
                let payer = shared.payerCounterpartyID.flatMap { counterpartiesByID[$0]?.name } ?? "垫付人"
                return "分账应付 · \(payer)垫付（本人份额 \(sharedAmountText(shared.ownMinor, shared.currencyCode))）"
            }
            if tx.kind == .sharedSettlement, let settlement = tx.settlementDetails {
                return "分账结算 · 应付冲减（\(counterpartyName(settlement.counterpartyID))）"
            }
            return "分账应付 · \(tx.kind.title)"

        case .account:
            switch tx.kind {
            case .transfer:
                guard let details = tx.transferDetails else { return "转账" }
                if posting.accountID == details.targetAccountID {
                    let sourceName = Self.accountName(details.sourceAccountID, accountsByID)
                    return "转入 ← \(sourceName)（\(details.sourceCurrencyCode.uppercased())）"
                }
                let targetName = Self.accountName(details.targetAccountID, accountsByID)
                var text = "转出 → \(targetName)（\(details.targetCurrencyCode.uppercased())）"
                if let fee = details.fee,
                   fee.accountID == posting.accountID,
                   fee.currencyCode.uppercased() == posting.currencyCode.uppercased() {
                    text += " · 含手续费 \(sharedAmountText(fee.amountMinor, fee.currencyCode))"
                }
                return text

            case .refund:
                let paths = uniqueCategoryPaths(tx, categoriesByID)
                let label = (tx.refundDetails?.originalKind ?? .expense) == .income ? "收入冲回" : "退款"
                return paths.isEmpty ? label : "\(label) · \(paths.joined(separator: "、"))"

            case .sharedExpense:
                if let shared = tx.sharedExpenseDetails {
                    let paths = uniqueCategoryPaths(tx, categoriesByID)
                    var text = "个人分账（\(shared.payerKind.title)）"
                    if shared.payerKind == .iPaid {
                        let others: Int64
                        let (difference, overflow) = shared.totalMinor.subtractingReportingOverflow(shared.ownMinor)
                        others = overflow ? 0 : difference
                        text += " · 本人份额 \(sharedAmountText(shared.ownMinor, shared.currencyCode))"
                        text += "，代垫 \(sharedAmountText(others, shared.currencyCode))"
                    } else {
                        text += " · 本人份额 \(sharedAmountText(shared.ownMinor, shared.currencyCode))"
                    }
                    if !paths.isEmpty { text += " · \(paths.joined(separator: "、"))" }
                    return text
                }
                return tx.kind.title

            case .expense, .income:
                let paths = uniqueCategoryPaths(tx, categoriesByID)
                if paths.count > 1 {
                    return "\(tx.kind.title)（拆分） · \(paths.joined(separator: "、"))"
                }
                if let first = paths.first { return "\(tx.kind.title) · \(first)" }
                return tx.kind.title

            case .adjustment:
                let reason = (tx.adjustmentDetails?.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return reason.isEmpty ? "余额校准" : "余额校准 · \(reason)"

            case .sharedSettlement:
                if let settlement = tx.settlementDetails {
                    return "分账结算 · \(settlement.direction.title)（\(counterpartyName(settlement.counterpartyID))）"
                }
                return "分账结算"
            }
        }
    }

    // MARK: - Category summary mapping

    private static func categoryStatSort(_ lhs: CategoryStatistic, _ rhs: CategoryStatistic) -> Bool {
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        return lhs.categoryID.uuidString < rhs.categoryID.uuidString
    }

    private static func categoryRows(
        from breakdown: CategoryBreakdown,
        currencyCode: String,
        exponent: Int
    ) throws -> [LedgerXLSXCategorySummaryRow] {
        var rows: [LedgerXLSXCategorySummaryRow] = []
        for parent in breakdown.rows.sorted(by: categoryStatSort) {
            rows.append(try makeCategoryRow(parent, level: 1, parentName: nil, currencyCode: currencyCode, exponent: exponent))
            for child in parent.children.sorted(by: categoryStatSort) {
                rows.append(try makeCategoryRow(child, level: 2, parentName: parent.name, currencyCode: currencyCode, exponent: exponent))
            }
        }
        return rows
    }

    private static func makeCategoryRow(
        _ stat: CategoryStatistic,
        level: Int,
        parentName: String?,
        currencyCode: String,
        exponent: Int
    ) throws -> LedgerXLSXCategorySummaryRow {
        guard stat.grossMinor >= 0, stat.offsetMinor >= 0, stat.allocationCount >= 0 else {
            throw LedgerExportError.aggregationFailed("分类 \(stat.name) 的毛额/冲减/笔数为负。")
        }
        let (expectedNet, overflow) = stat.grossMinor.subtractingReportingOverflow(stat.offsetMinor)
        guard !overflow, expectedNet == stat.netMinor else {
            throw LedgerExportError.aggregationFailed(
                "分类 \(stat.name) 的净额 \(stat.netMinor) 与毛额 \(stat.grossMinor) − 冲减 \(stat.offsetMinor) 不一致。"
            )
        }
        let netSigned: Int64
        switch stat.direction {
        case .income:
            netSigned = stat.netMinor
        case .expense:
            let (negated, negateOverflow) = Int64(0).subtractingReportingOverflow(stat.netMinor)
            guard !negateOverflow else {
                throw LedgerExportError.aggregationFailed("分类 \(stat.name) 的净额溢出。")
            }
            netSigned = negated
        }
        return LedgerXLSXCategorySummaryRow(
            currencyCode: currencyCode,
            currencyExponent: exponent,
            categoryName: stat.name,
            direction: stat.direction,
            level: level,
            parentCategoryName: parentName,
            grossIncomeMinor: stat.direction == .income ? stat.grossMinor : 0,
            incomeReversalMinor: stat.direction == .income ? stat.offsetMinor : 0,
            grossExpenseMinor: stat.direction == .expense ? stat.grossMinor : 0,
            refundMinor: stat.direction == .expense ? stat.offsetMinor : 0,
            netMinor: netSigned,
            allocationCount: Int64(stat.allocationCount)
        )
    }
}
