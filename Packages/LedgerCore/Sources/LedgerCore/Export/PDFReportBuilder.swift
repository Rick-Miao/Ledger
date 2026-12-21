//  PDFReportBuilder.swift
//  Ledger — single-currency PDF report request, shared-statistics aggregation and
//  page-ready document model.
//
//  Integration target:
//      Packages/LedgerCore/Sources/LedgerCore/Export/PDFReportBuilder.swift
//
//  Responsibilities
//  ----------------
//  * `PDFReportRequest`: everything the report needs (already-filtered effective
//    transactions, master data, reporting calendar, explicit single currency, range,
//    labels, timestamps, options).
//  * Aggregate the report from the **shared** Ledger statistics definitions:
//      - 收支概览 / 趋势  -> `StatisticsEngine.overview` and `cashFlowTrend`
//      - 分类汇总        -> `StatisticsEngine.categoryBreakdown` (both directions)
//      - 净资产          -> `StatisticsEngine.assetTrend` (closing snapshot)
//    No separate P&L arithmetic is implemented here; the PDF reconciles with the
//    on-screen statistics, CSV and the XLSX currency/category sheets by construction.
//  * Format all display text (amounts, signs, dates, labels) into a
//    `PDFReportDocument`, then hand it to `PDFReportRenderer` (pure CoreGraphics +
//    CoreText pagination; no UIKit, no screenshots, no third-party dependencies).
//
//  Contract
//  --------
//  * `transactions` must be effective transactions already filtered by the export
//    predicate. Tombstones are ignored; any active transaction outside `range` throws
//    `LedgerExportError.transactionOutsideRange` so detail rows and summaries cannot
//    silently disagree.
//  * `currencyCode` is **required** and the report never mixes currencies: every
//    statistic, total and formatted amount uses that single code.
//  * `netWorthTransactions` (optional) is the full effective transaction list used for
//    the as-of-range-end balance of all accounts in the currency. When nil, the report
//    uses `transactions` and explicitly states that basis in the 净资产 note. Pass the
//    full list whenever the export is filtered by account/category/tag/type/search.
//  * PDF is a synchronous pure-CPU operation; run it off the main actor for large data.
//  * The app layer owns app-lock gating, the user's sensitive-data confirmation, the
//    protected temporary directory and file cleanup — none of that lives here.

import Foundation

// MARK: - Request

public struct PDFReportRequest: Sendable {
    /// Big heading on page 1 (default "Ledger 财务报表").
    public var title: String
    /// Optional subtitle under the title (e.g. "2026年6月账单报表").
    public var subtitle: String?
    /// Effective transactions already filtered by the export predicate (within `range`).
    public var transactions: [TransactionAggregate]
    public var accounts: [Account]
    public var categories: [Category]
    public var tags: [Tag]
    public var counterparties: [Counterparty]
    public var calendar: ReportingCalendar
    /// Single report currency (required; must be in `CurrencyCatalog.supported`).
    public var currencyCode: String
    /// Report range `[start, end)`.
    public var range: DateRange
    /// Human-readable range label. Empty → derived from `range`.
    public var rangeLabel: String
    public var generatedAt: Date
    public var appVersion: String
    /// Include the 账单明细 table (paginated, headers repeat on every page).
    public var includeDetails: Bool
    /// Include the 收支趋势 section (vector bar chart + trend table).
    public var includeCharts: Bool
    /// Human-readable filter summary shown in the metadata block.
    public var filterDescription: String?
    /// Explicit trend bucket unit; nil → auto granularity (coarsened to stay legible).
    public var trendUnit: DateBucketUnit?
    /// Full effective transactions for the as-of-range-end net worth; nil → `transactions`.
    public var netWorthTransactions: [TransactionAggregate]?
    public var creator: String

