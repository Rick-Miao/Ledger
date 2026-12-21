//  SelfTests.swift
//  Fixture-only assertions for the XLSX prototype. Run with `xlsx-tool --self-test`.
//  These complement (not replace) Scripts/verify_xlsx.py, which opens the produced
//  archives with unzip, xmllint and openpyxl.

import Foundation

struct SelfTestFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { "SELF-TEST FAILED: \(message)" }
}

enum SelfTests {
    static func run() throws {
        var checks = 0

        func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) throws {
            if !condition() {
                throw SelfTestFailure(message: "\(message) (SelfTests.swift:\(line))")
            }
            checks += 1
        }

        func expectXLSXError(
            _ label: String,
            line: UInt = #line,
            _ matches: (XLSXError) -> Bool,
            _ body: () throws -> Void
        ) throws {
            do {
                try body()
                throw SelfTestFailure(message: "\(label): expected XLSXError but the write succeeded (line \(line))")
            } catch let error as XLSXError {
                try expect(matches(error), "\(label): unexpected error \(error)")
            }
        }

        func expectLedgerError(
            _ label: String,
            line: UInt = #line,
            _ matches: (LedgerXLSXExportError) -> Bool,
            _ body: () throws -> Void
        ) throws {
            do {
                try body()
                throw SelfTestFailure(message: "\(label): expected LedgerXLSXExportError but the call succeeded (line \(line))")
            } catch let error as LedgerXLSXExportError {
                try expect(matches(error), "\(label): unexpected error \(error)")
            }
        }

        func sheet(
            name: String = "测试",
            columns: [XLSXColumn] = [XLSXColumn("值", width: 16)],
            rows: [[XLSXCell]] = []
        ) -> XLSXSheet {
            XLSXSheet(name: name, columns: columns, rows: rows)
        }

        let fixedDate = Date(timeIntervalSince1970: 1_797_847_200) // 2026-12-21T10:00:00Z

        // MARK: Exact decimal text (no BinaryFloatingPoint)

        try expect(LedgerAmountText.string(fromMinor: 1_234, exponent: 2) == "12.34", "1234 -> 12.34")
        try expect(LedgerAmountText.string(fromMinor: -1_234, exponent: 2) == "-12.34", "-1234 -> -12.34")
        try expect(LedgerAmountText.string(fromMinor: 0, exponent: 2) == "0.00", "0 -> 0.00")
        try expect(LedgerAmountText.string(fromMinor: 5, exponent: 3) == "0.005", "5 -> 0.005")
        try expect(LedgerAmountText.string(fromMinor: -5, exponent: 3) == "-0.005", "-5 -> -0.005")
        try expect(LedgerAmountText.string(fromMinor: 10, exponent: 2) == "0.10", "10 -> 0.10")
        try expect(LedgerAmountText.string(fromMinor: 100, exponent: 0) == "100", "JPY 100 -> 100")
        try expect(LedgerAmountText.string(fromMinor: 10_123, exponent: 3) == "10.123", "10123 -> 10.123")
        try expect(
            LedgerAmountText.string(fromMinor: 9_007_199_254_740_991, exponent: 2) == "90071992547409.91",
            "2^53-1 -> 90071992547409.91"
        )
        try expect(
            LedgerAmountText.string(fromMinor: 9_007_199_254_740_992, exponent: 2) == "90071992547409.92",
            "2^53 -> 90071992547409.92"
        )
        try expect(
            LedgerAmountText.string(fromMinor: Int64.max, exponent: 0) == "9223372036854775807",
            "Int64.max / JPY -> full digits"
        )
        try expect(
            LedgerAmountText.string(fromMinor: Int64.max, exponent: 3) == "9223372036854775.807",
            "Int64.max / KWD-like -> 9223372036854775.807"
        )
        try expect(
            LedgerAmountText.string(fromMinor: Int64.min, exponent: 2) == "-92233720368547758.08",
            "Int64.min via magnitude -> -92233720368547758.08"
        )
        try expect(LedgerAmountText.isSafeNumeric(9_007_199_254_740_991), "2^53-1 is safe")
        try expect(!LedgerAmountText.isSafeNumeric(9_007_199_254_740_992), "2^53 is unsafe")
        try expect(LedgerAmountText.isSafeNumeric(-9_007_199_254_740_991), "-2^53+1 is safe")
        try expect(!LedgerAmountText.isSafeNumeric(Int64.min), "Int64.min is unsafe")

        // MARK: A1 column names

        try expect(XLSXWriter.columnName(0) == "A", "column 0 = A")
        try expect(XLSXWriter.columnName(25) == "Z", "column 25 = Z")
        try expect(XLSXWriter.columnName(26) == "AA", "column 26 = AA")
        try expect(XLSXWriter.columnName(701) == "ZZ", "column 701 = ZZ")
        try expect(XLSXWriter.columnName(702) == "AAA", "column 702 = AAA")
        try expect(XLSXWriter.columnName(16_383) == "XFD", "column 16383 = XFD")

        // MARK: Writer accepts the exact boundary and writes a real ZIP envelope

        let boundary = XLSXWorkbook(
            sheets: [
                sheet(
                    columns: [XLSXColumn("正边界", width: 22), XLSXColumn("负边界", width: 22), XLSXColumn("零", width: 10)],
                    rows: [[.integer(9_007_199_254_740_991), .integer(-9_007_199_254_740_991), .integer(0)]]
                )
            ]
        )
        let boundaryData = try XLSXWriter.write(boundary)
        try expect(boundaryData.count > 500, "boundary workbook is non-trivial")
        try expect(Array(boundaryData.prefix(4)) == [0x50, 0x4B, 0x03, 0x04], "archive starts with local file header PK\\x03\\x04")
        let eocd = Array(boundaryData.suffix(22))
        try expect(Array(eocd.prefix(4)) == [0x50, 0x4B, 0x05, 0x06], "archive ends with EOCD PK\\x05\\x06")
        try expect(eocd.count == 22 && eocd[20] == 0 && eocd[21] == 0, "EOCD has no comment")
        let boundaryEntryCount = Int(eocd[10]) | (Int(eocd[11]) << 8)
        try expect(boundaryEntryCount == 8, "one-sheet workbook has 8 ZIP entries (7 package parts + 1 worksheet)")

        // MARK: Writer rejects numeric values outside ±(2^53 - 1)

        try expectXLSXError(
            "positive overflow",
            { $0 == .integerOutOfSafeRange(sheet: "测试", row: 2, column: 1, value: 9_007_199_254_740_992) }
        ) {
            _ = try XLSXWriter.write(XLSXWorkbook(sheets: [sheet(rows: [[.integer(9_007_199_254_740_992)]])]))
        }
        try expectXLSXError(
            "negative overflow",
            { $0 == .integerOutOfSafeRange(sheet: "测试", row: 2, column: 1, value: -9_007_199_254_740_992) }
        ) {
            _ = try XLSXWriter.write(XLSXWorkbook(sheets: [sheet(rows: [[.integer(-9_007_199_254_740_992)]])]))
        }
        try expectXLSXError(
            "Int64.max overflow",
            { $0 == .integerOutOfSafeRange(sheet: "测试", row: 2, column: 1, value: Int64.max) }
        ) {
            _ = try XLSXWriter.write(XLSXWorkbook(sheets: [sheet(rows: [[.integer(Int64.max)]])]))
        }
        try expectXLSXError(
            "Int64.min overflow",
            { $0 == .integerOutOfSafeRange(sheet: "测试", row: 2, column: 1, value: Int64.min) }
        ) {
            _ = try XLSXWriter.write(XLSXWorkbook(sheets: [sheet(rows: [[.integer(Int64.min)]])]))
        }

        // MARK: Text length limits (32,767 UTF-16 units per cell)