    public init(
        title: String = "Ledger 财务报表",
        subtitle: String? = nil,
        transactions: [TransactionAggregate],
        accounts: [Account],
        categories: [Category],
        tags: [Tag] = [],
        counterparties: [Counterparty] = [],
        calendar: ReportingCalendar,
        currencyCode: String,
        range: DateRange,
        rangeLabel: String = "",
        generatedAt: Date = Date(),
        appVersion: String = "1.0",
        includeDetails: Bool = true,
        includeCharts: Bool = true,
        filterDescription: String? = nil,
        trendUnit: DateBucketUnit? = nil,
        netWorthTransactions: [TransactionAggregate]? = nil,
        creator: String = "Ledger"
    ) {
        self.title = title
        self.subtitle = subtitle
        self.transactions = transactions
        self.accounts = accounts
        self.categories = categories
        self.tags = tags
        self.counterparties = counterparties
        self.calendar = calendar
        self.currencyCode = currencyCode
        self.range = range
        self.rangeLabel = rangeLabel
        self.generatedAt = generatedAt
        self.appVersion = appVersion
        self.includeDetails = includeDetails
        self.includeCharts = includeCharts
        self.filterDescription = filterDescription
        self.trendUnit = trendUnit
        self.netWorthTransactions = netWorthTransactions
        self.creator = creator
    }
}

// MARK: - Result

/// Outcome of `PDFReportBuilder.build`. `data` is the real PDF file (CoreGraphics
/// vector content + embedded CoreText text; no page is a screenshot).
public struct PDFReportResult: Sendable {
    public let data: Data
    public let pageCount: Int
    public let currencyCode: String
    public let overview: CashFlowOverview
    public let closingAsset: AssetSnapshot
    public let expenseBreakdown: CategoryBreakdown
    public let incomeBreakdown: CategoryBreakdown
    /// Non-nil when `includeCharts` is true (even if the range has no P&L activity).
    public let trend: CashFlowTrend?
    public let detailRowCount: Int
    /// PostScript name of the resolved Chinese body font (PingFang SC first, then
    /// CoreText fallback candidates). For diagnostics / tests; not printed on the page.
    public let fontPostScriptName: String
    public let generatedAt: Date
    public let rangeLabel: String
}

// MARK: - Page-ready document model (consumed by PDFReportRenderer)

enum PDFAmountTone: Sendable {
    case positive
    case negative
    case neutral
}

struct PDFReportDocument: Sendable {
    struct MetaEntry: Sendable {
        let label: String
        let value: String
    }

    struct CardEntry: Sendable {
        let label: String
        let value: String
        let isNegative: Bool
    }

    struct CategoryEntry: Sendable {
        let name: String
        let depth: Int
        let grossText: String
        let offsetText: String
        let netText: String
        let netIsNegative: Bool
    }

    struct CategorySection: Sendable {
        let title: String
        let offsetColumnTitle: String
        let entries: [CategoryEntry]
        let totalGrossText: String
        let totalOffsetText: String
        let totalNetText: String
        let totalNetIsNegative: Bool
        let emptyText: String
        let footnote: String
    }

    struct TrendPoint: Sendable {
        let label: String
        let netIncomeMinor: Int64
        let netExpenseMinor: Int64
        let balanceMinor: Int64
        let grossIncomeText: String
        let incomeReversalText: String
        let netIncomeText: String
        let grossExpenseText: String
        let refundText: String
        let netExpenseText: String
        let balanceText: String
    }

    struct TrendSection: Sendable {
        let title: String
        let unitTitle: String
        let currencyCode: String
        let points: [TrendPoint]
        let emptyText: String
        let footnote: String
    }

    struct DetailRow: Sendable {
        let dateText: String
        let kindText: String
        let accountText: String
        let categoryText: String
        let partyText: String
        let noteText: String
        let amountText: String
        let amountTone: PDFAmountTone
    }

    struct DetailSection: Sendable {
        let title: String
        let currencyCode: String
        let rows: [DetailRow]
        let totalLabel: String
        let totalText: String
        let totalTone: PDFAmountTone
        let emptyText: String
        let footnote: String
    }

    let title: String
    let subtitle: String?
    let metaEntries: [MetaEntry]
    let emptyNote: String?
    let netWorthTitle: String
    let netWorthCards: [CardEntry]
    let netWorthNote: String
    let overviewTitle: String
    let overviewCards: [CardEntry]
    let overviewNote: String
    let categorySections: [CategorySection]
    let trendSection: TrendSection?
    let detailSection: DetailSection?
    let headerLeft: String
    let headerRight: String
    let footerLeft: String
    let documentSubject: String
}

// MARK: - Builder

public enum PDFReportBuilder {
    /// Builds and renders the PDF. Pure, synchronous, deterministic for a fixed request.
    public static func build(_ request: PDFReportRequest) throws -> PDFReportResult {
        let calendar = request.calendar
        let code = try normalizedCurrencyCode(request.currencyCode)
        let currency = CurrencyCatalog.currency(for: code)!
        guard request.range.start <= request.range.end else { throw LedgerExportError.invalidRange }

        // Effective transactions in range. Tombstones are ignored defensively.
        let active = request.transactions.filter { $0.deletedAt == nil }
        for tx in active {
            guard request.range.contains(tx.occurredAt) else {
                throw LedgerExportError.transactionOutsideRange(transactionID: tx.logicalID, occurredAt: tx.occurredAt)
            }
            for raw in tx.postings.map(\.currencyCode) + tx.allocations.map(\.currencyCode) {
                guard CurrencyCatalog.currency(for: raw) != nil else {
                    throw LedgerExportError.unsupportedCurrency(code: raw)
                }
            }
        }
        let chronological = active.sorted { lhs, rhs in
            if lhs.occurredAt != rhs.occurredAt { return lhs.occurredAt < rhs.occurredAt }
            return lhs.logicalID.uuidString < rhs.logicalID.uuidString
        }

        let accountsByID = dictionary(request.accounts, key: \.id)
        let categoriesByID = dictionary(request.categories, key: \.id)
        let tagsByID = dictionary(request.tags, key: \.id)
        let counterpartiesByID = dictionary(request.counterparties, key: \.id)

        // Shared statistics definitions (screen / CSV / XLSX / PDF all agree).
        let engine = StatisticsEngine(
            transactions: active,
            accounts: request.accounts,
            categories: request.categories,
            tags: request.tags,
            counterparties: request.counterparties,
            calendar: calendar
        )
        let overview: CashFlowOverview
        let expenseBreakdown: CategoryBreakdown
        let incomeBreakdown: CategoryBreakdown
        do {
            overview = try engine.overview(range: request.range, currency: code)
            expenseBreakdown = try engine.categoryBreakdown(range: request.range, currency: code, direction: .expense)
            incomeBreakdown = try engine.categoryBreakdown(range: request.range, currency: code, direction: .income)
        } catch {
            throw LedgerExportError.aggregationFailed(error.localizedDescription)
        }

        let trendUnit = chooseTrendUnit(range: request.range, requested: request.trendUnit, calendar: calendar)

        // Net worth: closing snapshot of the selected currency's accounts as of range end.
        let netWorthSource = (request.netWorthTransactions ?? request.transactions).filter { $0.deletedAt == nil }
        let netWorthEngine = StatisticsEngine(
            transactions: netWorthSource,
            accounts: request.accounts,
            categories: request.categories,
            tags: request.tags,
            counterparties: request.counterparties,
            calendar: calendar
        )
        let closingAsset: AssetSnapshot
        do {
            let assetTrend = try netWorthEngine.assetTrend(range: request.range, currency: code, unit: trendUnit)
            closingAsset = assetTrend.points.last?.snapshot ?? assetTrend.opening
        } catch {
            throw LedgerExportError.aggregationFailed("净资产：\(error.localizedDescription)")
        }

        // Trend (only when requested).
        var trend: CashFlowTrend?
        if request.includeCharts {
            do {
                trend = try engine.cashFlowTrend(range: request.range, currency: code, unit: trendUnit)
            } catch {
                throw LedgerExportError.aggregationFailed("趋势：\(error.localizedDescription)")
            }
        }

        let rangeLabel: String = {
            let trimmed = request.rangeLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? LedgerExportDateFormatting.rangeLabel(for: request.range, calendar: calendar) : trimmed
        }()
        let appVersion = {
            let trimmed = request.appVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "1.0" : trimmed
        }()
        let generatedText = LedgerExportDateFormatting.timestampText(request.generatedAt, calendar: calendar)
        let generatedDisplay = "\(generatedText)（\(calendar.timeZoneID)）"
        let filterText: String = {
            let trimmed = (request.filterDescription ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "全部有效交易" : trimmed
        }()
        let subtitle: String? = {
            let trimmed = (request.subtitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }()

        // MARK: Meta block
        let meta: [PDFReportDocument.MetaEntry] = [
            .init(label: "报表范围", value: rangeLabel),
            .init(label: "报表币种", value: "\(code)（\(currency.name)）· 单币种，不混币"),
            .init(label: "生成时间", value: generatedDisplay),
            .init(label: "应用版本", value: appVersion),
            .init(label: "筛选条件", value: filterText),
            .init(label: "交易笔数", value: "\(active.count) 笔有效交易" + (request.includeDetails ? "（明细 \(active.count) 行）" : "（未包含明细）")),
        ]

        // MARK: Net worth cards
        let netWorthCards: [PDFReportDocument.CardEntry] = [
            .init(label: "资产", value: money(closingAsset.assetMinor, code: code), isNegative: false),
            .init(label: "负债", value: money(closingAsset.liabilityMinor, code: code), isNegative: false),
            .init(label: "净资产", value: money(closingAsset.netMinor, code: code, signed: true), isNegative: closingAsset.netMinor < 0),
        ]
        let endText = LedgerExportDateFormatting.dateTimeText(request.range.end, calendar: calendar)
        var netWorthNote = "截至 \(endText)（不含）的余额口径：期初余额 + 该时点前的全部账户资金变动（含转账、余额校准与分账内部往来）；按账户余额符号拆分资产（≥0）与负债（<0）；覆盖 \(closingAsset.accountCount) 个 \(code) 账户，仅 \(code)。"
        if request.netWorthTransactions == nil {
            netWorthNote += "本报告未单独传入全量交易，净资产按本次导出所传入的交易计算；如导出经过筛选，请由调用方传入全部有效交易以获得全账户净资产。"
        } else {
            netWorthNote += "净资产按调用方传入的 netWorthTransactions 全部有效交易计算。"
        }

        // MARK: Overview cards
        let overviewCards: [PDFReportDocument.CardEntry] = [
            .init(label: "总收入", value: money(overview.grossIncomeMinor, code: code), isNegative: false),
            .init(label: "收入冲回", value: money(overview.incomeReversalMinor, code: code), isNegative: false),
            .init(label: "净收入", value: money(overview.netIncomeMinor, code: code, signed: true), isNegative: overview.netIncomeMinor < 0),
            .init(label: "总支出", value: money(overview.grossExpenseMinor, code: code), isNegative: false),
            .init(label: "退款", value: money(overview.refundMinor, code: code), isNegative: false),
            .init(label: "净支出", value: money(overview.netExpenseMinor, code: code, signed: true), isNegative: overview.netExpenseMinor < 0),
            .init(label: "结余", value: money(overview.balanceMinor, code: code, signed: true), isNegative: overview.balanceMinor < 0),
        ]
        var overviewNote = "口径：仅来自收支分类分配（allocation），转账本金、余额校准、分账结算本金与分账他人份额不计入；手续费与分账本人份额按实际分配计入。净收入 = 总收入 − 收入冲回；净支出 = 总支出 − 退款；结余 = 净收入 − 净支出。金额以 \(code) 最小货币单位精确计算。"
        if overview.netIncomeMinor < 0 {
            overviewNote += "注意：本期净收入为负，表示收入冲回大于当期收入，已按带符号数值列示。"
        }
        if overview.netExpenseMinor < 0 {
            overviewNote += "注意：本期净支出为负，表示退款大于当期支出，已按带符号数值列示。"
        }
        if overview.balanceMinor < 0 {
            overviewNote += "注意：本期结余为负。"
        }

        // MARK: Category sections
        let expenseSection = makeCategorySection(
            breakdown: expenseBreakdown,
            direction: .expense,
            currency: currency,
            code: code
        )
        let incomeSection = makeCategorySection(
            breakdown: incomeBreakdown,
            direction: .income,
            currency: currency,
            code: code
        )

        // MARK: Trend section
        let trendSection: PDFReportDocument.TrendSection?
        if let trend {
            let points: [PDFReportDocument.TrendPoint] = trend.buckets.map { bucket in
                let o = bucket.overview
                return PDFReportDocument.TrendPoint(
                    label: calendar.bucketTitle(bucket.range, unit: trend.unit),
                    netIncomeMinor: o.netIncomeMinor,
                    netExpenseMinor: o.netExpenseMinor,
                    balanceMinor: o.balanceMinor,
                    grossIncomeText: plain(o.grossIncomeMinor, code: code),
                    incomeReversalText: plain(o.incomeReversalMinor, code: code),
                    netIncomeText: signed(o.netIncomeMinor, code: code),
                    grossExpenseText: plain(o.grossExpenseMinor, code: code),
                    refundText: plain(o.refundMinor, code: code),
                    netExpenseText: signed(o.netExpenseMinor, code: code),
                    balanceText: signed(o.balanceMinor, code: code)
                )
            }
            // An all-zero bucket table adds pages without information; show the empty note
            // instead when no transaction in the range carries an allocation in this currency.
            let hasActivity = trend.buckets.contains { $0.overview.transactionCount > 0 }
            trendSection = PDFReportDocument.TrendSection(
                title: "收支趋势（按\(trend.unit.title)，\(code)）",
                unitTitle: trend.unit.title,
                currencyCode: code,
                points: hasActivity ? points : [],
                emptyText: "本期无收支趋势数据（转账与余额校准不计入收支）。",
                footnote: "净收入 = 总收入 − 收入冲回；净支出 = 总支出 − 退款；结余 = 净收入 − 净支出。柱状图以零轴为基准带符号绘制净收入与净支出；负净支出表示退款大于当期支出，负净收入表示收入冲回大于当期收入。"
            )
        } else {
            trendSection = nil
        }

        // MARK: Detail section
        let detailSection: PDFReportDocument.DetailSection?
        if request.includeDetails {
            var rows: [PDFReportDocument.DetailRow] = []
            rows.reserveCapacity(chronological.count)
            var totalEffect: Int64 = 0

            for tx in chronological {
                let effect = try reportCurrencyEffect(for: tx, code: code)
                var amountText = "—"
                let tone: PDFAmountTone
                if let effect {
                    amountText = CurrencyCatalog.format(
                        minor: effect,
                        currencyCode: code,
                        showSign: true,
                        includeSymbol: false
                    )
                    tone = effect > 0 ? .positive : (effect < 0 ? .negative : .neutral)
                    let (sum, overflow) = totalEffect.addingReportingOverflow(effect)
                    guard !overflow else {
                        throw LedgerExportError.aggregationFailed("明细金额合计溢出。")
                    }
                    totalEffect = sum
                } else {
                    tone = .neutral
                }

                rows.append(PDFReportDocument.DetailRow(
                    dateText: LedgerExportDateFormatting.dateTimeText(tx.occurredAt, calendar: calendar),
                    kindText: Self.shortKindTitle(for: tx),
                    accountText: detailAccountText(
                        for: tx,
                        accountsByID: accountsByID,
                        counterpartiesByID: counterpartiesByID
                    ),
                    categoryText: detailCategoryText(for: tx, code: code, currency: currency, categoriesByID: categoriesByID),
                    partyText: detailPartyText(
                        for: tx,
                        counterpartiesByID: counterpartiesByID,
                        tagsByID: tagsByID
                    ),
                    noteText: {
                        let trimmed = (tx.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        return trimmed.isEmpty ? "—" : tx.note ?? trimmed
                    }(),
                    amountText: amountText,
                    amountTone: tone
                ))
            }
            guard totalEffect == overview.balanceMinor else {
                throw LedgerExportError.aggregationFailed(
                    "明细收支影响合计 \(totalEffect) 与收支概览结余 \(overview.balanceMinor) 不一致。"
                )
            }
            let totalTone: PDFAmountTone = overview.balanceMinor > 0 ? .positive : (overview.balanceMinor < 0 ? .negative : .neutral)
            detailSection = PDFReportDocument.DetailSection(
                title: "账单明细（共 \(rows.count) 笔）",
                currencyCode: code,
                rows: rows,
                totalLabel: "合计（\(rows.count) 笔）",
                totalText: CurrencyCatalog.format(
                    minor: overview.balanceMinor,
                    currencyCode: code,
                    showSign: true,
                    includeSymbol: false
                ),
                totalTone: totalTone,
                emptyText: "本期无明细记录。",
                footnote: "“收支影响（\(code)）”为交易在 \(code) 口径下的收支净额：收入为正、支出为负、退款与收入冲回按原方向冲抵；转账、余额校准与分账结算本金不计入收支，金额列显示“—”。全部明细合计等于收支概览的结余。分类明细为展示文本；长文本在 PDF 中最多显示 3 行并以省略号截断，完整内容见 XLSX / CSV 导出。"
            )
        } else {
            detailSection = nil
        }

        let emptyNote: String? = active.isEmpty
            ? "所选范围与筛选条件下没有符合条件的交易。以下仍列示报表范围、账户口径净资产、零值收支概览，以及空的分类、趋势与明细说明；可调整时间范围或筛选条件后重新导出。"
            : nil

        let headerLeft = String(request.title.prefix(46))
        let headerRightRaw = "\(code) · \(rangeLabel)"
        let headerRight = headerRightRaw.count > 64 ? String(headerRightRaw.prefix(63)) + "…" : headerRightRaw
        let footerLeft = "生成于 \(generatedDisplay) · Ledger \(appVersion)"
        let documentSubject = "\(code) 财务报表｜\(rangeLabel)"

        let document = PDFReportDocument(
            title: request.title,
            subtitle: subtitle,
            metaEntries: meta,
            emptyNote: emptyNote,
            netWorthTitle: "净资产（截至区间末）",
            netWorthCards: netWorthCards,
            netWorthNote: netWorthNote,
            overviewTitle: "收支概览（\(code)）",
            overviewCards: overviewCards,
            overviewNote: overviewNote,
            categorySections: [expenseSection, incomeSection],
            trendSection: trendSection,
            detailSection: detailSection,
            headerLeft: headerLeft,
            headerRight: headerRight,
            footerLeft: footerLeft,
            documentSubject: documentSubject
        )

        let output: PDFReportRenderOutput
        do {
            output = try PDFReportRenderer.render(document)
        } catch let error as LedgerExportError {
            throw error
        } catch {
            throw LedgerExportError.pdfRenderFailed(error.localizedDescription)
        }

        return PDFReportResult(
            data: output.data,
            pageCount: output.pageCount,
            currencyCode: code,
            overview: overview,
            closingAsset: closingAsset,
            expenseBreakdown: expenseBreakdown,
            incomeBreakdown: incomeBreakdown,
            trend: trend,
            detailRowCount: detailSection?.rows.count ?? 0,
            fontPostScriptName: output.fontPostScriptName,
            generatedAt: request.generatedAt,
            rangeLabel: rangeLabel
        )
    }

    /// Builds and atomically writes the PDF to a caller-owned URL.
    @discardableResult
    public static func write(_ request: PDFReportRequest, to url: URL) throws -> PDFReportResult {
        let result = try build(request)
        do {
            try result.data.write(to: url, options: .atomic)
        } catch {
            throw LedgerExportError.pdfRenderFailed("写入 PDF 文件失败：\(error.localizedDescription)")
        }
        return result
    }

    // MARK: - Section builders

    private static func makeCategorySection(
        breakdown: CategoryBreakdown,
        direction: CategoryDirection,
        currency: Currency,
        code: String
    ) -> PDFReportDocument.CategorySection {
        let isExpense = direction == .expense
        func signedNet(_ net: Int64) -> Int64 {
            isExpense ? (0 &- net) : net
        }
        let sortedParents = breakdown.rows.sorted(by: categoryStatSort)
        var entries: [PDFReportDocument.CategoryEntry] = []
        for parent in sortedParents {
            let parentSigned = signedNet(parent.netMinor)
            entries.append(PDFReportDocument.CategoryEntry(
                name: parent.name,
                depth: 0,
                grossText: money(parent.grossMinor, code: code),
                offsetText: money(parent.offsetMinor, code: code),
                netText: money(parentSigned, code: code, signed: true),
                netIsNegative: parentSigned < 0
            ))
            for child in parent.children.sorted(by: categoryStatSort) {
                let childSigned = signedNet(child.netMinor)
                entries.append(PDFReportDocument.CategoryEntry(
                    name: child.name,
                    depth: 1,
                    grossText: money(child.grossMinor, code: code),
                    offsetText: money(child.offsetMinor, code: code),
                    netText: money(childSigned, code: code, signed: true),
                    netIsNegative: childSigned < 0
                ))
            }
        }
        let totalSigned = signedNet(breakdown.totalNetMinor)
        let offsetTitle = isExpense ? "退款" : "收入冲回"
        let footnote = isExpense
            ? "一级行含其二级子类合计与直接记在一级上的分配；二级行为明细、不重复计入合计（请勿将两级相加）。毛额 = 正支出分配；退款 = 负支出分配绝对值；净额 = 毛额 − 退款（以负号表示净支出；退款大于支出时可为正）。"
            : "一级行含其二级子类合计与直接记在一级上的分配；二级行为明细、不重复计入合计（请勿将两级相加）。毛额 = 正收入分配；收入冲回 = 负收入分配绝对值；净额 = 毛额 − 收入冲回（收入冲回大于收入时可为负）。"
        return PDFReportDocument.CategorySection(
            title: isExpense ? "分类汇总 · 支出（\(code)）" : "分类汇总 · 收入（\(code)）",
            offsetColumnTitle: offsetTitle,
            entries: entries,
            totalGrossText: money(breakdown.totalGrossMinor, code: code),
            totalOffsetText: money(breakdown.totalOffsetMinor, code: code),
            totalNetText: money(totalSigned, code: code, signed: true),
            totalNetIsNegative: totalSigned < 0,
            emptyText: isExpense ? "本期无支出分类记录。" : "本期无收入分类记录。",
            footnote: footnote
        )
    }

    // MARK: - Detail row helpers

    private static func shortKindTitle(for tx: TransactionAggregate) -> String {
        switch tx.kind {
        case .expense: return "支出"
        case .income: return "收入"
        case .transfer: return "转账"
        case .adjustment: return "调整"
        // Short labels keep the narrow "类型" column on one line; the full XLSX label is "退款 / 冲回".
        case .refund: return (tx.refundDetails?.originalKind ?? .expense) == .income ? "冲回" : "退款"
        case .sharedExpense: return "分账"
        case .sharedSettlement: return "结算"
        }
    }

    private static func detailAccountText(
        for tx: TransactionAggregate,
        accountsByID: [UUID: Account],
        counterpartiesByID: [UUID: Counterparty]
    ) -> String {
        func accountName(_ id: UUID?) -> String {
            guard let id else { return "未知账户" }
            return accountsByID[id]?.name ?? "未知账户"
        }
        if tx.kind == .transfer, let details = tx.transferDetails {
            return "\(accountName(details.sourceAccountID)) → \(accountName(details.targetAccountID))"
        }
        if tx.kind == .sharedExpense,
           let shared = tx.sharedExpenseDetails,
           shared.payerKind == .otherPaid {
            let payer = shared.payerCounterpartyID.flatMap { counterpartiesByID[$0]?.name } ?? "垫付人"
            return "应付 · \(payer)垫付"
        }
        if let posting = tx.postings.first(where: { $0.role == .account }) ?? tx.postings.first {
            return accountName(posting.accountID)
        }
        return "—"
    }

    private static func detailCategoryText(
        for tx: TransactionAggregate,
        code: String,
        currency: Currency,
        categoriesByID: [UUID: Category]
    ) -> String {
        func categoryPath(_ id: UUID) -> String {
            guard let category = categoriesByID[id] else { return "未知分类" }
            if let parentID = category.parentID, let parent = categoriesByID[parentID] {
                return "\(parent.name) / \(category.name)"
            }
            return category.name
        }
        let allocations = tx.allocations.filter { $0.currencyCode.uppercased() == code }
        if !allocations.isEmpty {
            var parts: [String] = []
            for allocation in allocations {
                let amount = LedgerAmountText.string(
                    fromMinor: allocation.signedAmountMinor,
                    exponent: currency.minorUnit
                )
                var text = "\(categoryPath(allocation.categoryID)) \(amount)"
                switch allocation.direction {
                case .expense:
                    if tx.kind == .transfer { text = "手续费：\(text)" }
                    if allocation.signedAmountMinor < 0 { text += "（退款冲减）" }
                case .income:
                    if allocation.signedAmountMinor < 0 { text += "（收入冲回）" }
                }
                parts.append(text)
            }
            return parts.joined(separator: "；")
        }
        // No allocation in the report currency: describe the non-P&L nature of the row.
        switch tx.kind {
        case .transfer:
            return "转账本金"
        case .adjustment:
            return "余额调整"
        case .sharedExpense:
            return "个人分账（\(tx.sharedExpenseDetails?.payerKind.title ?? "分账")）"
        case .sharedSettlement:
            return "分账结算（\(tx.settlementDetails?.direction.title ?? "结算")）"
        case .expense, .income, .refund:
            return "—"
        }
    }

    private static func detailPartyText(
        for tx: TransactionAggregate,
        counterpartiesByID: [UUID: Counterparty],
        tagsByID: [UUID: Tag]
    ) -> String {
        let counterpartyID = tx.counterpartyID
            ?? tx.sharedExpenseDetails?.payerCounterpartyID
            ?? (tx.kind == .sharedSettlement ? tx.settlementDetails?.counterpartyID : nil)
        var lines: [String] = []
        if let counterpartyID {
            lines.append(counterpartiesByID[counterpartyID]?.name ?? "未知交易对象")
        }
        let tagNames = tx.tagIDs.map { tagsByID[$0]?.name ?? "未知标签" }
        if !tagNames.isEmpty {
            lines.append("标签：" + tagNames.joined(separator: "、"))
        }
        return lines.isEmpty ? "—" : lines.joined(separator: "\n")
    }

    /// Signed P&L effect of one transaction in the report currency:
    /// income allocations add, expense allocations subtract (refunds and reversals carry
    /// their negative sign automatically). Returns nil when the transaction carries no
    /// allocation in this currency (transfers / adjustments / settlement principals).
    private static func reportCurrencyEffect(for tx: TransactionAggregate, code: String) throws -> Int64? {
        var hasAllocation = false
        var incomeTotal: Int64 = 0
        var expenseTotal: Int64 = 0
        for allocation in tx.allocations where allocation.currencyCode.uppercased() == code {
            hasAllocation = true
            if allocation.direction == .income {
                let (sum, overflow) = incomeTotal.addingReportingOverflow(allocation.signedAmountMinor)
                guard !overflow else { throw LedgerExportError.aggregationFailed("收入分配合计溢出。") }
                incomeTotal = sum
            } else {
                let (sum, overflow) = expenseTotal.addingReportingOverflow(allocation.signedAmountMinor)
                guard !overflow else { throw LedgerExportError.aggregationFailed("支出分配合计溢出。") }
                expenseTotal = sum
            }
        }
        guard hasAllocation else { return nil }
        let (negatedExpense, negateOverflow) = Int64(0).subtractingReportingOverflow(expenseTotal)
        guard !negateOverflow else { throw LedgerExportError.aggregationFailed("支出分配合计取反溢出。") }
        let (effect, addOverflow) = incomeTotal.addingReportingOverflow(negatedExpense)
        guard !addOverflow else { throw LedgerExportError.aggregationFailed("交易收支影响溢出。") }
        return effect
    }

    // MARK: - Formatting / sorting / validation helpers

    private static func normalizedCurrencyCode(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LedgerExportError.missingCurrencyForPDF }
        guard let currency = CurrencyCatalog.currency(for: trimmed) else {
            throw LedgerExportError.unsupportedCurrency(code: raw)
        }
        return currency.code
    }

    /// `¥1,234.56` style display (currency symbol, group separators, exact Int64 math).
    private static func money(_ minor: Int64, code: String, signed: Bool = false) -> String {
        CurrencyCatalog.format(minor: minor, currencyCode: code, showSign: signed, includeSymbol: true)
    }

    private static func plain(_ minor: Int64, code: String) -> String {
        CurrencyCatalog.format(minor: minor, currencyCode: code, includeSymbol: false)
    }

    private static func signed(_ minor: Int64, code: String) -> String {
        CurrencyCatalog.format(minor: minor, currencyCode: code, showSign: true, includeSymbol: false)
    }

    private static func categoryStatSort(_ lhs: CategoryStatistic, _ rhs: CategoryStatistic) -> Bool {
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        return lhs.categoryID.uuidString < rhs.categoryID.uuidString
    }

    /// Picks a legible trend bucket unit: uses the requested / auto unit when it yields at
    /// most 60 buckets, otherwise coarsens day → week → month → year.
    private static func chooseTrendUnit(
        range: DateRange,
        requested: DateBucketUnit?,
        calendar: ReportingCalendar
    ) -> DateBucketUnit {
        let order: [DateBucketUnit] = [.day, .week, .month, .year]
        let initial = requested ?? calendar.autoGranularity(for: range)
        guard range.start < range.end else { return initial }
        func fits(_ unit: DateBucketUnit) -> Bool {
            (try? calendar.buckets(in: range, unit: unit, maximum: 60)) != nil
        }
        if fits(initial) { return initial }
        guard let startIndex = order.firstIndex(of: initial) else { return .year }
        for candidate in order[startIndex...] where fits(candidate) {
            return candidate
        }
        return .year
    }

    private static func dictionary<Value>(_ values: [Value], key: KeyPath<Value, UUID>) -> [UUID: Value] {
        var result: [UUID: Value] = [:]
        result.reserveCapacity(values.count)
        for value in values where result[value[keyPath: key]] == nil {
            result[value[keyPath: key]] = value
        }
        return result
    }
}