        try expectXLSXError(
            "text too long",
            { $0 == .textTooLong(sheet: "测试", row: 2, column: 1, length: 32_768) }
        ) {
            let text = String(repeating: "账", count: 32_768)
            _ = try XLSXWriter.write(XLSXWorkbook(sheets: [sheet(rows: [[.text(text)]])]))
        }
        let maxLengthText = String(repeating: "账", count: 32_767)
        let maxLengthData = try XLSXWriter.write(XLSXWorkbook(sheets: [sheet(rows: [[.text(maxLengthText)]])]))
        try expect(maxLengthData.count > 90_000, "32,767 CJK chars are accepted and written")

        // MARK: Sheet-name / structure validation

        func nameError(_ name: String) -> (XLSXError) -> Bool {
            { error in
                if case .invalidSheetName(let reported, _) = error { return reported == name }
                return false
            }
        }
        for badName in ["a/b", "a:b", "a*b", "a?b", "a[b", "a]b", "a\\b", "'abc'", "abc'", String(repeating: "长", count: 32)] {
            try expectXLSXError("invalid sheet name \(badName)", nameError(badName)) {
                _ = try XLSXWriter.write(XLSXWorkbook(sheets: [sheet(name: badName)]))
            }
        }
        try expectXLSXError("empty sheet name", nameError("")) {
            _ = try XLSXWriter.write(XLSXWorkbook(sheets: [sheet(name: "")]))
        }
        try expectXLSXError("duplicate sheet names (case-insensitive)", { $0 == .duplicateSheetName(name: "sheet") }) {
            _ = try XLSXWriter.write(XLSXWorkbook(sheets: [sheet(name: "Sheet"), sheet(name: "sheet")]))
        }
        try expectXLSXError("no sheets", { $0 == .noSheets }) {
            _ = try XLSXWriter.write(XLSXWorkbook(sheets: []))
        }
        try expectXLSXError("no columns", { $0 == .noColumns(sheet: "测试") }) {
            _ = try XLSXWriter.write(XLSXWorkbook(sheets: [XLSXSheet(name: "测试", columns: [], rows: [])]))
        }
        try expectXLSXError(
            "row wider than header",
            { $0 == .rowColumnMismatch(sheet: "测试", row: 2, expected: 1, actual: 2) }
        ) {
            _ = try XLSXWriter.write(XLSXWorkbook(sheets: [sheet(rows: [[.text("a"), .text("b")]])]))
        }
        for badWidth in [0.0, -1.0, 300.0, Double.nan, Double.infinity] {
            try expectXLSXError("invalid width \(badWidth)", {
                if case .invalidColumnWidth(let sheetName, let column, _) = $0 {
                    return sheetName == "测试" && column == 1
                }
                return false
            }) {
                _ = try XLSXWriter.write(XLSXWorkbook(sheets: [sheet(columns: [XLSXColumn("值", width: badWidth)])]))
            }
        }
        try expectXLSXError("too many columns", {
            if case .tooManyColumns(let sheetName, let count) = $0 {
                return sheetName == "测试" && count == 16_385
            }
            return false
        }) {
            let columns = (0..<16_385).map { XLSXColumn("c\($0)", width: 10) }
            _ = try XLSXWriter.write(XLSXWorkbook(sheets: [XLSXSheet(name: "测试", columns: columns, rows: [])]))
        }

        // MARK: 31-character sheet name is accepted; short row is padded with styled blanks

        let maxName = String(repeating: "长", count: 31)
        let padded = XLSXWorkbook(
            sheets: [
                XLSXSheet(
                    name: maxName,
                    columns: [XLSXColumn("甲", width: 10), XLSXColumn("乙", width: 10), XLSXColumn("丙", width: 10)],
                    rows: [[.text("only one")], []]
                )
            ]
        )
        let paddedData = try XLSXWriter.write(padded)
        try expect(paddedData.count > 500, "31-char sheet name and short rows accepted")
        let emptyWorkbook = XLSXWorkbook(sheets: [sheet()])
        let emptyData = try XLSXWriter.write(emptyWorkbook)
        try expect(emptyData.count > 500, "header-only workbook accepted")

        // MARK: Ledger exporter — sample workbook structure and arithmetic

        let sampleExport = SampleFixture.makeSampleExport()
        let sampleWorkbook = try LedgerXLSXExporter.workbook(for: sampleExport)
        try expect(
            sampleWorkbook.sheets.map(\.name) == ["账单明细", "账户资金变动", "分币种收支汇总", "分类汇总"],
            "four Ledger sheets in fixed order"
        )
        try expect(sampleWorkbook.sheets[0].rows.count == 9, "9 账单明细 rows")
        try expect(sampleWorkbook.sheets[1].rows.count == 11, "11 账户资金变动 rows (two transfers have two postings each)")
        try expect(sampleWorkbook.sheets[2].rows.count == 2, "2 currency summary rows (CNY, AUD)")
        try expect(sampleWorkbook.sheets[3].rows.count == 5, "5 category summary rows")
        try expect(sampleWorkbook.sheets[0].columns.count == 19, "账单明细 has 19 columns")
        try expect(sampleWorkbook.sheets[1].columns.count == 12, "账户资金变动 has 12 columns")
        try expect(sampleWorkbook.sheets[2].columns.count == 11, "分币种收支汇总 has 11 columns")
        try expect(sampleWorkbook.sheets[3].columns.count == 13, "分类汇总 has 13 columns")
        try expect(sampleWorkbook.properties.title == "Ledger 账单导出｜2026年11月", "doc title from meta")
        try expect(sampleWorkbook.properties.createdAt == sampleExport.meta.generatedAt, "createdAt from meta")

        func intValue(_ cell: XLSXCell) -> Int64? {
            if case .integer(let value) = cell.value { return value }
            return nil
        }
        func textValue(_ cell: XLSXCell) -> String? {
            if case .text(let value) = cell.value { return value }
            return nil
        }
        func isBlank(_ cell: XLSXCell) -> Bool {
            if case .blank = cell.value { return true }
            return false
        }

        let transactionRows = sampleWorkbook.sheets[0].rows
        let firstTransaction = transactionRows[0]
        try expect(textValue(firstTransaction[0]) == "txn-0001", "first transaction id")
        try expect(textValue(firstTransaction[1]) == "2026-11-01T09:05:00+08:00", "occurredAt formatted in Asia/Shanghai")
        try expect(intValue(firstTransaction[6]) == -1_234, "txn-0001 numeric amount is minor units")
        try expect(textValue(firstTransaction[7]) == "-12.34", "txn-0001 exact text amount")
        try expect(textValue(firstTransaction[18]) == LedgerXLSXExporter.numericStatusOK, "txn-0001 numeric status OK")
        try expect(textValue(firstTransaction[16]) == "+86 138-0000-0000 预订早餐；老板说“马上好”", "formula-prefix note stored as text")
        try expect(textValue(transactionRows[6][16])?.hasPrefix("=") == true, "txn-0007 note keeps leading '=' as text")
        let transferRow = transactionRows[4]
        try expect(intValue(transferRow[11]) == 10_500, "cross-currency target numeric amount")
        try expect(textValue(transferRow[12]) == "105.00", "cross-currency target exact text")
        try expect(textValue(transferRow[10]) == "AUD", "cross-currency target currency")
        try expect(textValue(transactionRows[6][13]) == "餐饮 36.00；日用 24.00", "split category detail")

        let currencyRows = sampleWorkbook.sheets[2].rows
        let cnyRow = currencyRows.first { textValue($0[0]) == "CNY" }
        try expect(cnyRow != nil, "CNY summary row exists")
        if let cnyRow {
            try expect(intValue(cnyRow[1]) == 1_800_000, "CNY income numeric 1800000")
            try expect(textValue(cnyRow[2]) == "18000.00", "CNY income exact 18000.00")
            try expect(intValue(cnyRow[3]) == 96_534, "CNY expense numeric 96534")
            try expect(textValue(cnyRow[4]) == "965.34", "CNY expense exact 965.34")
            try expect(intValue(cnyRow[5]) == 3_000, "CNY refund numeric 3000")
            try expect(intValue(cnyRow[7]) == 1_706_466, "CNY net numeric 1706466")
            try expect(textValue(cnyRow[8]) == "17064.66", "CNY net exact 17064.66")
            try expect(intValue(cnyRow[9]) == 6, "CNY 收支笔数 = 6 (transfer/adjustment excluded)")
        }
        let audRow = currencyRows.first { textValue($0[0]) == "AUD" }
        try expect(audRow != nil, "AUD summary row exists (zero income/expense, no mixed total)")
        if let audRow {
            try expect(intValue(audRow[1]) == 0 && intValue(audRow[3]) == 0 && intValue(audRow[7]) == 0, "AUD summary is all zero")
            try expect(textValue(audRow[2]) == "0.00" && textValue(audRow[8]) == "0.00", "AUD exact zero text")
            try expect(intValue(audRow[9]) == 0, "AUD 收支笔数 = 0")
        }
        let categoryRows = sampleWorkbook.sheets[3].rows
        let categoryNetSum = categoryRows.compactMap { intValue($0[9]) }.reduce(Int64(0), +)
        try expect(categoryNetSum == 1_706_466, "category net sum reconciles with CNY net income")
        let foodRow = categoryRows.first { textValue($0[1]) == "餐饮" }
        try expect(foodRow != nil, "餐饮 category row exists")
        if let foodRow {
            try expect(intValue(foodRow[5]) == 4_834, "餐饮 expense numeric 4834")
            try expect(intValue(foodRow[9]) == -4_834, "餐饮 net numeric -4834")
            try expect(intValue(foodRow[11]) == 2, "餐饮 entry count 2")
        }
        let shoppingRow = categoryRows.first { textValue($0[1]) == "购物" }
        try expect(shoppingRow != nil, "购物 category row exists")
        if let shoppingRow {
            try expect(intValue(shoppingRow[5]) == 88_800 && intValue(shoppingRow[7]) == 3_000, "购物 expense 88800 / refund 3000")
            try expect(intValue(shoppingRow[9]) == -85_800, "购物 net -85800")
            try expect(intValue(shoppingRow[11]) == 2, "购物 entry count 2")
        }

        // Every numeric cell in the sample is inside the safe integer range.
        let sampleNumericValues: [Int64] = sampleWorkbook.sheets
            .flatMap(\.rows)
            .flatMap { $0 }
            .compactMap(intValue)
        try expect(!sampleNumericValues.isEmpty, "sample has numeric cells")
        try expect(
            sampleNumericValues.allSatisfy { LedgerAmountText.isSafeNumeric($0) },
            "all numeric cells in sample are within ±(2^53 - 1)"
        )

        // MARK: Ledger exporter — unsafe amounts fall back to exact text only

        let edgeExport = SampleFixture.makeEdgeExport()
        let edgeWorkbook = try LedgerXLSXExporter.workbook(for: edgeExport)
        let edgeTransactions = edgeWorkbook.sheets[0].rows
        func edgeRow(_ id: String) -> [XLSXCell] {
            edgeTransactions.first { textValue($0[0]) == id } ?? []
        }
        let safeEdge = edgeRow("edge-0001")
        try expect(intValue(safeEdge[6]) == 9_007_199_254_740_991, "edge-0001 keeps 2^53-1 numeric")
        try expect(textValue(safeEdge[7]) == "90071992547409.91", "edge-0001 exact text 90071992547409.91")
        try expect(textValue(safeEdge[18]) == LedgerXLSXExporter.numericStatusOK, "edge-0001 status OK")
        let overEdge = edgeRow("edge-0002")
        try expect(isBlank(overEdge[6]), "edge-0002 numeric cell is blank (2^53 is unsafe)")
        try expect(textValue(overEdge[7]) == "90071992547409.92", "edge-0002 exact text keeps full precision")
        try expect(textValue(overEdge[18]) == LedgerXLSXExporter.numericStatusOverflow, "edge-0002 status warns overflow")
        let int64MaxEdge = edgeRow("edge-0003")
        try expect(isBlank(int64MaxEdge[6]), "edge-0003 Int64.max numeric cell is blank")
        try expect(textValue(int64MaxEdge[7]) == "9223372036854775807", "edge-0003 JPY exact text keeps all digits")
        let int64MinEdge = edgeRow("edge-0006")
        try expect(isBlank(int64MinEdge[6]), "edge-0006 Int64.min numeric cell is blank")
        try expect(textValue(int64MinEdge[7]) == "-92233720368547758.08", "edge-0006 Int64.min exact text correct")
        let kwdEdge = edgeRow("edge-0004")
        try expect(intValue(kwdEdge[6]) == -10_123, "edge-0004 KWD numeric -10123")
        try expect(textValue(kwdEdge[7]) == "-10.123", "edge-0004 KWD exact -10.123")
        let bhdEdge = edgeRow("edge-0005")
        try expect(isBlank(bhdEdge[6]), "edge-0005 Int64.max BHD numeric blank")
        try expect(textValue(bhdEdge[7]) == "-9223372036854775.807", "edge-0005 BHD exact text")
        let cadEdge = edgeRow("edge-0007")
        try expect(intValue(cadEdge[6]) == -9_007_199_254_740_991, "edge-0007 negative safe boundary numeric")
        try expect(textValue(cadEdge[7]) == "-90071992547409.91", "edge-0007 negative safe boundary exact")

        let edgeNumericValues: [Int64] = edgeWorkbook.sheets
            .flatMap(\.rows)
            .flatMap { $0 }
            .compactMap(intValue)
        try expect(
            edgeNumericValues.allSatisfy { LedgerAmountText.isSafeNumeric($0) },
            "no numeric cell in the edge workbook exceeds ±(2^53 - 1)"
        )

        let edgeCurrencyRows = edgeWorkbook.sheets[2].rows
        let eurSummary = edgeCurrencyRows.first { textValue($0[0]) == "EUR" }
        try expect(eurSummary != nil, "EUR edge summary row exists")
        if let eurSummary {
            try expect(isBlank(eurSummary[1]), "EUR income numeric blank (2^53)")
            try expect(textValue(eurSummary[2]) == "90071992547409.92", "EUR income exact text")
            try expect(isBlank(eurSummary[7]), "EUR net numeric blank")
            try expect(textValue(eurSummary[8]) == "90071992547409.92", "EUR net exact text")
            try expect(textValue(eurSummary[10]) == LedgerXLSXExporter.numericStatusOverflow, "EUR summary status overflow")
        }
        let usdSummary = edgeCurrencyRows.first { textValue($0[0]) == "USD" }
        try expect(usdSummary != nil, "USD edge summary row exists")
        if let usdSummary {
            try expect(intValue(usdSummary[1]) == 9_007_199_254_740_991, "USD income = 2^53-1 numeric")
            try expect(intValue(usdSummary[3]) == 1, "USD expense 1")
            try expect(intValue(usdSummary[7]) == 9_007_199_254_740_990, "USD net = 2^53-2 numeric")
            try expect(textValue(usdSummary[10]) == LedgerXLSXExporter.numericStatusOK, "USD summary status OK despite huge numbers")
        }
        let chfSummary = edgeCurrencyRows.first { textValue($0[0]) == "CHF" }
        try expect(chfSummary != nil, "CHF zero summary row exists")
        if let chfSummary {
            try expect(intValue(chfSummary[1]) == 0 && intValue(chfSummary[9]) == 0, "CHF summary zero (adjustment not 收支)")
            try expect(textValue(chfSummary[10]) == LedgerXLSXExporter.numericStatusOK, "CHF zero summary status OK")
        }

        // MARK: Ledger exporter — overflow and validation errors

        let overflowMeta = LedgerXLSXExportMeta(
            reportTitle: "溢出测试", scopeDescription: "", reportingTimeZoneIdentifier: "UTC", generatedAt: fixedDate
        )
        let overflowExport = LedgerXLSXExport(
            meta: overflowMeta,
            currencySummaries: [
                LedgerXLSXCurrencySummaryRow(
                    currencyCode: "CNY", currencyExponent: 2,
                    incomeMinor: Int64.max, expenseMinor: 0, refundMinor: 1, transactionCount: 1
                )
            ]
        )
        try expectLedgerError("net income overflow", { $0 == .amountOverflow(currencyCode: "CNY", field: "净收支") }) {
            _ = try LedgerXLSXExporter.workbook(for: overflowExport)
        }
        let negativeExport = LedgerXLSXExport(
            meta: overflowMeta,
            currencySummaries: [
                LedgerXLSXCurrencySummaryRow(
                    currencyCode: "CNY", currencyExponent: 2,
                    incomeMinor: 0, expenseMinor: -1, refundMinor: 0, transactionCount: 1
                )
            ]
        )
        try expectLedgerError("negative aggregate", {
            if case .negativeAggregate(let currency, let field, let value) = $0 {
                return currency == "CNY" && field == "支出" && value == -1
            }
            return false
        }) {
            _ = try LedgerXLSXExporter.workbook(for: negativeExport)
        }
        let badTimeZoneExport = LedgerXLSXExport(
            meta: LedgerXLSXExportMeta(
                reportTitle: "时区测试", scopeDescription: "", reportingTimeZoneIdentifier: "Mars/Olympus", generatedAt: fixedDate
            )
        )
        try expectLedgerError("invalid time zone", { $0 == .invalidReportingTimeZone("Mars/Olympus") }) {
            _ = try LedgerXLSXExporter.workbook(for: badTimeZoneExport)
        }
        let badExponentExport = LedgerXLSXExport(
            meta: overflowMeta,
            currencySummaries: [
                LedgerXLSXCurrencySummaryRow(
                    currencyCode: "CNY", currencyExponent: 7,
                    incomeMinor: 0, expenseMinor: 0, refundMinor: 0, transactionCount: 0
                )
            ]
        )
        try expectLedgerError("unsupported exponent", { $0 == .invalidCurrencyExponent(currencyCode: "CNY", exponent: 7) }) {
            _ = try LedgerXLSXExporter.workbook(for: badExponentExport)
        }

        // MARK: Empty export keeps all four sheets with headers only

        let emptyExport = SampleFixture.makeEmptyExport()
        let emptyExportWorkbook = try LedgerXLSXExporter.workbook(for: emptyExport)
        try expect(emptyExportWorkbook.sheets.count == 4, "empty export still has four sheets")
        try expect(emptyExportWorkbook.sheets.allSatisfy { $0.rows.isEmpty }, "empty export has zero data rows")
        try expect(emptyExportWorkbook.sheets.allSatisfy { !$0.columns.isEmpty }, "empty export keeps headers")
        let emptyExportData = try LedgerXLSXExporter.data(for: emptyExport)
        try expect(emptyExportData.count > 1_000, "empty export is a real archive")

        // MARK: Sample + edge + empty archives serialise successfully

        let sampleData = try LedgerXLSXExporter.data(for: sampleExport)
        let edgeData = try LedgerXLSXExporter.data(for: edgeExport)
        try expect(sampleData.count > 8_000, "sample archive is non-trivial")
        try expect(edgeData.count > sampleData.count, "edge archive is larger than sample (long/control text)")
        for (label, data) in [("sample", sampleData), ("edge", edgeData), ("empty", emptyExportData)] {
            let end = Array(data.suffix(22))
            try expect(
                Array(end.prefix(4)) == [0x50, 0x4B, 0x05, 0x06],
                "\(label) archive ends with EOCD"
            )
        }
        let sampleEntryCount = Int(Array(sampleData.suffix(22))[10]) | (Int(Array(sampleData.suffix(22))[11]) << 8)
        try expect(sampleEntryCount == 11, "sample archive has 11 entries (7 package parts + 4 worksheets)")

        print("SELF-TEST OK — \(checks) assertions passed")
    }
}
