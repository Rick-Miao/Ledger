import Foundation
import Testing
import PDFKit
@testable import LedgerCore

// `Category` / `Tag` collide with Objective-C runtime `Category` and Testing's `Tag` when
// Foundation + Testing are imported together; bind to the LedgerCore domain types.
private typealias Category = LedgerCore.Category
private typealias Tag = LedgerCore.Tag

// ============================================================================
// MARK: - Shared test helpers
// ============================================================================

private func shanghai(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}

private func fixedUUID(_ suffix: String) -> UUID {
    UUID(uuidString: "00000000-0000-0000-0000-\(suffix)")!
}

/// Deterministic transaction logical IDs for the golden fixture: tx 1 → ...000000000001.
private func exportTxID(_ number: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!
}

// MARK: - Minimal ZIP (STORE) reader + sheet XML parser for assertions

/// Reads a STORE-only ZIP archive (the writer never compresses). Returns entry name → bytes.
private func readStoredZip(_ data: Data) -> [String: Data]? {
    let bytes = [UInt8](data)
    guard bytes.count >= 22 else { return nil }

    func u16(_ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }
    func u32(_ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    var eocd = -1
    var scan = bytes.count - 22
    while scan >= 0 {
        if u32(scan) == 0x0605_4B50 {
            eocd = scan
            break
        }
        scan -= 1
    }
    guard eocd >= 0 else { return nil }

    let entryCount = Int(u16(eocd + 10))
    let centralDirectoryOffset = Int(u32(eocd + 16))
    var cursor = centralDirectoryOffset
    var result: [String: Data] = [:]

    for _ in 0..<entryCount {
        guard cursor + 46 <= bytes.count, u32(cursor) == 0x0201_4B50 else { return nil }
        let method = u16(cursor + 10)
        let compressedSize = Int(u32(cursor + 20))
        let uncompressedSize = Int(u32(cursor + 24))
        let nameLength = Int(u16(cursor + 28))
        let extraLength = Int(u16(cursor + 30))
        let commentLength = Int(u16(cursor + 32))
        let localHeaderOffset = Int(u32(cursor + 42))
        guard cursor + 46 + nameLength <= bytes.count else { return nil }
        let nameBytes = bytes[(cursor + 46)..<(cursor + 46 + nameLength)]
        let name = String(decoding: nameBytes, as: UTF8.self)
        guard method == 0, compressedSize == uncompressedSize else { return nil }
        guard localHeaderOffset + 30 <= bytes.count, u32(localHeaderOffset) == 0x0403_4B50 else { return nil }
        let localNameLength = Int(u16(localHeaderOffset + 26))
        let localExtraLength = Int(u16(localHeaderOffset + 28))
        let dataStart = localHeaderOffset + 30 + localNameLength + localExtraLength
        guard dataStart + compressedSize <= bytes.count else { return nil }
        result[name] = Data(bytes[dataStart..<(dataStart + compressedSize)])
        cursor += 46 + nameLength + extraLength + commentLength
    }
    return result
}

private struct TestSheetCell {
    let ref: String
    let type: String?
    let style: String?
    let value: String?
}

private final class TestSheetXMLParser: NSObject, XMLParserDelegate {
    private(set) var cells: [String: TestSheetCell] = [:]
    private(set) var rowCount = 0
    private var currentRef: String?
    private var currentType: String?
    private var currentStyle: String?
    private var currentValue: String?
    private var captureElement: String?
    private var buffer = ""

    func parse(_ data: Data) -> [String: TestSheetCell] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        _ = parser.parse()
        return cells
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName == "row" {
            rowCount += 1
        } else if elementName == "c" {
            currentRef = attributeDict["r"]
            currentType = attributeDict["t"]
            currentStyle = attributeDict["s"]
            currentValue = nil
        } else if elementName == "v" || elementName == "t" {
            if currentRef != nil {
                captureElement = elementName
                buffer = ""
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if captureElement != nil { buffer += string }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if (elementName == "v" || elementName == "t"), captureElement == elementName {
            currentValue = (currentValue ?? "") + buffer
            captureElement = nil
            buffer = ""
        } else if elementName == "c", let ref = currentRef {
            cells[ref] = TestSheetCell(ref: ref, type: currentType, style: currentStyle, value: currentValue)
            currentRef = nil
            currentType = nil
            currentStyle = nil
            currentValue = nil
        }
    }
}

private struct ParsedSheet {
    let cells: [String: TestSheetCell]
    let rowCount: Int
    let xml: String
}

private func parseSheet(_ zip: [String: Data], _ index: Int) throws -> ParsedSheet {
    let data = try #require(zip["xl/worksheets/sheet\(index).xml"])
    let parser = TestSheetXMLParser()
    let cells = parser.parse(data)
    return ParsedSheet(cells: cells, rowCount: parser.rowCount, xml: String(decoding: data, as: UTF8.self))
}

/// 1-based column index → Excel column letters (A, B, ..., Z, AA, ...).
private func columnLetters(_ column: Int) -> String {
    var n = column
    var result = ""
    while n > 0 {
        let remainder = (n - 1) % 26
        result = String(UnicodeScalar(UInt8(65 + remainder))) + result
        n = (n - 1) / 26
    }
    return result
}

private func cellRef(_ column: Int, _ row: Int) -> String {
    "\(columnLetters(column))\(row)"
}

private func cellText(_ sheet: ParsedSheet, _ column: Int, _ row: Int) -> String? {
    sheet.cells[cellRef(column, row)]?.value
}

private func cellInt(_ sheet: ParsedSheet, _ column: Int, _ row: Int) -> Int64? {
    guard let raw = sheet.cells[cellRef(column, row)]?.value else { return nil }
    return Int64(raw)
}

private func workbookSheetNames(_ zip: [String: Data]) throws -> [String] {
    let workbookData = try #require(zip["xl/workbook.xml"])
    let xml = String(decoding: workbookData, as: UTF8.self)
    var names: [String] = []
    var searchStart = xml.startIndex
    while let range = xml.range(of: "<sheet ", range: searchStart..<xml.endIndex) {
        let rest = xml[range.upperBound...]
        if let nameStart = rest.range(of: "name=\""),
           let nameEnd = rest[nameStart.upperBound...].firstIndex(of: "\"") {
            names.append(String(rest[nameStart.upperBound..<nameEnd]))
        }
        searchStart = range.upperBound
    }
    return names
}

// MARK: - PDF helpers

private func compactWhitespace(_ text: String) -> String {
    String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
}

private func pdfDocumentAndPages(_ data: Data) throws -> (PDFDocument, [String]) {
    let document = try #require(PDFDocument(data: data))
    var pages: [String] = []
    for index in 0..<document.pageCount {
        pages.append(document.page(at: index)?.string ?? "")
    }
    return (document, pages)
}

// ============================================================================
// MARK: - Golden fixture (real LedgerCore domain models; hand-computed expectations)
// ============================================================================

private struct ExportFixture {
    let calendar: ReportingCalendar
    let range: DateRange
    let accounts: [Account]
    let categories: [Category]
    let tags: [Tag]
    let counterparties: [Counterparty]
    let transactions: [TransactionAggregate]

    let cash: Account
    let bank: Account
    let credit: Account
    let audAccount: Account
    let receivable: Account
    let payable: Account

    let food: Category
    let breakfast: Category
    let shopping: Category
    let daily: Category
    let feeCategory: Category
    let salary: Category
    let otherIncome: Category

    let travel: Tag
    let reimburse: Tag
    let tagFormula: Tag
    let tagWeird: Tag

    let laowang: Counterparty
    let jia: Counterparty
    let yi: Counterparty

    let txIDs: [Int: UUID]

    var cnyTransactions: [TransactionAggregate] {
        transactions.filter { $0.currencyCodes.contains("CNY") }
    }

    var audTransactions: [TransactionAggregate] {
        transactions.filter { $0.currencyCodes.contains("AUD") }
    }
}

private func exportAllocation(
    _ category: Category,
    _ amount: Int64,
    currency: String = "CNY",
    note: String? = nil,
    originalAllocationID: UUID? = nil
) -> Allocation {
    Allocation(
        categoryID: category.id,
        direction: category.direction,
        currencyCode: currency,
        signedAmountMinor: amount,
        note: note,
        originalAllocationID: originalAllocationID
    )
}

private func exportTx(
    _ id: UUID,
    _ kind: TransactionKind,
    at date: Date,
    note: String? = nil,
    counterpartyID: UUID? = nil,
    tagIDs: [UUID] = [],
    postings: [Posting],
    allocations: [Allocation] = [],
    originalTransactionID: UUID? = nil,
    transferDetails: TransferDetails? = nil,
    adjustmentDetails: AdjustmentDetails? = nil,
    refundDetails: RefundDetails? = nil,
    sharedExpenseDetails: SharedExpenseDetails? = nil,
    settlementDetails: SharedSettlementDetails? = nil
) -> TransactionAggregate {
    TransactionAggregate(
        logicalID: id,
        kind: kind,
        occurredAt: date,
        eventTimeZoneID: "Asia/Shanghai",
        note: note,
        counterpartyID: counterpartyID,
        tagIDs: tagIDs,
        postings: postings,
        allocations: allocations,
        originalTransactionID: originalTransactionID,
        transferDetails: transferDetails,
        adjustmentDetails: adjustmentDetails,
        refundDetails: refundDetails,
        sharedExpenseDetails: sharedExpenseDetails,
        settlementDetails: settlementDetails,
        createdAt: date,
        updatedAt: date
    )
}

/// 22 transactions across June 2026 (Asia/Shanghai) covering: expense, split expense, income,
/// income reversal, expense refund, same-currency & cross-currency transfer, merged and
/// separate transfer fee postings, balance adjustment, shared expense (both payer kinds)
/// and shared settlements, plus two other currencies (AUD) and formula-prefixed text.
/// All expected totals below are hand-computed in the test comments (not produced by the
/// builder under test).
private func makeExportFixture() -> ExportFixture {
    let calendar = try! ReportingCalendar(timeZoneID: "Asia/Shanghai", firstWeekday: 2)
    let range = DateRange(start: shanghai(2026, 6, 1), end: shanghai(2026, 7, 1))
    let opening = shanghai(2026, 1, 1)
    let typeID = fixedUUID("0000000000aa")

    let cash = Account(
        id: fixedUUID("0000000000a1"), name: "现金", typeID: typeID, currencyCode: "CNY",
        initialBalanceMinor: 100_000, openingDate: opening, sortOrder: 0
    )
    let bank = Account(
        id: fixedUUID("0000000000a2"), name: "招商银行", typeID: typeID, currencyCode: "CNY",
        initialBalanceMinor: 500_000, openingDate: opening, sortOrder: 1
    )
    let credit = Account(
        id: fixedUUID("0000000000a3"), name: "信用卡", typeID: typeID, currencyCode: "CNY",
        initialBalanceMinor: -20_000, openingDate: opening, sortOrder: 2
    )
    let audAccount = Account(
        id: fixedUUID("0000000000a4"), name: "澳洲账户", typeID: typeID, currencyCode: "AUD",
        initialBalanceMinor: 10_000, openingDate: opening, sortOrder: 3
    )
    let receivable = Account(
        id: fixedUUID("0000000000a5"), name: "分账应收（CNY）", typeID: typeID, currencyCode: "CNY",
        initialBalanceMinor: 0, openingDate: opening, sortOrder: 90, systemKind: .receivable
    )
    let payable = Account(
        id: fixedUUID("0000000000a6"), name: "分账应付（CNY）", typeID: typeID, currencyCode: "CNY",
        initialBalanceMinor: 0, openingDate: opening, sortOrder: 91, systemKind: .payable
    )
    let accounts = [cash, bank, credit, audAccount, receivable, payable]

    let food = Category(id: fixedUUID("0000000000c1"), name: "餐饮", direction: .expense, sortOrder: 0)
    let breakfast = Category(id: fixedUUID("0000000000c2"), name: "早餐", direction: .expense, parentID: food.id, sortOrder: 0)
    let shopping = Category(id: fixedUUID("0000000000c3"), name: "购物", direction: .expense, sortOrder: 1)
    let daily = Category(id: fixedUUID("0000000000c4"), name: "日用品", direction: .expense, sortOrder: 2)
    let feeCategory = Category(id: fixedUUID("0000000000c5"), name: "手续费", direction: .expense, sortOrder: 3)
    let salary = Category(id: fixedUUID("0000000000c6"), name: "工资", direction: .income, sortOrder: 0)
    let otherIncome = Category(id: fixedUUID("0000000000c7"), name: "其他收入", direction: .income, sortOrder: 1)
    let categories = [food, breakfast, shopping, daily, feeCategory, salary, otherIncome]

    let travel = Tag(id: fixedUUID("0000000000d1"), name: "旅行")
    let reimburse = Tag(id: fixedUUID("0000000000d2"), name: "报销")
    let tagFormula = Tag(id: fixedUUID("0000000000d3"), name: "=SUM(A1:A2)")
    let tagWeird = Tag(id: fixedUUID("0000000000d4"), name: "_x000A_")
    let tags = [travel, reimburse, tagFormula, tagWeird]

    let laowang = Counterparty(id: fixedUUID("0000000000e1"), name: "老王", kind: .merchant)
    let jia = Counterparty(id: fixedUUID("0000000000e2"), name: "甲", kind: .person)
    let yi = Counterparty(id: fixedUUID("0000000000e3"), name: "乙", kind: .person)
    let counterparties = [laowang, jia, yi]

    let jiaParticipantID = fixedUUID("0000000000b1")
    let yiParticipantID = fixedUUID("0000000000b2")
    let shoppingAllocID = fixedUUID("0000000000f1")
    let otherIncomeAllocID = fixedUUID("0000000000f2")

    func posting(_ account: Account, _ amount: Int64, _ role: PostingRole = .account, currency: String? = nil) -> Posting {
        Posting(accountID: account.id, currencyCode: currency ?? account.currencyCode, signedAmountMinor: amount, role: role)
    }

    var txs: [TransactionAggregate] = []
    var txIDs: [Int: UUID] = [:]
    for number in 1...22 { txIDs[number] = exportTxID(number) }

    // 1. Jun 1: expense 36.00 · 早餐 (child of 餐饮)
    txs.append(exportTx(
        txIDs[1]!, .expense, at: shanghai(2026, 6, 1, 9, 5),
        note: "早餐：豆浆油条", counterpartyID: laowang.id, tagIDs: [travel.id],
        postings: [posting(cash, -3_600)],
        allocations: [exportAllocation(breakfast, 3_600)]
    ))
    // 2. Jun 3: income 18,000.00 · 工资
    txs.append(exportTx(
        txIDs[2]!, .income, at: shanghai(2026, 6, 3, 12, 30),
        note: "6月工资",
        postings: [posting(bank, 1_800_000)],
        allocations: [exportAllocation(salary, 1_800_000)]
    ))
    // 3. Jun 4: income 200.00 · 其他收入 (reversed in tx 11)
    txs.append(exportTx(
        txIDs[3]!, .income, at: shanghai(2026, 6, 4, 10, 0),
        note: "兼职收入",
        postings: [posting(bank, 20_000)],
        allocations: [Allocation(id: otherIncomeAllocID, categoryID: otherIncome.id, direction: .income, currencyCode: "CNY", signedAmountMinor: 20_000)]
    ))
    // 4. Jun 5: split expense 40.00 = 餐饮 24.00 + 日用品 16.00; XML special characters in note.
    txs.append(exportTx(
        txIDs[4]!, .expense, at: shanghai(2026, 6, 5, 18, 45),
        note: "超市采购 & 日用品 <清单> \"引号\"", tagIDs: [reimburse.id],
        postings: [posting(cash, -4_000)],
        allocations: [exportAllocation(food, 2_400), exportAllocation(daily, 1_600)]
    ))
    // 5. Jun 7: same-currency transfer bank → cash 500.00
    txs.append(exportTx(
        txIDs[5]!, .transfer, at: shanghai(2026, 6, 7, 10, 0),
        note: "取现",
        postings: [posting(bank, -50_000), posting(cash, 50_000)],
        transferDetails: TransferDetails(
            sourceAccountID: bank.id, targetAccountID: cash.id,
            sourceAmountMinor: 50_000, targetAmountMinor: 50_000,
            sourceCurrencyCode: "CNY", targetCurrencyCode: "CNY"
        )
    ))
    // 6. Jun 9: cross-currency transfer cash 100.00 CNY → AUD 21.00
    txs.append(exportTx(
        txIDs[6]!, .transfer, at: shanghai(2026, 6, 9, 8, 15),
        note: "换汇",
        postings: [posting(cash, -10_000), posting(audAccount, 2_100)],
        transferDetails: TransferDetails(
            sourceAccountID: cash.id, targetAccountID: audAccount.id,
            sourceAmountMinor: 10_000, targetAmountMinor: 2_100,
            sourceCurrencyCode: "CNY", targetCurrencyCode: "AUD"
        )
    ))
    // 7. Jun 10 09:00: cross-currency transfer bank 200.00 CNY → AUD 42.00, fee 2.00 CNY on
    //    the same source account (validator merges it into the bank posting: −202.00).
    txs.append(exportTx(
        txIDs[7]!, .transfer, at: shanghai(2026, 6, 10, 9, 0),
        note: "跨境转账含手续费",
        postings: [posting(bank, -20_200), posting(audAccount, 4_200)],
        allocations: [exportAllocation(feeCategory, 200, note: "转账手续费")],
        transferDetails: TransferDetails(
            sourceAccountID: bank.id, targetAccountID: audAccount.id,
            sourceAmountMinor: 20_000, targetAmountMinor: 4_200,
            sourceCurrencyCode: "CNY", targetCurrencyCode: "AUD",
            fee: TransferFeeDetails(accountID: bank.id, currencyCode: "CNY", amountMinor: 200, categoryID: feeCategory.id)
        )
    ))
    // 8. Jun 10 10:00: same-currency transfer bank → cash 50.00 with a separate 1.00 fee
    //    posting on the credit card account (role .fee).
    txs.append(exportTx(
        txIDs[8]!, .transfer, at: shanghai(2026, 6, 10, 10, 0),
        note: "同币种转账含手续费",
        postings: [posting(bank, -5_000), posting(cash, 5_000), posting(credit, -100, .fee)],
        allocations: [exportAllocation(feeCategory, 100, note: "转账手续费")],
        transferDetails: TransferDetails(
            sourceAccountID: bank.id, targetAccountID: cash.id,
            sourceAmountMinor: 5_000, targetAmountMinor: 5_000,
            sourceCurrencyCode: "CNY", targetCurrencyCode: "CNY",
            fee: TransferFeeDetails(accountID: credit.id, currencyCode: "CNY", amountMinor: 100, categoryID: feeCategory.id)
        )
    ))
    // 9. Jun 12: expense 88.80 · 购物 on the credit card; formula-prefixed note + tag.
    txs.append(exportTx(
        txIDs[9]!, .expense, at: shanghai(2026, 6, 12, 20, 10),
        note: "=HYPERLINK(\"http://example.invalid\",\"点我\")", counterpartyID: laowang.id,
        tagIDs: [tagFormula.id, travel.id],
        postings: [posting(credit, -8_880)],
        allocations: [Allocation(id: shoppingAllocID, categoryID: shopping.id, direction: .expense, currencyCode: "CNY", signedAmountMinor: 8_880)]
    ))
    // 10. Jun 15: expense refund 30.00 back to the credit card (offsets 购物).
    txs.append(exportTx(
        txIDs[10]!, .refund, at: shanghai(2026, 6, 15, 14, 20),
        note: "退款：部分退货\n第二行",
        postings: [posting(credit, 3_000)],
        allocations: [exportAllocation(shopping, -3_000, originalAllocationID: shoppingAllocID)],
        originalTransactionID: txIDs[9]!,
        refundDetails: RefundDetails(
            originalTransactionID: txIDs[9]!, originalKind: .expense,
            lines: [RefundLine(originalAllocationID: shoppingAllocID, categoryID: shopping.id, amountMinor: 3_000)]
        )
    ))
    // 11. Jun 16: income reversal 50.00 of tx 3 (negative income allocation).
    txs.append(exportTx(
        txIDs[11]!, .refund, at: shanghai(2026, 6, 16, 11, 0),
        note: "收入冲回",
        postings: [posting(bank, -5_000)],
        allocations: [exportAllocation(otherIncome, -5_000, originalAllocationID: otherIncomeAllocID)],
        originalTransactionID: txIDs[3]!,
        refundDetails: RefundDetails(
            originalTransactionID: txIDs[3]!, originalKind: .income,
            lines: [RefundLine(originalAllocationID: otherIncomeAllocID, categoryID: otherIncome.id, amountMinor: 5_000)]
        )
    ))
    // 12. Jun 18: shared expense (I paid) 300.00; own 100.00 餐饮, 甲 120.00, 乙 80.00.
    txs.append(exportTx(
        txIDs[12]!, .sharedExpense, at: shanghai(2026, 6, 18, 19, 30),
        note: "聚餐我先付", tagIDs: [travel.id],
        postings: [posting(cash, -30_000), posting(receivable, 20_000, .receivable)],
        allocations: [exportAllocation(food, 10_000)],
        sharedExpenseDetails: SharedExpenseDetails(
            payerKind: .iPaid, payerAccountID: cash.id, payerCounterpartyID: nil,
            totalMinor: 30_000, ownMinor: 10_000,
            participants: [
                ShareParticipant(id: jiaParticipantID, counterpartyID: jia.id, allocatedMinor: 12_000),
                ShareParticipant(id: yiParticipantID, counterpartyID: yi.id, allocatedMinor: 8_000),
            ],
            currencyCode: "CNY"
        )
    ))
    // 13. Jun 20: shared settlement — receive 50.00 from 甲 (no P&L allocation).
    txs.append(exportTx(
        txIDs[13]!, .sharedSettlement, at: shanghai(2026, 6, 20, 10, 0),
        note: "甲还部分", counterpartyID: jia.id,
        postings: [posting(cash, 5_000), posting(receivable, -5_000, .receivable)],
        originalTransactionID: txIDs[12]!,
        settlementDetails: SharedSettlementDetails(
            originalTransactionID: txIDs[12]!, participantID: jiaParticipantID,
            counterpartyID: jia.id, direction: .receive, amountMinor: 5_000, currencyCode: "CNY"
        )
    ))
    // 14. Jun 21: shared expense (someone else paid) total 100.00, own 60.00 餐饮, 乙 40.00.
    txs.append(exportTx(
        txIDs[14]!, .sharedExpense, at: shanghai(2026, 6, 21, 9, 0),
        note: "别人先付", counterpartyID: laowang.id,
        postings: [posting(payable, -6_000, .payable)],
        allocations: [exportAllocation(food, 6_000)],
        sharedExpenseDetails: SharedExpenseDetails(
            payerKind: .otherPaid, payerAccountID: nil, payerCounterpartyID: laowang.id,
            totalMinor: 10_000, ownMinor: 6_000,
            participants: [ShareParticipant(id: yiParticipantID, counterpartyID: yi.id, allocatedMinor: 4_000)],
            currencyCode: "CNY"
        )
    ))
    // 15. Jun 22: shared settlement — pay 60.00 to 老王 (no P&L allocation).
    txs.append(exportTx(
        txIDs[15]!, .sharedSettlement, at: shanghai(2026, 6, 22, 16, 0),
        note: "还老王", counterpartyID: laowang.id,
        postings: [posting(cash, -6_000), posting(payable, 6_000, .payable)],
        originalTransactionID: txIDs[14]!,
        settlementDetails: SharedSettlementDetails(
            originalTransactionID: txIDs[14]!, participantID: nil,
            counterpartyID: laowang.id, direction: .pay, amountMinor: 6_000, currencyCode: "CNY"
        )
    ))
    // 16. Jun 24: balance adjustment +20.00 on cash (book 1,064.00 → actual 1,084.00).
    txs.append(exportTx(
        txIDs[16]!, .adjustment, at: shanghai(2026, 6, 24, 23, 0),
        note: "现金盘点", postings: [posting(cash, 2_000)],
        adjustmentDetails: AdjustmentDetails(
            accountID: cash.id, actualBalanceMinor: 108_400, bookBalanceMinor: 106_400,
            differenceMinor: 2_000, reason: "盘点"
        )
    ))
    // 17. Jun 25: AUD expense 15.00 · 餐饮.
    txs.append(exportTx(
        txIDs[17]!, .expense, at: shanghai(2026, 6, 25, 8, 0),
        note: "澳洲咖啡", postings: [posting(audAccount, -1_500)],
        allocations: [exportAllocation(food, 1_500, currency: "AUD")]
    ))
    // 18. Jun 26: AUD income 50.00 · 其他收入.
    txs.append(exportTx(
        txIDs[18]!, .income, at: shanghai(2026, 6, 26, 12, 0),
        note: "澳洲利息", postings: [posting(audAccount, 5_000)],
        allocations: [exportAllocation(otherIncome, 5_000, currency: "AUD")]
    ))
    // 19. Jun 27: expense 12.34 · 餐饮; note starts with '+'.
    txs.append(exportTx(
        txIDs[19]!, .expense, at: shanghai(2026, 6, 27, 12, 0),
        note: "+SUM(A1:A2) 手工记账", tagIDs: [travel.id],
        postings: [posting(cash, -1_234)],
        allocations: [exportAllocation(food, 1_234)]
    ))
    // 20. Jun 28: expense 9.99 · 早餐; note starts with '-'.
    txs.append(exportTx(
        txIDs[20]!, .expense, at: shanghai(2026, 6, 28, 12, 0),
        note: "-2+3 笔误测试", counterpartyID: laowang.id, tagIDs: [reimburse.id],
        postings: [posting(cash, -999)],
        allocations: [exportAllocation(breakfast, 999)]
    ))
    // 21. Jun 29: expense 5.00 · 日用品; note starts with '@'; OOXML ST_Xstring tag.
    txs.append(exportTx(
        txIDs[21]!, .expense, at: shanghai(2026, 6, 29, 18, 0),
        note: "@SUM(A1:A2) 公式前缀", tagIDs: [tagFormula.id, tagWeird.id],
        postings: [posting(cash, -500)],
        allocations: [exportAllocation(daily, 500)]
    ))
    // 22. Jun 30: income 100.00 · 其他收入.
    txs.append(exportTx(
        txIDs[22]!, .income, at: shanghai(2026, 6, 30, 20, 0),
        note: "尾款", postings: [posting(bank, 10_000)],
        allocations: [exportAllocation(otherIncome, 10_000)]
    ))

    return ExportFixture(
        calendar: calendar, range: range, accounts: accounts, categories: categories,
        tags: tags, counterparties: counterparties, transactions: txs,
        cash: cash, bank: bank, credit: credit, audAccount: audAccount,
        receivable: receivable, payable: payable,
        food: food, breakfast: breakfast, shopping: shopping, daily: daily,
        feeCategory: feeCategory, salary: salary, otherIncome: otherIncome,
        travel: travel, reimburse: reimburse, tagFormula: tagFormula, tagWeird: tagWeird,
        laowang: laowang, jia: jia, yi: yi, txIDs: txIDs
    )
}

private func makeFixtureBuilder(_ fixture: ExportFixture) -> LedgerExportDataBuilder {
    LedgerExportDataBuilder(
        transactions: fixture.transactions,
        accounts: fixture.accounts,
        categories: fixture.categories,
        tags: fixture.tags,
        counterparties: fixture.counterparties,
        calendar: fixture.calendar
    )
}

private let exportGeneratedAt = shanghai(2026, 7, 1, 9, 0, 0)

private func makeFixtureOptions(
    currencyCode: String? = nil,
    includeDetails: Bool = true,
    includeCharts: Bool = true,
    range: DateRange? = nil,
    rangeLabel: String? = "2026年6月1日 至 2026年6月30日",
    filterDescription: String? = "全部账户；全部分类；全部类型"
) -> LedgerExportOptions {
    let fixture = makeExportFixture()
    return LedgerExportOptions(
        title: "Ledger 财务报表｜2026年6月",
        subtitle: "2026年6月账期报表",
        range: range ?? fixture.range,
        rangeLabel: rangeLabel,
        currencyCode: currencyCode,
        filterDescription: filterDescription,
        generatedAt: exportGeneratedAt,
        appVersion: "1.0.0-test",
        includeDetails: includeDetails,
        includeCharts: includeCharts,
        trendUnit: nil,
        netWorthTransactions: fixture.transactions
    )
}

// ============================================================================
// MARK: - 1. Builder mapping: real domain data → four-sheet DTO
// ============================================================================

@Suite("Export 数据构建：真实交易 → 四表 DTO 与对账")
struct ExportDataBuilderTests {
    @Test("22 笔真实聚合映射四表：交易明细/资金变动/分币种汇总/分类汇总逐项核对与对账")
    func mapsGoldenFixture() throws {
        let fixture = makeExportFixture()
        let builder = makeFixtureBuilder(fixture)
        let options = makeFixtureOptions()
        let export = try builder.makeXLSXExport(options: options)

        // ---- Meta ----
        #expect(export.meta.reportTitle == options.title)
        #expect(export.meta.reportingTimeZoneIdentifier == "Asia/Shanghai")
        #expect(export.meta.generatedAt == exportGeneratedAt)
        #expect(export.meta.scopeDescription.contains("2026-06-01 00:00 至 2026-07-01 00:00"))
        #expect(export.meta.scopeDescription.contains("Asia/Shanghai"))
        #expect(export.meta.scopeDescription.contains("全部（各币种独立，无混币种合计）"))
        #expect(export.meta.scopeDescription.contains("共 22 笔交易、30 条账户资金变动"))

        // ---- 账单明细: 22 logical transactions, chronological, one row each ----
        #expect(export.transactions.count == 22)
        #expect(export.transactions.map(\.id) == (1...22).map { exportTxID($0).uuidString })
        #expect(Set(export.transactions.map(\.id)).count == 22)

        func txRow(_ number: Int) throws -> LedgerXLSXTransactionRow {
            try #require(export.transactions.first { $0.id == exportTxID(number).uuidString })
        }

        let r1 = try txRow(1)
        #expect(r1.kind == "支出")
        #expect(r1.accountName == "现金")
        #expect(r1.currencyCode == "CNY")
        #expect(r1.currencyExponent == 2)
        #expect(r1.amountMinor == -3_600)
        #expect(r1.categoryDetail == "餐饮 / 早餐 36.00")
        #expect(r1.tags == ["旅行"])
        #expect(r1.counterparty == "老王")
        #expect(r1.note == "早餐：豆浆油条")
        #expect(r1.targetAccountID == nil && r1.targetAmountMinor == nil && r1.linkedTransactionID == nil)

        let r4 = try txRow(4)
        #expect(r4.amountMinor == -4_000)
        #expect(r4.categoryDetail == "餐饮 24.00；日用品 16.00")
        #expect(r4.note == "超市采购 & 日用品 <清单> \"引号\"")
        #expect(r4.tags == ["报销"])

        let r5 = try txRow(5)
        #expect(r5.kind == "转账")
        #expect(r5.accountID == fixture.bank.id.uuidString)
        #expect(r5.accountName == "招商银行")
        #expect(r5.amountMinor == -50_000)
        #expect(r5.targetAccountID == fixture.cash.id.uuidString)
        #expect(r5.targetAccountName == "现金")
        #expect(r5.targetCurrencyCode == "CNY")
        #expect(r5.targetAmountMinor == 50_000)
        #expect(r5.targetCurrencyExponent == 2)
        #expect(r5.categoryDetail == nil)

        let r6 = try txRow(6)
        #expect(r6.amountMinor == -10_000)
        #expect(r6.currencyCode == "CNY")
        #expect(r6.targetCurrencyCode == "AUD")
        #expect(r6.targetAmountMinor == 2_100)
        #expect(r6.targetCurrencyExponent == 2)

        // Merged fee: the source account posting is −202.00, target AUD 42.00, category detail shows the fee.
        let r7 = try txRow(7)
        #expect(r7.amountMinor == -20_200)
        #expect(r7.targetAmountMinor == 4_200)
        #expect(r7.targetCurrencyCode == "AUD")
        #expect(r7.categoryDetail == "手续费：手续费 2.00")

        // Separate fee posting: the transfer amount stays −50.00; the fee row is a .fee posting.
        let r8 = try txRow(8)
        #expect(r8.amountMinor == -5_000)
        #expect(r8.targetAmountMinor == 5_000)
        #expect(r8.categoryDetail == "手续费：手续费 1.00")

        let r9 = try txRow(9)
        #expect(r9.amountMinor == -8_880)
        #expect(r9.note == "=HYPERLINK(\"http://example.invalid\",\"点我\")")
        #expect(r9.tags == ["=SUM(A1:A2)", "旅行"])
        #expect(r9.counterparty == "老王")

        let r10 = try txRow(10)
        #expect(r10.kind == "退款 / 冲回")
        #expect(r10.amountMinor == 3_000)
        #expect(r10.categoryDetail == "购物 -30.00（退款冲减）")
        #expect(r10.linkedTransactionID == exportTxID(9).uuidString)
        #expect(r10.note == "退款：部分退货\n第二行")

        let r11 = try txRow(11)
        #expect(r11.amountMinor == -5_000)
        #expect(r11.categoryDetail == "其他收入 -50.00（收入冲回）")
        #expect(r11.linkedTransactionID == exportTxID(3).uuidString)

        let r12 = try txRow(12)
        #expect(r12.kind == "个人分账")
        #expect(r12.amountMinor == -30_000)
        #expect(r12.categoryDetail == "餐饮 100.00")
        #expect(r12.tags == ["旅行"])

        let r13 = try txRow(13)
        #expect(r13.kind == "分账结算")
        #expect(r13.amountMinor == 5_000)
        #expect(r13.categoryDetail == nil)
        #expect(r13.counterparty == "甲")
        #expect(r13.linkedTransactionID == exportTxID(12).uuidString)

        // "别人先付" only moves the system payable account: primary leg is the payable posting.
        let r14 = try txRow(14)
        #expect(r14.accountID == fixture.payable.id.uuidString)
        #expect(r14.accountName == "分账应付（CNY）")
        #expect(r14.amountMinor == -6_000)
        #expect(r14.categoryDetail == "餐饮 60.00")
        #expect(r14.counterparty == "老王")

        let r15 = try txRow(15)
        #expect(r15.amountMinor == -6_000)
        #expect(r15.linkedTransactionID == exportTxID(14).uuidString)
        #expect(r15.counterparty == "老王")

        let r16 = try txRow(16)
        #expect(r16.kind == "余额校准")
        #expect(r16.amountMinor == 2_000)
        #expect(r16.categoryDetail == nil)
        #expect(r16.accountName == "现金")

        let r17 = try txRow(17)
        #expect(r17.currencyCode == "AUD")
        #expect(r17.amountMinor == -1_500)
        #expect(r17.categoryDetail == "餐饮 15.00")

        let r18 = try txRow(18)
        #expect(r18.currencyCode == "AUD")
        #expect(r18.amountMinor == 5_000)

        let r19 = try txRow(19)
        #expect(r19.note == "+SUM(A1:A2) 手工记账")
        let r20 = try txRow(20)
        #expect(r20.note == "-2+3 笔误测试")
        let r21 = try txRow(21)
        #expect(r21.note == "@SUM(A1:A2) 公式前缀")
        #expect(r21.tags == ["=SUM(A1:A2)", "_x000A_"])
        let r22 = try txRow(22)
        #expect(r22.amountMinor == 10_000)

        // ---- 账户资金变动: one row per posting (30 postings) ----
        #expect(export.movements.count == 30)

        func movement(_ number: Int, accountID: UUID, rolePrefix: String? = nil) throws -> LedgerXLSXAccountMovementRow {
            let matches = export.movements.filter {
                $0.transactionID == exportTxID(number).uuidString && $0.accountID == accountID.uuidString
            }
            if let rolePrefix {
                return try #require(matches.first { $0.role.hasPrefix(rolePrefix) })
            }
            return try #require(matches.first)
        }

        // Sum of all postings per account equals the hand-computed closing balance minus opening.
        let cashMovements = export.movements.filter { $0.accountID == fixture.cash.id.uuidString }
        #expect(cashMovements.reduce(Int64(0)) { $0 + $1.amountMinor } == 5_667)
        let bankMovements = export.movements.filter { $0.accountID == fixture.bank.id.uuidString }
        #expect(bankMovements.reduce(Int64(0)) { $0 + $1.amountMinor } == 1_749_800)
        let creditMovements = export.movements.filter { $0.accountID == fixture.credit.id.uuidString }
        #expect(creditMovements.reduce(Int64(0)) { $0 + $1.amountMinor } == -5_980)
        let receivableMovements = export.movements.filter { $0.accountID == fixture.receivable.id.uuidString }
        #expect(receivableMovements.reduce(Int64(0)) { $0 + $1.amountMinor } == 15_000)
        let payableMovements = export.movements.filter { $0.accountID == fixture.payable.id.uuidString }
        #expect(payableMovements.reduce(Int64(0)) { $0 + $1.amountMinor } == 0)
        let audMovements = export.movements.filter { $0.accountID == fixture.audAccount.id.uuidString }
        #expect(audMovements.reduce(Int64(0)) { $0 + $1.amountMinor } == 9_800)

        let m1 = try movement(1, accountID: fixture.cash.id)
        #expect(m1.amountMinor == -3_600)
        #expect(m1.role == "支出 · 餐饮 / 早餐")
        #expect(m1.note == "早餐：豆浆油条")

        let m4 = try movement(4, accountID: fixture.cash.id)
        #expect(m4.role == "支出（拆分） · 餐饮、日用品")

        let m4b = try movement(5, accountID: fixture.bank.id)
        #expect(m4b.role == "转出 → 现金（CNY）")
        let m4c = try movement(5, accountID: fixture.cash.id)
        #expect(m4c.role == "转入 ← 招商银行（CNY）")

        let m5t = try movement(6, accountID: fixture.audAccount.id)
        #expect(m5t.role == "转入 ← 现金（CNY）")
        #expect(m5t.currencyCode == "AUD")

        let m7 = try movement(7, accountID: fixture.bank.id)
        #expect(m7.amountMinor == -20_200)
        #expect(m7.role == "转出 → 澳洲账户（AUD） · 含手续费 2.00 CNY")

        let m8fee = try movement(8, accountID: fixture.credit.id)
        #expect(m8fee.amountMinor == -100)
        #expect(m8fee.role == "手续费 · 手续费")
        let m8bank = try movement(8, accountID: fixture.bank.id)
        #expect(m8bank.amountMinor == -5_000)
        #expect(m8bank.role == "转出 → 现金（CNY）")

        let m10 = try movement(10, accountID: fixture.credit.id)
        #expect(m10.amountMinor == 3_000)
        #expect(m10.role == "退款 · 购物")
        let m11 = try movement(11, accountID: fixture.bank.id)
        #expect(m11.role == "收入冲回 · 其他收入")

        let m12cash = try movement(12, accountID: fixture.cash.id)
        #expect(m12cash.amountMinor == -30_000)
        #expect(m12cash.role == "个人分账（我先付） · 本人份额 100.00 CNY，代垫 200.00 CNY · 餐饮")
        let m12rec = try movement(12, accountID: fixture.receivable.id)
        #expect(m12rec.amountMinor == 20_000)
        #expect(m12rec.role == "分账应收 · 代垫 甲、乙")

        let m13cash = try movement(13, accountID: fixture.cash.id)
        #expect(m13cash.role == "分账结算 · 收款（甲）")
        let m13rec = try movement(13, accountID: fixture.receivable.id)
        #expect(m13rec.role == "分账结算 · 应收冲减（甲）")

        let m14 = try movement(14, accountID: fixture.payable.id)
        #expect(m14.role == "分账应付 · 老王垫付（本人份额 60.00 CNY）")
        let m15cash = try movement(15, accountID: fixture.cash.id)
        #expect(m15cash.role == "分账结算 · 还款（老王）")
        let m15pay = try movement(15, accountID: fixture.payable.id)
        #expect(m15pay.role == "分账结算 · 应付冲减（老王）")
        let m16 = try movement(16, accountID: fixture.cash.id)
        #expect(m16.role == "余额校准 · 盘点")

        // ---- 分币种收支汇总: CNY then AUD (CurrencyCatalog order); no mixed-currency row ----
        #expect(export.currencySummaries.map(\.currencyCode) == ["CNY", "AUD"])
        let cny = try #require(export.currencySummaries.first { $0.currencyCode == "CNY" })
        #expect(cny.currencyExponent == 2)
        #expect(cny.grossIncomeMinor == 1_830_000)      // 18,000.00 + 200.00 + 100.00
        #expect(cny.incomeReversalMinor == 5_000)       // −50.00
        #expect(cny.netIncomeMinor == 1_825_000)
        #expect(cny.grossExpenseMinor == 35_513)        // 36+40+2+1+88.80+100+60+12.34+9.99+5.00
        #expect(cny.refundMinor == 3_000)               // 30.00
        #expect(cny.netExpenseMinor == 32_513)
        #expect(cny.balanceMinor == 1_792_487)
        #expect(cny.transactionCount == 15)

        let aud = try #require(export.currencySummaries.first { $0.currencyCode == "AUD" })
        #expect(aud.grossIncomeMinor == 5_000)
        #expect(aud.incomeReversalMinor == 0)
        #expect(aud.netIncomeMinor == 5_000)
        #expect(aud.grossExpenseMinor == 1_500)
        #expect(aud.refundMinor == 0)
        #expect(aud.netExpenseMinor == 1_500)
        #expect(aud.balanceMinor == 3_500)
        #expect(aud.transactionCount == 2)

        // ---- 分类汇总: 7 CNY rows + 2 AUD rows; parent first then children ----
        #expect(export.categorySummaries.count == 9)
        let expectedOrder: [(String, String, Int, String?)] = [
            ("CNY", "餐饮", 1, nil),
            ("CNY", "早餐", 2, "餐饮"),
            ("CNY", "购物", 1, nil),
            ("CNY", "日用品", 1, nil),
            ("CNY", "手续费", 1, nil),
            ("CNY", "工资", 1, nil),
            ("CNY", "其他收入", 1, nil),
            ("AUD", "餐饮", 1, nil),
            ("AUD", "其他收入", 1, nil),
        ]
        #expect(export.categorySummaries.map(\.currencyCode) == expectedOrder.map(\.0))
        #expect(export.categorySummaries.map(\.categoryName) == expectedOrder.map(\.1))
        #expect(export.categorySummaries.map(\.level) == expectedOrder.map(\.2))
        #expect(export.categorySummaries.map(\.parentCategoryName) == expectedOrder.map(\.3))

        func cat(_ currency: String, _ name: String) throws -> LedgerXLSXCategorySummaryRow {
            try #require(export.categorySummaries.first { $0.currencyCode == currency && $0.categoryName == name })
        }

        let food = try cat("CNY", "餐饮")
        #expect(food.direction == .expense)
        #expect(food.grossExpenseMinor == 24_233)  // direct 24+100+60+12.34 + child 36+9.99
        #expect(food.refundMinor == 0)
        #expect(food.grossIncomeMinor == 0)
        #expect(food.netMinor == -24_233)
        #expect(food.allocationCount == 6)          // 4 direct + 2 child lines

        let breakfast = try cat("CNY", "早餐")
        #expect(breakfast.direction == .expense)
        #expect(breakfast.grossExpenseMinor == 4_599)
        #expect(breakfast.netMinor == -4_599)
        #expect(breakfast.allocationCount == 2)

        let shopping = try cat("CNY", "购物")
        #expect(shopping.grossExpenseMinor == 8_880)
        #expect(shopping.refundMinor == 3_000)
        #expect(shopping.netMinor == -5_880)
        #expect(shopping.allocationCount == 2)

        let daily = try cat("CNY", "日用品")
        #expect(daily.grossExpenseMinor == 2_100)
        #expect(daily.netMinor == -2_100)
        #expect(daily.allocationCount == 2)

        let fee = try cat("CNY", "手续费")
        #expect(fee.grossExpenseMinor == 300)
        #expect(fee.netMinor == -300)
        #expect(fee.allocationCount == 2)

        let salary = try cat("CNY", "工资")
        #expect(salary.direction == .income)
        #expect(salary.grossIncomeMinor == 1_800_000)
        #expect(salary.incomeReversalMinor == 0)
        #expect(salary.netMinor == 1_800_000)
        #expect(salary.allocationCount == 1)

        let otherIncome = try cat("CNY", "其他收入")
        #expect(otherIncome.direction == .income)
        #expect(otherIncome.grossIncomeMinor == 30_000)
        #expect(otherIncome.incomeReversalMinor == 5_000)
        #expect(otherIncome.netMinor == 25_000)
        #expect(otherIncome.allocationCount == 3)

        let audFood = try cat("AUD", "餐饮")
        #expect(audFood.grossExpenseMinor == 1_500)
        #expect(audFood.netMinor == -1_500)
        let audOther = try cat("AUD", "其他收入")
        #expect(audOther.grossIncomeMinor == 5_000)
        #expect(audOther.netMinor == 5_000)

        // ---- Cross-sheet reconciliation derived from the DTOs (not from the fixture) ----
        for summary in export.currencySummaries {
            let topLevel = export.categorySummaries.filter { $0.currencyCode == summary.currencyCode && $0.level == 1 }
            #expect(topLevel.reduce(Int64(0)) { $0 + $1.grossIncomeMinor } == summary.grossIncomeMinor)
            #expect(topLevel.reduce(Int64(0)) { $0 + $1.incomeReversalMinor } == summary.incomeReversalMinor)
            #expect(topLevel.reduce(Int64(0)) { $0 + $1.grossExpenseMinor } == summary.grossExpenseMinor)
            #expect(topLevel.reduce(Int64(0)) { $0 + $1.refundMinor } == summary.refundMinor)
            #expect(topLevel.reduce(Int64(0)) { $0 + $1.netMinor } == summary.balanceMinor)
            // Level-1 rows include children, so they equal the overview; the child add-on must
            // not be counted twice (i.e. all rows would exceed the totals when children exist).
            let allRowsNet = export.categorySummaries.filter { $0.currencyCode == summary.currencyCode }.reduce(Int64(0)) { $0 + $1.netMinor }
            if export.categorySummaries.contains(where: { $0.currencyCode == summary.currencyCode && $0.level == 2 }) {
                #expect(allRowsNet != summary.balanceMinor)
            }
        }

        // ---- Explicit single-currency export restricts summaries to that currency ----
        let cnyOnly = try builder.makeXLSXExport(options: makeFixtureOptions(currencyCode: "CNY"))
        #expect(cnyOnly.transactions.count == 22) // rows are the caller's filtered transactions
        #expect(cnyOnly.currencySummaries.map(\.currencyCode) == ["CNY"])
        #expect(cnyOnly.categorySummaries.allSatisfy { $0.currencyCode == "CNY" })
        #expect(cnyOnly.categorySummaries.count == 7)

        let audOnly = try builder.makeXLSXExport(options: makeFixtureOptions(currencyCode: "AUD"))
        #expect(audOnly.currencySummaries.map(\.currencyCode) == ["AUD"])
        #expect(audOnly.categorySummaries.map(\.categoryName) == ["餐饮", "其他收入"])
        #expect(audOnly.categorySummaries.allSatisfy { $0.currencyCode == "AUD" })
    }
}

// ============================================================================
// MARK: - 2. XLSX end-to-end: ZIP / OOXML / cell types / reconciliation / safety
// ============================================================================

@Suite("Export XLSX 端到端：真实 .xlsx 工作簿")
struct ExportXLSXWorkbookTests {
    @Test("真实数据端到端生成 .xlsx：4 个中文工作表、ZIP/OOXML 结构、numeric/exact 单元格、跨表对账")
    func realWorkbookStructureAndReconciliation() throws {
        let fixture = makeExportFixture()
        let builder = makeFixtureBuilder(fixture)
        let xlsx = try builder.xlsxData(options: makeFixtureOptions())

        // ZIP magic + real package structure
        #expect(Array(xlsx.prefix(2)) == [0x50, 0x4B])
        let zip = try #require(readStoredZip(xlsx))
        #expect(zip.count == 11)
        for name in [
            "[Content_Types].xml", "_rels/.rels", "docProps/core.xml", "docProps/app.xml",
            "xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/styles.xml",
            "xl/worksheets/sheet1.xml", "xl/worksheets/sheet2.xml",
            "xl/worksheets/sheet3.xml", "xl/worksheets/sheet4.xml",
        ] {
            #expect(zip[name] != nil, "missing package part \(name)")
        }
        #expect(zip["xl/sharedStrings.xml"] == nil)

        let names = try workbookSheetNames(zip)
        #expect(names == ["账单明细", "账户资金变动", "分币种收支汇总", "分类汇总"])

        let sheet1 = try parseSheet(zip, 1)
        let sheet2 = try parseSheet(zip, 2)
        let sheet3 = try parseSheet(zip, 3)
        let sheet4 = try parseSheet(zip, 4)

        // Header row: exact column titles + header style + freeze pane + AutoFilter.
        let sheet1Headers = (1...19).map { cellText(sheet1, $0, 1) ?? "" }
        #expect(sheet1Headers == [
            "交易ID", "发生时间(ISO 8601)", "类型", "账户ID", "账户名称", "币种",
            "金额(数值,最小单位)", "金额(精确,原币)", "目标账户ID", "目标账户名称", "目标币种",
            "目标金额(数值,最小单位)", "目标金额(精确,原币)", "分类明细", "标签", "商家/交易对象",
            "备注", "关联ID", "数值状态",
        ])
        #expect(sheet1.rowCount == 23) // header + 22 transactions
        #expect(sheet1.cells["A1"]?.style == "1")
        #expect(sheet1.xml.contains("state=\"frozen\""))
        #expect(sheet1.xml.contains("autoFilter ref=\"A1:S23\""))
        #expect(sheet1.xml.contains("showGridLines=\"0\""))

        let sheet2Headers = (1...12).map { cellText(sheet2, $0, 1) ?? "" }
        #expect(sheet2Headers == [
            "交易ID", "发生时间(ISO 8601)", "交易类型", "账户ID", "账户名称", "币种",
            "资金变动(数值,最小单位)", "资金变动(精确,原币)", "方向", "业务角色", "备注", "数值状态",
        ])
        #expect(sheet2.rowCount == 31) // header + 30 postings
        #expect(sheet2.xml.contains("autoFilter ref=\"A1:L31\""))

        let sheet3Headers = (1...17).map { cellText(sheet3, $0, 1) ?? "" }
        #expect(sheet3Headers == [
            "币种", "收入(数值,最小单位)", "收入(精确)", "收入冲回(数值,最小单位)", "收入冲回(精确)",
            "净收入(数值,最小单位)", "净收入(精确)", "支出(数值,最小单位)", "支出(精确)",
            "退款冲减(数值,最小单位)", "退款冲减(精确)", "净支出(数值,最小单位)", "净支出(精确)",
            "结余(数值,最小单位)", "结余(精确)", "收支笔数", "数值状态",
        ])
        #expect(sheet3.rowCount == 3) // header + CNY + AUD; never a mixed total row
        #expect(sheet3.xml.contains("autoFilter ref=\"A1:Q3\""))
        #expect(!sheet3.xml.contains("合计"))

        let sheet4Headers = (1...17).map { cellText(sheet4, $0, 1) ?? "" }
        #expect(sheet4Headers == [
            "币种", "分类", "分类方向", "分类层级", "父分类", "收入(数值,最小单位)", "收入(精确)",
            "收入冲回(数值,最小单位)", "收入冲回(精确)", "支出(数值,最小单位)", "支出(精确)",
            "退款冲减(数值,最小单位)", "退款冲减(精确)", "净额(数值,最小单位)", "净额(精确)",
            "明细笔数(一级含子类)", "数值状态",
        ])
        #expect(sheet4.rowCount == 10) // header + 9 category rows
        #expect(sheet4.xml.contains("autoFilter ref=\"A1:Q10\""))

        // ---- 账单明细 rows: chronological tx1..tx22; numeric + exact pairs + inlineStr text ----
        // row 2 = tx1: cash expense −36.00
        #expect(cellText(sheet1, 1, 2) == exportTxID(1).uuidString)
        #expect(cellText(sheet1, 2, 2) == "2026-06-01T09:05:00+08:00") // ISO 8601 in the reporting time zone
        #expect(cellText(sheet1, 3, 2) == "支出")
        #expect(cellText(sheet1, 5, 2) == "现金")
        #expect(cellText(sheet1, 6, 2) == "CNY")
        #expect(sheet1.cells["G2"]?.type == nil) // numeric cell has no t attribute
        #expect(cellInt(sheet1, 7, 2) == -3_600)
        #expect(sheet1.cells["G2"]?.style == "3") // signedInteger
        #expect(cellText(sheet1, 8, 2) == "-36.00")
        #expect(sheet1.cells["H2"]?.type == "inlineStr")
        #expect(cellText(sheet1, 14, 2) == "餐饮 / 早餐 36.00")
        #expect(cellText(sheet1, 15, 2) == "旅行")
        #expect(cellText(sheet1, 16, 2) == "老王")
        #expect(cellText(sheet1, 17, 2) == "早餐：豆浆油条")
        #expect(cellText(sheet1, 19, 2) == "正常")

        // row 8 = tx7 (merged transfer fee): numeric −20200 + exact −202.00, target AUD 42.00
        #expect(cellText(sheet1, 1, 8) == exportTxID(7).uuidString)
        #expect(cellInt(sheet1, 7, 8) == -20_200)
        #expect(cellText(sheet1, 8, 8) == "-202.00")
        #expect(cellText(sheet1, 11, 8) == "AUD")
        #expect(cellInt(sheet1, 12, 8) == 4_200)
        #expect(cellText(sheet1, 13, 8) == "42.00")
        #expect(cellText(sheet1, 14, 8) == "手续费：手续费 2.00")
        #expect(cellText(sheet1, 19, 8) == "正常")

        // row 10 = tx9: formula-prefixed note is inline text, never a formula.
        #expect(cellText(sheet1, 1, 10) == exportTxID(9).uuidString)
        #expect(sheet1.cells["Q10"]?.type == "inlineStr")
        #expect(cellText(sheet1, 17, 10) == "=HYPERLINK(\"http://example.invalid\",\"点我\")")
        #expect(cellText(sheet1, 15, 10) == "=SUM(A1:A2), 旅行")
        #expect(cellInt(sheet1, 7, 10) == -8_880)
        #expect(cellText(sheet1, 8, 10) == "-88.80")

        // row 11 = tx10 refund: positive numeric 3000 and linked original transaction ID.
        #expect(cellInt(sheet1, 7, 11) == 3_000)
        #expect(cellText(sheet1, 8, 11) == "30.00")
        #expect(cellText(sheet1, 3, 11) == "退款 / 冲回")
        #expect(cellText(sheet1, 14, 11) == "购物 -30.00（退款冲减）")
        #expect(cellText(sheet1, 18, 11) == exportTxID(9).uuidString)
        // row 12 = tx11 income reversal: negative numeric −5000.
        #expect(cellInt(sheet1, 7, 12) == -5_000)
        #expect(cellText(sheet1, 8, 12) == "-50.00")
        #expect(cellText(sheet1, 14, 12) == "其他收入 -50.00（收入冲回）")

        // row 15 = tx14 "别人先付": payable account row with −60.00.
        #expect(cellText(sheet1, 1, 15) == exportTxID(14).uuidString)
        #expect(cellText(sheet1, 4, 15) == fixture.payable.id.uuidString)
        #expect(cellText(sheet1, 5, 15) == "分账应付（CNY）")
        #expect(cellInt(sheet1, 7, 15) == -6_000)
        #expect(cellText(sheet1, 14, 15) == "餐饮 60.00")
        #expect(cellText(sheet1, 16, 15) == "老王")

        // ---- 账户资金变动: 30 rows, one per posting ----
        // tx8 has 3 postings: bank −5000, cash +5000, credit −100 (.fee). Check all three.
        let tx8Movements = (2...sheet2.rowCount).filter { cellText(sheet2, 1, $0) == exportTxID(8).uuidString }
        #expect(tx8Movements.count == 3)
        let feeRow = try #require(tx8Movements.first { cellText(sheet2, 4, $0) == fixture.credit.id.uuidString })
        #expect(cellInt(sheet2, 7, feeRow) == -100)
        #expect(cellText(sheet2, 8, feeRow) == "-1.00")
        #expect(cellText(sheet2, 9, feeRow) == "流出")
        #expect(cellText(sheet2, 10, feeRow) == "手续费 · 手续费")
        #expect(cellText(sheet2, 12, feeRow) == "正常")
        let bankRow = try #require(tx8Movements.first { cellText(sheet2, 4, $0) == fixture.bank.id.uuidString })
        #expect(cellText(sheet2, 9, bankRow) == "流出")
        #expect(cellText(sheet2, 10, bankRow) == "转出 → 现金（CNY）")
        let cashRow = try #require(tx8Movements.first { cellText(sheet2, 4, $0) == fixture.cash.id.uuidString })
        #expect(cellText(sheet2, 9, cashRow) == "流入")
        #expect(cellText(sheet2, 10, cashRow) == "转入 ← 招商银行（CNY）")

        // ---- 分币种收支汇总 values ----
        // row 2 = CNY
        #expect(cellText(sheet3, 1, 2) == "CNY")
        #expect(cellInt(sheet3, 2, 2) == 1_830_000)
        #expect(cellText(sheet3, 3, 2) == "18300.00")
        #expect(cellInt(sheet3, 4, 2) == 5_000)
        #expect(cellText(sheet3, 5, 2) == "50.00")
        #expect(cellInt(sheet3, 6, 2) == 1_825_000)
        #expect(cellText(sheet3, 7, 2) == "18250.00")
        #expect(cellInt(sheet3, 8, 2) == 35_513)
        #expect(cellText(sheet3, 9, 2) == "355.13")
        #expect(cellInt(sheet3, 10, 2) == 3_000)
        #expect(cellText(sheet3, 11, 2) == "30.00")
        #expect(cellInt(sheet3, 12, 2) == 32_513)
        #expect(cellText(sheet3, 13, 2) == "325.13")
        #expect(cellInt(sheet3, 14, 2) == 1_792_487)
        #expect(cellText(sheet3, 15, 2) == "17924.87")
        #expect(cellInt(sheet3, 16, 2) == 15)
        #expect(cellText(sheet3, 17, 2) == "正常")
        // row 3 = AUD
        #expect(cellText(sheet3, 1, 3) == "AUD")
        #expect(cellInt(sheet3, 2, 3) == 5_000)
        #expect(cellText(sheet3, 3, 3) == "50.00")
        #expect(cellInt(sheet3, 4, 3) == 0)
        #expect(cellText(sheet3, 5, 3) == "0.00")
        #expect(cellInt(sheet3, 6, 3) == 5_000)
        #expect(cellInt(sheet3, 8, 3) == 1_500)
        #expect(cellInt(sheet3, 10, 3) == 0)
        #expect(cellInt(sheet3, 12, 3) == 1_500)
        #expect(cellInt(sheet3, 14, 3) == 3_500)
        #expect(cellText(sheet3, 15, 3) == "35.00")
        #expect(cellInt(sheet3, 16, 3) == 2)
        #expect(cellText(sheet3, 17, 3) == "正常")

        // ---- 分类汇总 rows ----
        // row 2 = CNY 餐饮 (level 1, includes 早餐 child)
        #expect(cellText(sheet4, 1, 2) == "CNY")
        #expect(cellText(sheet4, 2, 2) == "餐饮")
        #expect(cellText(sheet4, 3, 2) == "支出")
        #expect(cellText(sheet4, 4, 2) == "一级")
        #expect(cellText(sheet4, 5, 2) == nil)
        #expect(cellInt(sheet4, 6, 2) == 0)
        #expect(cellInt(sheet4, 10, 2) == 24_233)
        #expect(cellText(sheet4, 11, 2) == "242.33")
        #expect(cellInt(sheet4, 12, 2) == 0)
        #expect(cellInt(sheet4, 14, 2) == -24_233)
        #expect(cellText(sheet4, 15, 2) == "-242.33")
        #expect(cellInt(sheet4, 16, 2) == 6)
        #expect(cellText(sheet4, 17, 2) == "正常")
        // row 3 = CNY 早餐 (level 2, parent 餐饮)
        #expect(cellText(sheet4, 2, 3) == "早餐")
        #expect(cellText(sheet4, 4, 3) == "二级")
        #expect(cellText(sheet4, 5, 3) == "餐饮")
        #expect(cellInt(sheet4, 10, 3) == 4_599)
        #expect(cellInt(sheet4, 14, 3) == -4_599)
        #expect(cellInt(sheet4, 16, 3) == 2)
        // row 4 = CNY 购物: 88.80 gross − 30.00 refund = −58.80 net
        #expect(cellText(sheet4, 2, 4) == "购物")
        #expect(cellInt(sheet4, 10, 4) == 8_880)
        #expect(cellInt(sheet4, 12, 4) == 3_000)
        #expect(cellInt(sheet4, 14, 4) == -5_880)
        #expect(cellText(sheet4, 15, 4) == "-58.80")
        #expect(cellInt(sheet4, 16, 4) == 2)
        // row 7 = CNY 工资 (income) — CNY rows are 2...8 (7 rows), then AUD rows 9...10.
        #expect(cellText(sheet4, 2, 7) == "工资")
        #expect(cellText(sheet4, 3, 7) == "收入")
        #expect(cellText(sheet4, 4, 7) == "一级")
        #expect(cellInt(sheet4, 6, 7) == 1_800_000)
        #expect(cellText(sheet4, 7, 7) == "18000.00")
        #expect(cellInt(sheet4, 14, 7) == 1_800_000)
        #expect(cellText(sheet4, 15, 7) == "18000.00")
        #expect(cellInt(sheet4, 16, 7) == 1)
        // row 8 = CNY 其他收入: gross 300.00 − reversal 50.00 = 250.00
        #expect(cellText(sheet4, 2, 8) == "其他收入")
        #expect(cellInt(sheet4, 6, 8) == 30_000)
        #expect(cellInt(sheet4, 8, 8) == 5_000)
        #expect(cellText(sheet4, 9, 8) == "50.00")
        #expect(cellInt(sheet4, 14, 8) == 25_000)
        #expect(cellInt(sheet4, 16, 8) == 3)
        // row 9 = AUD 餐饮
        #expect(cellText(sheet4, 1, 9) == "AUD")
        #expect(cellText(sheet4, 2, 9) == "餐饮")
        #expect(cellInt(sheet4, 10, 9) == 1_500)
        #expect(cellInt(sheet4, 14, 9) == -1_500)
        // row 10 = AUD 其他收入
        #expect(cellText(sheet4, 1, 10) == "AUD")
        #expect(cellText(sheet4, 2, 10) == "其他收入")
        #expect(cellInt(sheet4, 6, 10) == 5_000)
        #expect(cellInt(sheet4, 14, 10) == 5_000)

        // ---- Cross-sheet reconciliation computed from parsed .xlsx cells only ----
        for row in 2...sheet3.rowCount {
            let currency = cellText(sheet3, 1, row) ?? ""
            let categoryRows = (2...sheet4.rowCount).filter {
                cellText(sheet4, 1, $0) == currency && cellText(sheet4, 4, $0) == "一级"
            }
            let grossIncome = categoryRows.reduce(Int64(0)) { $0 + (cellInt(sheet4, 6, $1) ?? 0) }
            let reversal = categoryRows.reduce(Int64(0)) { $0 + (cellInt(sheet4, 8, $1) ?? 0) }
            let grossExpense = categoryRows.reduce(Int64(0)) { $0 + (cellInt(sheet4, 10, $1) ?? 0) }
            let refund = categoryRows.reduce(Int64(0)) { $0 + (cellInt(sheet4, 12, $1) ?? 0) }
            let net = categoryRows.reduce(Int64(0)) { $0 + (cellInt(sheet4, 14, $1) ?? 0) }
            #expect(grossIncome == cellInt(sheet3, 2, row))
            #expect(reversal == cellInt(sheet3, 4, row))
            #expect(grossExpense == cellInt(sheet3, 8, row))
            #expect(refund == cellInt(sheet3, 10, row))
            #expect(net == cellInt(sheet3, 14, row))
            // exact text columns reconcile to the same values at currency exponent 2
            #expect(cellText(sheet3, 3, row) == LedgerAmountText.string(fromMinor: grossIncome, exponent: 2))
            #expect(cellText(sheet3, 15, row) == LedgerAmountText.string(fromMinor: net, exponent: 2))
        }

        // Sheet 2 posting amounts sum to the known per-account deltas, by currency.
        func movementTotal(account: Account) -> Int64 {
            (2...sheet2.rowCount)
                .filter { cellText(sheet2, 4, $0) == account.id.uuidString }
                .reduce(Int64(0)) { $0 + (cellInt(sheet2, 7, $1) ?? 0) }
        }
        #expect(movementTotal(account: fixture.cash) == 5_667)
        #expect(movementTotal(account: fixture.bank) == 1_749_800)
        #expect(movementTotal(account: fixture.credit) == -5_980)
        #expect(movementTotal(account: fixture.receivable) == 15_000)
        #expect(movementTotal(account: fixture.payable) == 0)
        #expect(movementTotal(account: fixture.audAccount) == 9_800)

        // Every data row in sheet 1 references a unique logical ID and has a matching set of
        // movement rows; counts reconcile with the fixture postings.
        let sheet1IDs = (2...sheet1.rowCount).compactMap { cellText(sheet1, 1, $0) }
        #expect(Set(sheet1IDs).count == 22)
        let movementIDs = Set((2...sheet2.rowCount).compactMap { cellText(sheet2, 1, $0) })
        #expect(movementIDs == Set(sheet1IDs))

        // ---- Numeric / text cell safety across the whole workbook ----
        var numericCellCount = 0
        for sheet in [sheet1, sheet2, sheet3, sheet4] {
            #expect(!sheet.xml.contains("<f"))
            #expect(!sheet.xml.contains("t=\"s\""))
            for cell in sheet.cells.values {
                if let value = cell.value, let number = Int64(value), cell.type == nil {
                    numericCellCount += 1
                    #expect(number.magnitude <= UInt64(XLSXWriter.safeIntegerLimit))
                }
                if cell.type == "inlineStr" {
                    #expect(cell.value != nil)
                }
            }
        }
        #expect(numericCellCount > 100)
        // The XML special characters in the tx4 note are escaped and round-trip through XMLParser.
        #expect(sheet1.xml.contains("&amp;"))
        #expect(sheet1.xml.contains("&lt;清单&gt;"))
        let tx4Row = try #require((2...sheet1.rowCount).first { cellText(sheet1, 1, $0) == exportTxID(4).uuidString })
        #expect(cellText(sheet1, 17, tx4Row) == "超市采购 & 日用品 <清单> \"引号\"")

        // Formula-looking text is stored as inline strings, with no <f> element anywhere.
        // `_x000A_` is escaped per OOXML ST_Xstring; XMLParser (like openpyxl) does not unescape
        // it, so the raw text round-trips as `_x005F_x000A_` here.
        #expect(sheet1.xml.contains("_x005F_x000A_"))
        let tx21Row = try #require((2...sheet1.rowCount).first { cellText(sheet1, 1, $0) == exportTxID(21).uuidString })
        #expect(cellText(sheet1, 15, tx21Row)?.contains("_x005F_x000A_") == true)

        // docProps carry title, range/filter scope and the sensitive-data notice.
        let coreXML = String(decoding: try #require(zip["docProps/core.xml"]), as: UTF8.self)
        #expect(coreXML.contains("Ledger 财务报表｜2026年6月"))
        #expect(coreXML.contains("账期 2026-06-01 00:00 至 2026-07-01 00:00"))
        #expect(coreXML.contains("含敏感财务信息"))
    }

    @Test("空结果：四表有效工作簿仅表头；显式单币种时给出零值汇总行；无 AutoFilter / 占位数值")
    func emptyWorkbookIsValid() throws {
        let fixture = makeExportFixture()
        let builder = LedgerExportDataBuilder(
            transactions: [],
            accounts: fixture.accounts,
            categories: fixture.categories,
            tags: fixture.tags,
            counterparties: fixture.counterparties,
            calendar: fixture.calendar
        )

        // 1. No currency selected: all four sheets are header-only.
        let data = try builder.xlsxData(options: makeFixtureOptions())
        let zip = try #require(readStoredZip(data))
        #expect(try workbookSheetNames(zip) == ["账单明细", "账户资金变动", "分币种收支汇总", "分类汇总"])
        for index in 1...4 {
            let sheet = try parseSheet(zip, index)
            #expect(sheet.rowCount == 1)
            #expect(!sheet.xml.contains("autoFilter"))
            #expect(sheet.cells.keys.allSatisfy { $0.hasSuffix("1") })
        }
        // Sheet 3 is header-only when no currency is chosen and there are no transactions.
        let emptyCurrency = try parseSheet(zip, 3)
        #expect(emptyCurrency.cells.keys.count == 17)
        #expect(!emptyCurrency.xml.contains("<v>"))

        // 2. Explicit currency: a zero row is present so the reader sees the selected currency.
        let cnyData = try builder.xlsxData(options: makeFixtureOptions(currencyCode: "CNY"))
        let cnyZip = try #require(readStoredZip(cnyData))
        let sheet3 = try parseSheet(cnyZip, 3)
        #expect(sheet3.rowCount == 2)
        #expect(cellText(sheet3, 1, 2) == "CNY")
        for column in [2, 4, 6, 8, 10, 12, 14] {
            #expect(cellInt(sheet3, column, 2) == 0)
        }
        #expect(cellText(sheet3, 3, 2) == "0.00")
        #expect(cellText(sheet3, 15, 2) == "0.00")
        #expect(cellInt(sheet3, 16, 2) == 0)
        #expect(cellText(sheet3, 17, 2) == "正常")
        // Other sheets remain header-only.
        #expect(try parseSheet(cnyZip, 1).rowCount == 1)
        #expect(try parseSheet(cnyZip, 2).rowCount == 1)
        #expect(try parseSheet(cnyZip, 4).rowCount == 1)
        // Sample XLSX file signature with a valid opening/closing XML in every part.
        let emptyPDFRequest = try builder.makePDFRequest(options: makeFixtureOptions(currencyCode: "CNY"))
        #expect(emptyPDFRequest.transactions.isEmpty)
    }

    @Test("金额安全边界：≤2^53−1 写 numeric；超限 numeric 留空、exact 保留、状态警告；Int64 边界值")
    func safeIntegerAndOverflowHandling() throws {
        let fixture = makeExportFixture()

        // Build two real aggregates with extreme magnitudes in USD (account initial 0).
        let usdAccount = Account(
            id: fixedUUID("0000000000b9"), name: "美元账户", typeID: fixedUUID("0000000000aa"),
            currencyCode: "USD", initialBalanceMinor: 0, openingDate: shanghai(2026, 1, 1)
        )
        let categories = [Category(id: fixedUUID("0000000000ca"), name: "其他收入", direction: .income, sortOrder: 0)]
        func extremeIncome(_ id: UUID, amount: Int64, note: String) -> TransactionAggregate {
            TransactionAggregate(
                logicalID: id,
                kind: .income,
                occurredAt: shanghai(2026, 6, 10, 12, 0),
                eventTimeZoneID: "Asia/Shanghai",
                note: note,
                postings: [Posting(accountID: usdAccount.id, currencyCode: "USD", signedAmountMinor: amount, role: .account)],
                allocations: [Allocation(categoryID: categories[0].id, direction: .income, currencyCode: "USD", signedAmountMinor: amount)]
            )
        }
        let safeID = exportTxID(101)   // 2^53 − 1
        let overID = exportTxID(102)   // 2^53
        let maxID = exportTxID(103)    // Int64.max
        let safeTx = extremeIncome(safeID, amount: 9_007_199_254_740_991, note: "安全上限")
        let overTx = extremeIncome(overID, amount: 9_007_199_254_740_992, note: "超过安全整数")
        let maxTx = extremeIncome(maxID, amount: Int64.max, note: "Int64.max")

        // Sum of 2^53 and Int64.max is exercised first: safe boundary alone.
        let safeBuilder = LedgerExportDataBuilder(
            transactions: [safeTx], accounts: [usdAccount], categories: categories,
            tags: [], counterparties: [], calendar: fixture.calendar
        )
        let safeExport = try safeBuilder.makeXLSXExport(options: LedgerExportOptions(
            title: "边界", range: fixture.range, currencyCode: "USD",
            generatedAt: exportGeneratedAt, appVersion: "1.0.0-test"
        ))
        #expect(safeExport.currencySummaries[0].grossIncomeMinor == 9_007_199_254_740_991)
        #expect(safeExport.currencySummaries[0].balanceMinor == 9_007_199_254_740_991)
        let safeZip = try #require(readStoredZip(try safeBuilder.xlsxData(options: LedgerExportOptions(
            title: "边界", range: fixture.range, currencyCode: "USD",
            generatedAt: exportGeneratedAt, appVersion: "1.0.0-test"
        ))))
        let safeSheet1 = try parseSheet(safeZip, 1)
        #expect(cellInt(safeSheet1, 7, 2) == 9_007_199_254_740_991)
        #expect(cellText(safeSheet1, 8, 2) == "90071992547409.91")
        #expect(cellText(safeSheet1, 19, 2) == "正常")
        let safeSheet3 = try parseSheet(safeZip, 3)
        #expect(cellInt(safeSheet3, 2, 2) == 9_007_199_254_740_991)
        #expect(cellText(safeSheet3, 17, 2) == "正常")

        // 2^53 overflows the safe numeric range: numeric cell exists but is blank; exact text and
        // warning status remain. Build 2^53 alongside Int64.max? Their sum would overflow Int64;
        // use one over-limit transaction per workbook for exact expected values.
        for (tx, id, expectedExact) in [
            (overTx, overID, "90071992547409.92"),
            (maxTx, maxID, "92233720368547758.07"),
        ] {
            let builder = LedgerExportDataBuilder(
                transactions: [tx], accounts: [usdAccount], categories: categories,
                tags: [], counterparties: [], calendar: fixture.calendar
            )
            let options = LedgerExportOptions(
                title: "边界", range: fixture.range, currencyCode: "USD",
                generatedAt: exportGeneratedAt, appVersion: "1.0.0-test"
            )
            let export = try builder.makeXLSXExport(options: options)
            #expect(export.currencySummaries[0].balanceMinor == tx.allocations[0].signedAmountMinor)
            let zip = try #require(readStoredZip(try builder.xlsxData(options: options)))

            let sheet1 = try parseSheet(zip, 1)
            #expect(cellText(sheet1, 1, 2) == id.uuidString)
            // Numeric cell is present (styled) but carries no <v> value.
            let numericCell = try #require(sheet1.cells["G2"])
            #expect(numericCell.value == nil)
            #expect(numericCell.style == "3")
            #expect(cellText(sheet1, 8, 2) == expectedExact)
            #expect(cellText(sheet1, 19, 2) == "超限，仅精确文本")
            #expect(sheet1.cells["S2"]?.style == "5")
            // Blank numeric cell still has a border/style (the cell element is emitted).
            #expect(sheet1.xml.contains("<c r=\"G2\" s=\"3\"/>"))

            // Movement sheet: numeric blank, exact retained, warning.
            let sheet2 = try parseSheet(zip, 2)
            #expect(sheet2.cells["G2"]?.value == nil)
            #expect(cellText(sheet2, 8, 2) == expectedExact)
            #expect(cellText(sheet2, 12, 2) == "超限，仅精确文本")

            // Currency summary: income / net income / balance numeric blank; exact retained.
            let sheet3 = try parseSheet(zip, 3)
            #expect(sheet3.cells["B2"]?.value == nil)
            #expect(cellText(sheet3, 3, 2) == expectedExact)
            #expect(sheet3.cells["F2"]?.value == nil)
            #expect(cellText(sheet3, 7, 2) == expectedExact)
            #expect(sheet3.cells["N2"]?.value == nil)
            #expect(cellText(sheet3, 15, 2) == expectedExact)
            #expect(cellText(sheet3, 17, 2) == "超限，仅精确文本")
            #expect(sheet3.cells["Q2"]?.style == "5")

            // Category summary: same rule for gross income and net.
            let sheet4 = try parseSheet(zip, 4)
            #expect(sheet4.cells["F2"]?.value == nil)
            #expect(cellText(sheet4, 7, 2) == expectedExact)
            #expect(sheet4.cells["N2"]?.value == nil)
            #expect(cellText(sheet4, 15, 2) == expectedExact)
            #expect(cellText(sheet4, 17, 2) == "超限，仅精确文本")

            // No numeric cell anywhere exceeds the safe integer limit.
            for sheet in [sheet1, sheet2, sheet3, sheet4] {
                for cell in sheet.cells.values {
                    if cell.type == nil, let raw = cell.value, let number = Int64(raw) {
                        #expect(number.magnitude <= UInt64(XLSXWriter.safeIntegerLimit))
                    }
                }
            }
        }

        // Int64.min in a direct exporter DTO: never numerically written, exact text is complete.
        let meta = LedgerXLSXExportMeta(
            reportTitle: "Int64.min", scopeDescription: "边界", reportingTimeZoneIdentifier: "UTC",
            generatedAt: Date(timeIntervalSince1970: 0)
        )
        let minTx = LedgerXLSXTransactionRow(
            id: "min", occurredAt: Date(timeIntervalSince1970: 0), kind: "支出",
            accountID: "a", accountName: "现金", currencyCode: "CNY", currencyExponent: 2,
            amountMinor: Int64.min
        )
        let minMovement = LedgerXLSXAccountMovementRow(
            transactionID: "min", occurredAt: Date(timeIntervalSince1970: 0),
            transactionKind: "支出", accountID: "a", accountName: "现金", currencyCode: "CNY",
            currencyExponent: 2, amountMinor: Int64.min, role: "支出"
        )
        let minZip = try #require(readStoredZip(try LedgerXLSXExporter.data(for: LedgerXLSXExport(
            meta: meta, transactions: [minTx], movements: [minMovement]
        ))))
        let minSheet1 = try parseSheet(minZip, 1)
        #expect(minSheet1.cells["G2"]?.value == nil)
        #expect(cellText(minSheet1, 8, 2) == "-92233720368547758.08")
        #expect(cellText(minSheet1, 19, 2) == "超限，仅精确文本")
        let minSheet2 = try parseSheet(minZip, 2)
        #expect(minSheet2.cells["G2"]?.value == nil)
        #expect(cellText(minSheet2, 8, 2) == "-92233720368547758.08")
        #expect(cellText(minSheet2, 12, 2) == "超限，仅精确文本")
    }

    @Test("XLSXWriter / Exporter 防御：不安全整数、过长文本、汇总不一致与负毛额均显式抛错")
    func exporterValidationErrors() throws {
        // Writer rejects an unsafe numeric cell directly (never silently rounds).
        let workbook = XLSXWorkbook(
            properties: XLSXDocumentProperties(title: "t", createdAt: Date(timeIntervalSince1970: 0)),
            sheets: [XLSXSheet(name: "表", columns: [XLSXColumn("值", width: 12)], rows: [[.integer(9_007_199_254_740_992)]])]
        )
        #expect(throws: XLSXError.integerOutOfSafeRange(sheet: "表", row: 2, column: 1, value: 9_007_199_254_740_992)) {
            _ = try XLSXWriter.write(workbook)
        }
        let longText = String(repeating: "账", count: 32_768)
        let longWorkbook = XLSXWorkbook(
            properties: XLSXDocumentProperties(title: "t", createdAt: Date(timeIntervalSince1970: 0)),
            sheets: [XLSXSheet(name: "表", columns: [XLSXColumn("值", width: 12)], rows: [[.text(longText)]])]
        )
        #expect(throws: XLSXError.textTooLong(sheet: "表", row: 2, column: 1, length: 32_768)) {
            _ = try XLSXWriter.write(longWorkbook)
        }

        let meta = LedgerXLSXExportMeta(
            reportTitle: "t", scopeDescription: "s", reportingTimeZoneIdentifier: "UTC",
            generatedAt: Date(timeIntervalSince1970: 0)
        )
        func summary(
            grossIncome: Int64 = 0, reversal: Int64 = 0, netIncome: Int64? = nil,
            grossExpense: Int64 = 0, refund: Int64 = 0, netExpense: Int64? = nil,
            balance: Int64? = nil, count: Int64 = 0
        ) -> LedgerXLSXCurrencySummaryRow {
            let ni = netIncome ?? (grossIncome - reversal)
            let ne = netExpense ?? (grossExpense - refund)
            return LedgerXLSXCurrencySummaryRow(
                currencyCode: "CNY", currencyExponent: 2, grossIncomeMinor: grossIncome,
                incomeReversalMinor: reversal, netIncomeMinor: ni, grossExpenseMinor: grossExpense,
                refundMinor: refund, netExpenseMinor: ne, balanceMinor: balance ?? (ni - ne),
                transactionCount: count
            )
        }

        // Inconsistent net income is rejected, not silently rewritten.
        #expect(throws: LedgerXLSXExportError.inconsistentAggregate(
            currencyCode: "CNY", field: "净收入", declared: 101, expected: 100
        )) {
            _ = try LedgerXLSXExporter.data(for: LedgerXLSXExport(meta: meta, currencySummaries: [
                summary(grossIncome: 100, netIncome: 101, balance: 101),
            ]))
        }
        // Negative gross aggregate is rejected.
        #expect(throws: LedgerXLSXExportError.negativeAggregate(currencyCode: "CNY", field: "支出", value: -1)) {
            _ = try LedgerXLSXExporter.data(for: LedgerXLSXExport(meta: meta, currencySummaries: [
                summary(grossExpense: -1),
            ]))
        }
        // Unknown reporting time zone is rejected.
        let badMeta = LedgerXLSXExportMeta(
            reportTitle: "t", scopeDescription: "s", reportingTimeZoneIdentifier: "Mars/Olympus",
            generatedAt: Date(timeIntervalSince1970: 0)
        )
        #expect(throws: LedgerXLSXExportError.invalidReportingTimeZone("Mars/Olympus")) {
            _ = try LedgerXLSXExporter.data(for: LedgerXLSXExport(meta: badMeta))
        }
        // Category summary: net must equal the signed gross−offset; invalid level is rejected.
        #expect(throws: LedgerXLSXExportError.inconsistentAggregate(
            currencyCode: "CNY", field: "分类汇总(餐饮) 净额", declared: -50, expected: -100
        )) {
            _ = try LedgerXLSXExporter.data(for: LedgerXLSXExport(meta: meta, categorySummaries: [
                LedgerXLSXCategorySummaryRow(
                    currencyCode: "CNY", currencyExponent: 2, categoryName: "餐饮", direction: .expense,
                    level: 1, grossExpenseMinor: 100, netMinor: -50, allocationCount: 1
                ),
            ]))
        }
        #expect(throws: LedgerXLSXExportError.invalidCategoryLevel(currencyCode: "CNY", categoryName: "餐饮", level: 3)) {
            _ = try LedgerXLSXExporter.data(for: LedgerXLSXExport(meta: meta, categorySummaries: [
                LedgerXLSXCategorySummaryRow(
                    currencyCode: "CNY", currencyExponent: 2, categoryName: "餐饮", direction: .expense,
                    level: 3, grossExpenseMinor: 100, netMinor: -100, allocationCount: 1
                ),
            ]))
        }
        #expect(throws: LedgerXLSXExportError.missingParentCategoryName(currencyCode: "CNY", categoryName: "早餐")) {
            _ = try LedgerXLSXExporter.data(for: LedgerXLSXExport(meta: meta, categorySummaries: [
                LedgerXLSXCategorySummaryRow(
                    currencyCode: "CNY", currencyExponent: 2, categoryName: "早餐", direction: .expense,
                    level: 2, parentCategoryName: nil, grossExpenseMinor: 100, netMinor: -100, allocationCount: 1
                ),
            ]))
        }
    }
}

// ============================================================================
// MARK: - 3. Options / validation of the shared builder
// ============================================================================

@Suite("Export 选项校验与范围推导")
struct ExportOptionsTests {
    @Test("非法范围/未知币种/范围外交易/PDF 缺币种/畸形交易均给出明确错误；derivedRange 正确")
    func validation() throws {
        let fixture = makeExportFixture()
        let builder = makeFixtureBuilder(fixture)

        // Range that excludes tx1 (June 1 09:05) → explicit error, no silent dropping.
        let partialRange = DateRange(start: shanghai(2026, 6, 2), end: shanghai(2026, 7, 1))
        #expect(throws: LedgerExportError.transactionOutsideRange(
            transactionID: exportTxID(1),
            occurredAt: shanghai(2026, 6, 1, 9, 5)
        )) {
            _ = try builder.makeXLSXExport(options: makeFixtureOptions(range: partialRange))
        }

        // Unknown currency (never silently treated as 2 decimals).
        #expect(throws: LedgerExportError.unsupportedCurrency(code: "XYZ")) {
            _ = try builder.makeXLSXExport(options: makeFixtureOptions(currencyCode: "XYZ"))
        }

        // PDF requires a single currency.
        #expect(throws: LedgerExportError.missingCurrencyForPDF) {
            _ = try builder.makePDFRequest(options: makeFixtureOptions(currencyCode: nil))
        }
        #expect(throws: LedgerExportError.missingCurrencyForPDF) {
            _ = try builder.makePDFRequest(options: makeFixtureOptions(currencyCode: "   "))
        }

        // Invalid range (start after end).
        let badRange = DateRange(start: shanghai(2026, 7, 1), end: shanghai(2026, 6, 1))
        #expect(throws: LedgerExportError.invalidRange) {
            _ = try builder.makeXLSXExport(options: makeFixtureOptions(range: badRange))
        }

        // Malformed transaction (no postings) is rejected instead of crashing.
        let broken = TransactionAggregate(
            logicalID: exportTxID(200), kind: .expense,
            occurredAt: shanghai(2026, 6, 5, 12, 0), eventTimeZoneID: "Asia/Shanghai",
            postings: [], allocations: []
        )
        let brokenBuilder = LedgerExportDataBuilder(
            transactions: [broken], accounts: fixture.accounts, categories: fixture.categories,
            tags: fixture.tags, counterparties: fixture.counterparties, calendar: fixture.calendar
        )
        do {
            _ = try brokenBuilder.makeXLSXExport(options: makeFixtureOptions())
            Issue.record("expected invalidTransaction")
        } catch let error as LedgerExportError {
            guard case .invalidTransaction(let id, _) = error else {
                Issue.record("unexpected error \(error)")
                return
            }
            #expect(id == exportTxID(200))
        }

        // derivedRange: June 1 00:00 → July 1 00:00 for the fixture, fallback day when empty.
        let derived = LedgerExportDataBuilder.derivedRange(transactions: fixture.transactions, calendar: fixture.calendar)
        #expect(derived == fixture.range)
        #expect(derived.isValid)
        let fallback = shanghai(2027, 3, 15, 12, 0)
        let emptyDerived = LedgerExportDataBuilder.derivedRange(transactions: [], calendar: fixture.calendar, fallback: fallback)
        #expect(emptyDerived == fixture.calendar.dayRange(containing: fallback))

        // Default range label: exclusive end at midnight is shown as the last included day.
        #expect(
            LedgerExportDateFormatting.rangeLabel(for: fixture.range, calendar: fixture.calendar)
                == "2026-06-01 至 2026-06-30"
        )
        #expect(LedgerExportDateFormatting.dateTimeText(shanghai(2026, 6, 1, 9, 5), calendar: fixture.calendar) == "2026-06-01 09:05")

        // Request built through the data builder carries the normalized code and derived label.
        let request = try builder.makePDFRequest(options: makeFixtureOptions(currencyCode: "cny", rangeLabel: nil))
        #expect(request.currencyCode == "CNY")
        #expect(request.rangeLabel == "2026-06-01 至 2026-06-30")
        #expect(request.transactions.count == 22)
        #expect(request.netWorthTransactions?.count == 22)

        // Direct PDF request validation: out-of-range tx and unknown currency.
        let directRequest = try builder.makePDFRequest(options: makeFixtureOptions(currencyCode: "CNY"))
        var badDirect = directRequest
        badDirect.transactions = fixture.transactions
        badDirect.range = partialRange
        #expect(throws: LedgerExportError.transactionOutsideRange(
            transactionID: exportTxID(1), occurredAt: shanghai(2026, 6, 1, 9, 5)
        )) {
            _ = try PDFReportBuilder.build(badDirect)
        }
        var badCurrency = directRequest
        badCurrency.currencyCode = "NOPE"
        #expect(throws: LedgerExportError.unsupportedCurrency(code: "NOPE")) {
            _ = try PDFReportBuilder.build(badCurrency)
        }
    }
}

// ============================================================================
// MARK: - 4. PDF report: real CoreGraphics/CoreText, Chinese, pagination, PDFKit checks
// ============================================================================

@Suite("Export PDF 原生报表：中文分页、概览、分类、趋势、明细")
struct ExportPDFReportTests {
    @Test("真实数据 PDF：A4、中文可提取、页数≥2、页码、重复表头、分类/趋势/明细与共享口径对账")
    func richPDFReport() throws {
        let fixture = makeExportFixture()
        // Callers pass transactions already filtered by the export predicate: CNY-only here.
        let builder = LedgerExportDataBuilder(
            transactions: fixture.cnyTransactions,
            accounts: fixture.accounts, categories: fixture.categories, tags: fixture.tags,
            counterparties: fixture.counterparties, calendar: fixture.calendar
        )

        let cnyOptions = LedgerExportOptions(
            title: "Ledger 财务报表｜2026年6月",
            subtitle: "2026年6月账期报表",
            range: fixture.range,
            rangeLabel: "2026年6月1日 至 2026年6月30日",
            currencyCode: "CNY",
            filterDescription: "全部账户；分类：全部；类型：全部",
            generatedAt: exportGeneratedAt,
            appVersion: "1.0.0-test",
            includeDetails: true,
            includeCharts: true,
            trendUnit: nil,
            netWorthTransactions: fixture.transactions
        )
        let pdf = try builder.pdfData(options: cnyOptions)

        // Real PDF header, valid PDFKit document, A4 page boxes.
        #expect(String(decoding: pdf.data.prefix(5), as: UTF8.self) == "%PDF-")
        let (document, pages) = try pdfDocumentAndPages(pdf.data)
        #expect(pdf.pageCount == document.pageCount)
        #expect(pdf.pageCount >= 2)
        #expect(pdf.detailRowCount == 20) // all 20 transactions touching CNY
        for index in 0..<document.pageCount {
            let box = try #require(document.page(at: index)?.bounds(for: .mediaBox))
            #expect(abs(box.width - 595.28) < 1.0)
            #expect(abs(box.height - 841.89) < 1.0)
        }

        // Font resolution: PingFang SC preferred; otherwise a real CJK fallback (never Helvetica).
        let allowedFonts = ["PingFangSC-Regular", "HiraginoSansGB-W3", "STHeitiSC-Light", "STHeitiSC-Medium", "STSongti-SC-Regular", "ArialUnicodeMS"]
        #expect(allowedFonts.contains(pdf.fontPostScriptName), "resolved font: \(pdf.fontPostScriptName)")
        #expect(pdf.fontPostScriptName != "Helvetica")

        // Every page carries the running footer with the exact "第 x / y 页" page number.
        for (index, pageText) in pages.enumerated() {
            let compact = compactWhitespace(pageText)
            #expect(compact.contains("第\(index + 1)/\(pdf.pageCount)页"), "missing page number on page \(index + 1)")
            #expect(compact.contains("Ledger"), "missing running header/footer on page \(index + 1)")
        }

        let compactAll = compactWhitespace(pages.joined(separator: "\n"))

        // Title, subtitle, range, currency and generated metadata.
        #expect(compactAll.contains("Ledger财务报表｜2026年6月"))
        #expect(compactAll.contains("2026年6月账期报表"))
        #expect(compactAll.contains("2026年6月1日至2026年6月30日"))
        #expect(compactAll.contains("CNY（人民币）"))
        #expect(compactAll.contains("单币种，不混币"))
        #expect(compactAll.contains("2026-07-0109:00:00"))
        #expect(compactAll.contains("Asia/Shanghai"))
        #expect(compactAll.contains("1.0.0-test"))
        #expect(compactAll.contains("全部账户；分类：全部；类型：全部"))

        // Overview + net worth (formatted exact amounts from shared statistics).
        #expect(compactAll.contains("净资产（截至区间末）"))
        #expect(compactAll.contains("收支概览（CNY）"))
        #expect(compactAll.contains("¥23,704.67")) // assets 2,370,467 minor
        #expect(compactAll.contains("¥259.80"))    // liabilities 25,980 minor
        #expect(compactAll.contains("+¥23,444.87")) // net worth 2,344,487 minor
        #expect(compactAll.contains("¥18,300.00"))
        #expect(compactAll.contains("¥50.00"))
        #expect(compactAll.contains("+¥18,250.00"))
        #expect(compactAll.contains("¥355.13"))
        #expect(compactAll.contains("¥30.00"))
        #expect(compactAll.contains("+¥325.13"))
        #expect(compactAll.contains("+¥17,924.87"))
        #expect(compactAll.contains("5个CNY账户"))

        // Category sections: both directions, level-1 and level-2 rows, refunds/reversals, totals.
        #expect(compactAll.contains("分类汇总·支出（CNY）"))
        #expect(compactAll.contains("分类汇总·收入（CNY）"))
        #expect(compactAll.contains("¥242.33")) // 餐饮 gross
        #expect(compactAll.contains("¥45.99"))  // 早餐 child gross
        #expect(compactAll.contains("¥88.80"))
        #expect(compactAll.contains("¥58.80"))  // 购物 net
        #expect(compactAll.contains("¥30.00"))  // refund
        #expect(compactAll.contains("¥21.00")) // 日用品 gross 2,100 minor
        #expect(compactAll.contains("¥3.00"))   // fee category
        #expect(compactAll.contains("¥18,000.00"))
        #expect(compactAll.contains("¥300.00"))
        #expect(compactAll.contains("¥250.00"))
        #expect(compactAll.contains("合计（仅一级行）"))
        #expect(compactAll.contains("早餐"))

        // Trend: daily buckets for a 30-day range; chart + table + footnote.
        #expect(compactAll.contains("收支趋势（按日，CNY）"))
        #expect(compactAll.contains("净收入"))
        #expect(compactAll.contains("净支出"))
        #expect(compactAll.contains("柱高按绝对值等比缩放"))
        #expect(compactAll.contains("分段"))

        // Detail rows: Chinese dates/accounts/categories/notes, refunds, transfers, shared rows.
        #expect(compactAll.contains("账单明细（共20笔）"))
        #expect(compactAll.contains("2026-06-0109:05"))
        #expect(compactAll.contains("餐饮/早餐36.00"))
        #expect(compactAll.contains("购物-30.00（退款冲减）"))
        #expect(compactAll.contains("其他收入-50.00（收入冲回）"))
        #expect(compactAll.contains("聚餐我先付"))
        #expect(compactAll.contains("HYPERLINK"))
        #expect(compactAll.contains("example.invalid"))
        #expect(compactAll.contains("应付·老王垫付"))
        #expect(compactAll.contains("招商银行→澳洲账户"))
        #expect(compactAll.contains("合计（20笔）"))
        #expect(compactAll.contains("+¥17,924.87") || compactAll.contains("+17,924.87"))

        // Repeated detail-table header: the detail table spans a page break, so its header
        // ("收支影响(CNY)") must be present on at least two pages.
        let pagesWithDetailHeader = pages.filter { compactWhitespace($0).contains("收支影响(CNY)") }
        #expect(pagesWithDetailHeader.count >= 2, "detail table header should repeat on every continued page")
        let pagesWithStatusHeader = pages.filter { compactWhitespace($0).contains("商家/标签") }
        #expect(pagesWithStatusHeader.count >= 2)
        // The final page also carries the detail header even though the table started earlier.
        #expect(compactWhitespace(pages[pages.count - 1]).contains("收支影响(CNY)"))
        // Summary page 1 has no detail table header.
        #expect(!compactWhitespace(pages[0]).contains("收支影响(CNY)"))

        // Shared statistics results embedded in the result reconcile with the hand-computed totals.
        #expect(pdf.currencyCode == "CNY")
        #expect(pdf.overview.grossIncomeMinor == 1_830_000)
        #expect(pdf.overview.incomeReversalMinor == 5_000)
        #expect(pdf.overview.netIncomeMinor == 1_825_000)
        #expect(pdf.overview.grossExpenseMinor == 35_513)
        #expect(pdf.overview.refundMinor == 3_000)
        #expect(pdf.overview.netExpenseMinor == 32_513)
        #expect(pdf.overview.balanceMinor == 1_792_487)
        #expect(pdf.expenseBreakdown.totalGrossMinor == 35_513)
        #expect(pdf.expenseBreakdown.totalOffsetMinor == 3_000)
        #expect(pdf.expenseBreakdown.totalNetMinor == 32_513)
        #expect(pdf.incomeBreakdown.totalGrossMinor == 1_830_000)
        #expect(pdf.incomeBreakdown.totalOffsetMinor == 5_000)
        #expect(pdf.incomeBreakdown.totalNetMinor == 1_825_000)
        #expect(pdf.incomeBreakdown.rows.contains { $0.name == "其他收入" && $0.netMinor == 25_000 })
        #expect(pdf.expenseBreakdown.rows.contains { $0.name == "餐饮" && $0.netMinor == 24_233 && $0.children.contains { $0.name == "早餐" && $0.grossMinor == 4_599 } })
        #expect(pdf.closingAsset.assetMinor == 2_370_467)
        #expect(pdf.closingAsset.liabilityMinor == 25_980)
        #expect(pdf.closingAsset.netMinor == 2_344_487)
        #expect(pdf.closingAsset.accountCount == 5)
        let trend = try #require(pdf.trend)
        #expect(trend.currencyCode == "CNY")
        #expect(trend.unit == .day)
        #expect(trend.buckets.count == 30)
        #expect(trend.overview.balanceMinor == 1_792_487)
        #expect(trend.buckets.reduce(Int64(0)) { $0 + $1.balanceMinor } == 1_792_487)
        #expect(trend.buckets.reduce(Int64(0)) { $0 + $1.grossIncomeMinor } == 1_830_000)
        #expect(trend.buckets.reduce(Int64(0)) { $0 + $1.refundMinor } == 3_000)
        #expect(pdf.generatedAt == exportGeneratedAt)
        #expect(pdf.rangeLabel == "2026年6月1日 至 2026年6月30日")
    }

    @Test("单币种隔离：CNY 报表不含 AUD 数据；AUD 报表只统计 AUD，符号/净资产/明细按 AUD")
    func currencyIsolation() throws {
        let fixture = makeExportFixture()

        let audTransactions = fixture.audTransactions
        #expect(audTransactions.count == 4)
        let audBuilder = LedgerExportDataBuilder(
            transactions: audTransactions,
            accounts: fixture.accounts, categories: fixture.categories, tags: fixture.tags,
            counterparties: fixture.counterparties, calendar: fixture.calendar
        )
        let audOptions = LedgerExportOptions(
            title: "Ledger 财务报表｜AUD",
            range: fixture.range,
            currencyCode: "AUD",
            generatedAt: exportGeneratedAt,
            appVersion: "1.0.0-test",
            includeDetails: true,
            includeCharts: true,
            netWorthTransactions: fixture.transactions
        )
        let audPDF = try audBuilder.pdfData(options: audOptions)
        let (_, audPages) = try pdfDocumentAndPages(audPDF.data)
        let audText = compactWhitespace(audPages.joined(separator: "\n"))

        #expect(audPDF.currencyCode == "AUD")
        #expect(audPDF.detailRowCount == 4)
        #expect(audPDF.overview.grossIncomeMinor == 5_000)
        #expect(audPDF.overview.incomeReversalMinor == 0)
        #expect(audPDF.overview.grossExpenseMinor == 1_500)
        #expect(audPDF.overview.refundMinor == 0)
        #expect(audPDF.overview.netExpenseMinor == 1_500)
        #expect(audPDF.overview.balanceMinor == 3_500)
        #expect(audPDF.closingAsset.assetMinor == 19_800)
        #expect(audPDF.closingAsset.liabilityMinor == 0)
        #expect(audPDF.closingAsset.netMinor == 19_800)
        #expect(audPDF.closingAsset.accountCount == 1)

        // AUD formatting uses the A$ symbol and never mentions CNY / ¥ / the CNY-only amounts.
        #expect(audText.contains("A$198.00"))
        #expect(audText.contains("A$35.00"))
        #expect(audText.contains("A$50.00"))
        #expect(audText.contains("A$15.00"))
        #expect(!audText.contains("CNY"))
        #expect(!audText.contains("¥"))
        #expect(!audText.contains("18,300.00"))
        #expect(!audText.contains("17,924.87"))
        // 4 detail rows: both transfers (—), AUD expense, AUD income; no CNY-only transactions.
        #expect(!audText.contains("聚餐我先付"))

        // CNY report built from CNY-filtered transactions must not contain AUD figures.
        let cnyBuilder = LedgerExportDataBuilder(
            transactions: fixture.cnyTransactions,
            accounts: fixture.accounts, categories: fixture.categories, tags: fixture.tags,
            counterparties: fixture.counterparties, calendar: fixture.calendar
        )
        let cnyPDF = try cnyBuilder.pdfData(options: LedgerExportOptions(
            title: "Ledger 财务报表｜CNY",
            range: fixture.range,
            currencyCode: "CNY",
            generatedAt: exportGeneratedAt,
            appVersion: "1.0.0-test",
            netWorthTransactions: fixture.transactions
        ))
        let (_, cnyPages) = try pdfDocumentAndPages(cnyPDF.data)
        let cnyText = compactWhitespace(cnyPages.joined(separator: "\n"))
        #expect(cnyPDF.detailRowCount == 20)
        #expect(!cnyText.contains("AUD"))
        #expect(!cnyText.contains("A$"))
        #expect(!cnyText.contains("澳洲咖啡"))
        #expect(!cnyText.contains("澳洲利息"))
        #expect(cnyText.contains("招商银行→澳洲账户")) // the CNY leg of the cross-currency transfer is shown
    }

    @Test("负净支出/收入冲回：跨期退款导致净支出为负时如实带符号列示并可读")
    func negativeNetExpenseAndReversal() throws {
        let fixture = makeExportFixture()

        // June: expense refund 50.00 for a May purchase; income reversal 20.00 for a May income.
        // June overview: gross income 0, reversal 20.00, net income −20.00,
        //                gross expense 0, refund 50.00, net expense −50.00, balance +30.00.
        let refundID = exportTxID(301)
        let reversalID = exportTxID(302)
        let mayExpenseAlloc = fixedUUID("000000000fb1")
        let mayIncomeAlloc = fixedUUID("000000000fb2")
        let refundTx = exportTx(
            refundID, .refund, at: shanghai(2026, 6, 10, 12, 0),
            note: "跨期退款", postings: [Posting(accountID: fixture.cash.id, currencyCode: "CNY", signedAmountMinor: 5_000, role: .account)],
            allocations: [exportAllocation(fixture.shopping, -5_000, originalAllocationID: mayExpenseAlloc)],
            refundDetails: RefundDetails(
                originalTransactionID: exportTxID(300), originalKind: .expense,
                lines: [RefundLine(originalAllocationID: mayExpenseAlloc, categoryID: fixture.shopping.id, amountMinor: 5_000)]
            )
        )
        let reversalTx = exportTx(
            reversalID, .refund, at: shanghai(2026, 6, 12, 12, 0),
            note: "跨期收入冲回", postings: [Posting(accountID: fixture.bank.id, currencyCode: "CNY", signedAmountMinor: -2_000, role: .account)],
            allocations: [exportAllocation(fixture.otherIncome, -2_000, originalAllocationID: mayIncomeAlloc)],
            refundDetails: RefundDetails(
                originalTransactionID: exportTxID(303), originalKind: .income,
                lines: [RefundLine(originalAllocationID: mayIncomeAlloc, categoryID: fixture.otherIncome.id, amountMinor: 2_000)]
            )
        )
        let builder = LedgerExportDataBuilder(
            transactions: [reversalTx, refundTx], // intentionally not chronological: builder sorts
            accounts: fixture.accounts, categories: fixture.categories, tags: fixture.tags,
            counterparties: fixture.counterparties, calendar: fixture.calendar
        )
        let options = LedgerExportOptions(
            title: "Ledger 财务报表｜负净支出",
            range: fixture.range,
            currencyCode: "CNY",
            generatedAt: exportGeneratedAt,
            appVersion: "1.0.0-test",
            includeDetails: true,
            includeCharts: true,
            netWorthTransactions: [refundTx, reversalTx]
        )
        let result = try builder.pdfData(options: options)
        #expect(result.overview.grossIncomeMinor == 0)
        #expect(result.overview.incomeReversalMinor == 2_000)
        #expect(result.overview.netIncomeMinor == -2_000)
        #expect(result.overview.grossExpenseMinor == 0)
        #expect(result.overview.refundMinor == 5_000)
        #expect(result.overview.netExpenseMinor == -5_000)
        #expect(result.overview.balanceMinor == 3_000)
        #expect(result.detailRowCount == 2)

        let (_, pages) = try pdfDocumentAndPages(result.data)
        let text = compactWhitespace(pages.joined(separator: "\n"))
        // Overview cards show signed negatives, notes explain them; category rows carry + net
        // for the expense category whose refund exceeds gross expense.
        #expect(text.contains("-¥50.00"))
        #expect(text.contains("-¥20.00"))
        #expect(text.contains("+¥30.00"))
        #expect(text.contains("净支出为负"))
        #expect(text.contains("净收入为负"))
        #expect(text.contains("退款大于当期支出"))
        #expect(text.contains("¥50.00"))
        #expect(text.contains("分类汇总·支出（CNY）"))
        #expect(text.contains("退款"))
        #expect(text.contains("+¥50.00")) // 购物 net is positive when refund > gross
        #expect(text.contains("其他收入"))
        #expect(text.contains("购物-50.00（退款冲减）"))
        #expect(text.contains("其他收入-20.00（收入冲回）"))
        // Chart handles a negative net expense bucket (baseline at the top; orange bar downwards).
        #expect(text.contains("收支趋势（按日，CNY）"))
        #expect(text.contains("-¥50.00"))
        #expect(text.contains("跨期退款"))
        // detail total (balance +30.00) = +0.30 in major units: "+30.00"; sum of effects 50 − 20 = 30.
        #expect(text.contains("+30.00"))
    }

    @Test("空数据 PDF：仍是有效分页文档，含标题/范围/币种/空说明/零值概览与账户口径净资产")
    func emptyPDF() throws {
        let fixture = makeExportFixture()
        let builder = LedgerExportDataBuilder(
            transactions: [],
            accounts: fixture.accounts, categories: fixture.categories, tags: fixture.tags,
            counterparties: fixture.counterparties, calendar: fixture.calendar
        )
        let options = LedgerExportOptions(
            title: "Ledger 财务报表｜空账期",
            range: fixture.range,
            rangeLabel: "2026年6月1日 至 2026年6月30日",
            currencyCode: "CNY",
            filterDescription: "分类：餐饮",
            generatedAt: exportGeneratedAt,
            appVersion: "1.0.0-test",
            includeDetails: true,
            includeCharts: true
        )
        let result = try builder.pdfData(options: options)
        let (document, pages) = try pdfDocumentAndPages(result.data)
        #expect(document.pageCount == result.pageCount)
        #expect(result.pageCount >= 1)
        #expect(result.detailRowCount == 0)
        #expect(result.overview.balanceMinor == 0)
        #expect(result.overview.transactionCount == 0)
        #expect(result.closingAsset.assetMinor == 600_000) // opening balances only: 1,000 + 5,000
        #expect(result.closingAsset.liabilityMinor == 20_000)
        #expect(result.closingAsset.netMinor == 580_000)

        let text = compactWhitespace(pages.joined(separator: "\n"))
        #expect(text.contains("Ledger财务报表｜空账期"))
        #expect(text.contains("2026年6月1日至2026年6月30日"))
        #expect(text.contains("CNY（人民币）"))
        #expect(text.contains("没有符合条件的交易"))
        #expect(text.contains("净资产（截至区间末）"))
        #expect(text.contains("+¥5,800.00")) // net worth from opening balances
        #expect(text.contains("¥6,000.00"))
        #expect(text.contains("¥200.00"))
        #expect(text.contains("¥0.00"))
        #expect(text.contains("本期无支出分类记录"))
        #expect(text.contains("本期无收入分类记录"))
        #expect(text.contains("本期无收支趋势数据"))
        #expect(text.contains("本期无明细记录"))
        #expect(text.contains("分类：餐饮"))
        for (index, page) in pages.enumerated() {
            #expect(compactWhitespace(page).contains("第\(index + 1)/\(result.pageCount)页"))
        }
    }

    @Test("PDF 选项：includeDetails=false 省略明细；includeCharts=false 省略趋势；显式 trendUnit/空区间处理")
    func optionalSectionsAndTrendUnits() throws {
        let fixture = makeExportFixture()
        // CNY-filtered transactions (the caller's export predicate), 20 rows.
        let builder = LedgerExportDataBuilder(
            transactions: fixture.cnyTransactions,
            accounts: fixture.accounts, categories: fixture.categories, tags: fixture.tags,
            counterparties: fixture.counterparties, calendar: fixture.calendar
        )
        let emptyBuilder = LedgerExportDataBuilder(
            transactions: [], accounts: fixture.accounts, categories: fixture.categories,
            tags: fixture.tags, counterparties: fixture.counterparties, calendar: fixture.calendar
        )

        var base = makeFixtureOptions(currencyCode: "CNY")
        base.netWorthTransactions = fixture.transactions
        let full = try builder.pdfData(options: base)

        var noDetails = base
        noDetails.includeDetails = false
        let summaryOnly = try builder.pdfData(options: noDetails)
        #expect(summaryOnly.detailRowCount == 0)
        #expect(summaryOnly.trend != nil)
        let summaryText = compactWhitespace(try pdfDocumentAndPages(summaryOnly.data).1.joined(separator: "\n"))
        #expect(!summaryText.contains("账单明细"))
        #expect(!summaryText.contains("收支影响(CNY)"))
        #expect(summaryText.contains("收支概览（CNY）"))
        #expect(summaryText.contains("分类汇总·支出（CNY）"))
        #expect(summaryOnly.pageCount <= full.pageCount)

        var noCharts = base
        noCharts.includeCharts = false
        let noTrend = try builder.pdfData(options: noCharts)
        #expect(noTrend.trend == nil)
        #expect(noTrend.detailRowCount == 20)
        let noTrendText = compactWhitespace(try pdfDocumentAndPages(noTrend.data).1.joined(separator: "\n"))
        #expect(!noTrendText.contains("收支趋势"))
        #expect(!noTrendText.contains("柱高按绝对值"))
        #expect(noTrendText.contains("账单明细（共20笔）"))

        // Explicit coarse unit: monthly buckets (one bucket for June).
        var monthly = base
        monthly.trendUnit = .month
        let monthlyResult = try builder.pdfData(options: monthly)
        #expect(monthlyResult.trend?.unit == .month)
        #expect(monthlyResult.trend?.buckets.count == 1)
        let monthlyText = compactWhitespace(try pdfDocumentAndPages(monthlyResult.data).1.joined(separator: "\n"))
        #expect(monthlyText.contains("收支趋势（按月，CNY）"))

        // Explicit daily unit on a long range is coarsened to keep the chart legible (≤60 buckets).
        var yearlyRange = base
        yearlyRange.range = DateRange(start: shanghai(2025, 1, 1), end: shanghai(2026, 7, 1))
        yearlyRange.trendUnit = .day
        yearlyRange.includeDetails = false
        let coarsened = try emptyBuilder.pdfData(options: yearlyRange)
        let unit = try #require(coarsened.trend?.unit)
        #expect(unit == .week || unit == .month || unit == .year)
        #expect((coarsened.trend?.buckets.count ?? 0) <= 60)

        // Zero-length range is a legal empty report (no buckets, no crash).
        var zeroRange = base
        zeroRange.range = DateRange(start: shanghai(2026, 6, 1), end: shanghai(2026, 6, 1))
        zeroRange.includeDetails = true
        zeroRange.includeCharts = true
        zeroRange.netWorthTransactions = []
        let zero = try emptyBuilder.pdfData(options: zeroRange)
        #expect(zero.pageCount >= 1)
        #expect(zero.overview.balanceMinor == 0)
        #expect(zero.trend?.buckets.isEmpty == true)
        let zeroText = compactWhitespace(try pdfDocumentAndPages(zero.data).1.joined(separator: "\n"))
        #expect(zeroText.contains("本期无收支趋势数据"))
        #expect(zeroText.contains("没有符合条件的交易"))
        #expect(zeroText.contains("第1/\(zero.pageCount)页"))
    }
}

// ============================================================================
// MARK: - 5. Real LedgerStore → projection → export integration
// ============================================================================

@Suite("Export 真实 LedgerStore 集成：记账 → 投影 → XLSX/PDF")
@MainActor
struct ExportStoreIntegrationTests {
    @Test("通过 LedgerStore 真实校验写入支出/收入/转账/退款/校准，再导出 XLSX 与 PDF 并核对")
    func storeToExport() async throws {
        // The world clock must be after all transactions (the store rejects future occurredAt).
        let world = try await makeM1World(now: utcDate(2026, 7, 1, 12, 0))
        let cash = try await world.addAccount(name: "现金", initial: 100_000)
        let bank = try await world.addAccount(name: "银行卡", initial: 500_000, typeName: "银行卡")
        let travel = try await world.store.addTag(Tag(name: "旅行"))
        let laowang = try await world.store.addCounterparty(Counterparty(name: "老王", kind: .merchant))

        let expense = try await world.addExpense(
            account: cash, amount: 12_340, category: "餐饮",
            at: world.date(2026, 6, 2), note: "=1+1 真实账本",
            tagIDs: [travel.id], counterpartyID: laowang.id
        )
        _ = try await world.addIncome(
            account: bank, amount: 500_000, category: "工资",
            at: world.date(2026, 6, 3), note: "六月工资"
        )
        _ = try await world.transfer(from: bank, to: cash, amount: 20_000, at: world.date(2026, 6, 5))
        let allocationID = try #require(expense.allocations.first?.id)
        _ = try await world.store.createTransaction(
            TransactionDraft(
                kind: .refund,
                occurredAt: world.date(2026, 6, 10),
                amountMinor: 2_000,
                accountID: cash.id,
                refundOriginalTransactionID: expense.logicalID,
                refundLines: [RefundLineDraft(originalAllocationID: allocationID, amountMinor: 2_000)]
            ),
            requestID: UUID()
        )
        _ = try await world.addExpense(account: cash, amount: 3_000, category: "交通", at: world.date(2026, 6, 12), note: "地铁")
        // Cash before adjustment: 1,000 − 123.40 + 200 + 20 − 30 = 1,066.60; actual = 1,070.00 (+3.40).
        _ = try await world.adjust(account: cash, actual: 107_000, at: world.date(2026, 6, 20), reason: "盘点")
        #expect(world.store.currentBalance(for: cash.id) == 107_000)
        #expect(world.store.currentBalance(for: bank.id) == 980_000)

        let june = DateRange(start: world.date(2026, 6, 1, 0, 0), end: world.date(2026, 7, 1, 0, 0))
        let filtered = try world.store.transactions(matching: TransactionFilter(occurredAt: june))
        #expect(filtered.count == 6)
        #expect(filtered.contains { $0.kind == .refund })

        let options = LedgerExportOptions(
            title: "Ledger 财务报表｜2026年6月",
            range: june,
            rangeLabel: nil, // derived: 2026-06-01 至 2026-06-30
            currencyCode: "CNY",
            filterDescription: "全部账户；全部类型",
            generatedAt: world.now,
            appVersion: "1.0.0-integration",
            includeDetails: true,
            includeCharts: true,
            netWorthTransactions: world.store.transactions
        )
        let builder = LedgerExportDataBuilder(
            transactions: filtered,
            accounts: world.store.accounts,
            categories: world.store.categories,
            tags: world.store.tags,
            counterparties: world.store.counterparties,
            calendar: world.store.calendar
        )

        // ---- XLSX from the real store ----
        let xlsx = try builder.xlsxData(options: options)
        let zip = try #require(readStoredZip(xlsx))
        #expect(try workbookSheetNames(zip) == ["账单明细", "账户资金变动", "分币种收支汇总", "分类汇总"])
        let sheet1 = try parseSheet(zip, 1)
        let sheet2 = try parseSheet(zip, 2)
        let sheet3 = try parseSheet(zip, 3)
        let sheet4 = try parseSheet(zip, 4)
        #expect(sheet1.rowCount == 7) // header + 6 transactions
        #expect(sheet2.rowCount == 8) // header + 7 postings
        #expect(sheet3.rowCount == 2) // header + CNY only
        #expect(sheet4.rowCount == 4) // header + 餐饮/交通/工资
        #expect(cellText(sheet3, 1, 2) == "CNY")
        #expect(cellInt(sheet3, 2, 2) == 500_000)   // gross income 5,000.00
        #expect(cellInt(sheet3, 8, 2) == 15_340)    // gross expense 123.40 + 30.00
        #expect(cellInt(sheet3, 10, 2) == 2_000)    // refund 20.00
        #expect(cellInt(sheet3, 12, 2) == 13_340)   // net expense 133.40
        #expect(cellInt(sheet3, 14, 2) == 486_660)  // balance 4,866.60
        #expect(cellInt(sheet3, 16, 2) == 4)        // 4 txns with allocations (transfer/adjustment excluded)
        #expect(cellText(sheet3, 15, 2) == "4866.60")

        // The store-generated UUIDs are real logical IDs; text fields survive validation + export.
        let exportedIDs = Set((2...sheet1.rowCount).compactMap { cellText(sheet1, 1, $0) })
        #expect(exportedIDs == Set(filtered.map { $0.logicalID.uuidString }))
        let noteRows = (2...sheet1.rowCount).filter { cellText(sheet1, 17, $0) == "=1+1 真实账本" }
        #expect(noteRows.count == 1)
        #expect(sheet1.cells[cellRef(17, noteRows[0])]?.type == "inlineStr")
        let travelRow = try #require(noteRows.first)
        #expect(cellText(sheet1, 15, travelRow) == "旅行")
        #expect(cellText(sheet1, 16, travelRow) == "老王")
        // 交通 category row appears; 未分类 (fee category) does not (no fees in this store scenario).
        let categoryNames = (2...sheet4.rowCount).compactMap { cellText(sheet4, 2, $0) }
        #expect(categoryNames.contains("餐饮"))
        #expect(categoryNames.contains("交通"))
        #expect(categoryNames.contains("工资"))
        #expect(!categoryNames.contains("未分类"))

        // ---- PDF from the real store ----
        let pdf = try builder.pdfData(options: options)
        #expect(pdf.rangeLabel == "2026-06-01 至 2026-06-30")
        #expect(pdf.detailRowCount == 6)
        #expect(pdf.overview.grossIncomeMinor == 500_000)
        #expect(pdf.overview.grossExpenseMinor == 15_340)
        #expect(pdf.overview.refundMinor == 2_000)
        #expect(pdf.overview.netExpenseMinor == 13_340)
        #expect(pdf.overview.balanceMinor == 486_660)
        #expect(pdf.closingAsset.assetMinor == 1_087_000) // cash 1,070.00 + bank 9,800.00
        #expect(pdf.closingAsset.liabilityMinor == 0)
        #expect(pdf.closingAsset.netMinor == 1_087_000)
        #expect(pdf.closingAsset.accountCount == 2)

        let (pdfDoc, pages) = try pdfDocumentAndPages(pdf.data)
        #expect(pdfDoc.pageCount == pdf.pageCount)
        #expect(pdf.pageCount >= 1)
        let text = compactWhitespace(pages.joined(separator: "\n"))
        #expect(text.contains("Ledger财务报表｜2026年6月"))
        #expect(text.contains("2026-06-01至2026-06-30"))
        #expect(text.contains("CNY（人民币）"))
        #expect(text.contains("¥5,000.00"))
        #expect(text.contains("+¥4,866.60"))
        #expect(text.contains("¥153.40"))
        #expect(text.contains("¥133.40"))
        #expect(text.contains("¥10,870.00"))
        #expect(text.contains("+¥10,870.00"))
        #expect(text.contains("真实账本"))
        #expect(text.contains("交通"))
        #expect(text.contains("地铁"))
        #expect(text.contains("餐饮"))
        #expect(text.contains("合计（6笔）"))
        for (index, page) in pages.enumerated() {
            #expect(compactWhitespace(page).contains("第\(index + 1)/\(pdf.pageCount)页"))
        }
    }
}

// ============================================================================
// MARK: - 6. 20k scale performance + artifacts for external validation
// ============================================================================

private struct PerfFixture {
    let calendar: ReportingCalendar
    let range: DateRange
    let accounts: [Account]
    let categories: [Category]
    let transactions: [TransactionAggregate]
}

private func makePerfFixture(count: Int) -> PerfFixture {
    let calendar = try! ReportingCalendar(timeZoneID: "UTC", firstWeekday: 2)
    let range = DateRange(start: utcDate(2026, 6, 1), end: utcDate(2026, 7, 1))
    let typeID = fixedUUID("0000000000aa")
    let cash = Account(
        id: fixedUUID("0000000000a1"), name: "现金", typeID: typeID, currencyCode: "CNY",
        initialBalanceMinor: 0, openingDate: utcDate(2026, 1, 1), sortOrder: 0
    )
    let food = Category(id: fixedUUID("0000000000c1"), name: "餐饮", direction: .expense, sortOrder: 0)
    let salary = Category(id: fixedUUID("0000000000c6"), name: "工资", direction: .income, sortOrder: 0)
    let start = range.start
    let duration = range.end.timeIntervalSince(start)
    var txs: [TransactionAggregate] = []
    txs.reserveCapacity(count)
    for index in 0..<count {
        let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index + 1))!
        let date = start.addingTimeInterval(duration * (Double(index) + 0.5) / Double(count))
        let isIncome = index % 10 == 0
        let amount: Int64 = isIncome ? 100_000 + Int64(index % 500) : 1_000 + Int64(index % 500)
        let category = isIncome ? salary : food
        txs.append(TransactionAggregate(
            logicalID: id,
            kind: isIncome ? .income : .expense,
            occurredAt: date,
            eventTimeZoneID: "UTC",
            note: "批量交易 \(index)",
            postings: [Posting(
                accountID: cash.id, currencyCode: "CNY",
                signedAmountMinor: isIncome ? amount : -amount, role: .account
            )],
            allocations: [Allocation(
                categoryID: category.id, direction: category.direction,
                currencyCode: "CNY", signedAmountMinor: amount
            )],
            createdAt: date,
            updatedAt: date
        ))
    }
    return PerfFixture(
        calendar: calendar,
        range: range,
        accounts: [cash],
        categories: [food, salary],
        transactions: txs
    )
}

@Suite("Export 20k 规模性能与外部验证样例", .serialized)
struct ExportPerformanceTests {
    @Test("20,000 笔交易：XLSX 生成耗时/体积/行数；摘要 PDF 耗时/页数/体积；可选明细 PDF（LEDGER_EXPORT_PERF_PDF_DETAILS=1）")
    func twentyThousandRows() throws {
        let count = 20_000
        let fixture = makePerfFixture(count: count)
        let builder = LedgerExportDataBuilder(
            transactions: fixture.transactions,
            accounts: fixture.accounts,
            categories: fixture.categories,
            tags: [],
            counterparties: [],
            calendar: fixture.calendar
        )
        let options = LedgerExportOptions(
            title: "Ledger 财务报表｜20k 压测",
            range: fixture.range,
            rangeLabel: "2026-06-01 至 2026-06-30",
            currencyCode: "CNY",
            filterDescription: "全部有效交易",
            generatedAt: utcDate(2026, 7, 1, 9, 0),
            appVersion: "1.0.0-perf",
            includeDetails: true,
            includeCharts: true,
            netWorthTransactions: fixture.transactions
        )

        // ---- XLSX 20k ----
        let xlsxStart = Date()
        let xlsx = try builder.xlsxData(options: options)
        let xlsxSeconds = Date().timeIntervalSince(xlsxStart)
        let zip = try #require(readStoredZip(xlsx))
        // Counting rows in the raw sheet XML is much faster than building a 20k-cell dictionary
        // just to throw it away; the small summary sheets are still parsed and asserted.
        let sheet1XML = String(decoding: try #require(zip["xl/worksheets/sheet1.xml"]), as: UTF8.self)
        let sheet2XML = String(decoding: try #require(zip["xl/worksheets/sheet2.xml"]), as: UTF8.self)
        let sheet1RowCount = sheet1XML.components(separatedBy: "<row ").count - 1
        let sheet2RowCount = sheet2XML.components(separatedBy: "<row ").count - 1
        #expect(sheet1RowCount == count + 1)
        #expect(sheet2RowCount == count + 1)
        let sheet3 = try parseSheet(zip, 3)
        #expect(cellInt(sheet3, 16, 2) == Int64(count))
        let sheet4 = try parseSheet(zip, 4)
        #expect(sheet4.rowCount == 3) // 餐饮 + 工资
        print(String(format: "[ExportPerf] XLSX 20k: %.2fs, %d bytes (%.1f MB), sheet1 rows=%d, sheet2 rows=%d", xlsxSeconds, xlsx.count, Double(xlsx.count) / 1_048_576.0, sheet1RowCount, sheet2RowCount))
        #expect(xlsx.count > 1_000_000)

        // ---- PDF summary (no detail table): overview + categories + 30-day trend ----
        var summaryOptions = options
        summaryOptions.includeDetails = false
        let pdfStart = Date()
        let summaryPDF = try builder.pdfData(options: summaryOptions)
        let pdfSeconds = Date().timeIntervalSince(pdfStart)
        #expect(summaryPDF.data.starts(with: Data("%PDF-".utf8)))
        #expect(summaryPDF.detailRowCount == 0)
        #expect(summaryPDF.overview.transactionCount == count)
        #expect(summaryPDF.trend?.buckets.count == 30)
        let (summaryDoc, _) = try pdfDocumentAndPages(summaryPDF.data)
        #expect(summaryDoc.pageCount == summaryPDF.pageCount)
        #expect(summaryPDF.pageCount >= 2)
        print(String(format: "[ExportPerf] PDF 20k summary: %.2fs, %d pages, %d bytes (%.2f MB)", pdfSeconds, summaryPDF.pageCount, summaryPDF.data.count, Double(summaryPDF.data.count) / 1_048_576.0))

        // ---- PDF with all 20k detail rows (opt-in: slow by design; run with LEDGER_EXPORT_PERF_PDF_DETAILS=1) ----
        if ProcessInfo.processInfo.environment["LEDGER_EXPORT_PERF_PDF_DETAILS"] == "1" {
            let detailStart = Date()
            let detailPDF = try builder.pdfData(options: options)
            let detailSeconds = Date().timeIntervalSince(detailStart)
            #expect(detailPDF.detailRowCount == count)
            #expect(detailPDF.pageCount > 100)
            #expect(detailPDF.data.starts(with: Data("%PDF-".utf8)))
            print(String(format: "[ExportPerf] PDF 20k details: %.2fs, %d pages, %d bytes (%.2f MB)", detailSeconds, detailPDF.pageCount, detailPDF.data.count, Double(detailPDF.data.count) / 1_048_576.0))
        }
    }

    @Test("导出样例落盘供 openpyxl / PDFKit 外部复核（设置 LEDGER_EXPORT_ARTIFACT_DIR 时生效）")
    func writeArtifacts() throws {
        guard let directory = ProcessInfo.processInfo.environment["LEDGER_EXPORT_ARTIFACT_DIR"],
              !directory.isEmpty else {
            return
        }
        let fixture = makeExportFixture()
        let builder = makeFixtureBuilder(fixture)
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let xlsxOptions = makeFixtureOptions()
        let xlsxData = try builder.xlsxData(options: xlsxOptions)
        try xlsxData.write(to: dirURL.appendingPathComponent("ledger-export-fixture.xlsx"), options: .atomic)

        let cnyBuilder = LedgerExportDataBuilder(
            transactions: fixture.cnyTransactions, accounts: fixture.accounts,
            categories: fixture.categories, tags: fixture.tags,
            counterparties: fixture.counterparties, calendar: fixture.calendar
        )
        let cnyOptions = makeFixtureOptions(currencyCode: "CNY")
        let cnyPDF = try cnyBuilder.pdfData(options: cnyOptions)
        try cnyPDF.data.write(to: dirURL.appendingPathComponent("ledger-report-cny.pdf"), options: .atomic)

        let audOptions = makeFixtureOptions(currencyCode: "AUD")
        let audBuilder = LedgerExportDataBuilder(
            transactions: fixture.audTransactions, accounts: fixture.accounts,
            categories: fixture.categories, tags: fixture.tags,
            counterparties: fixture.counterparties, calendar: fixture.calendar
        )
        let audPDF = try audBuilder.pdfData(options: audOptions)
        try audPDF.data.write(to: dirURL.appendingPathComponent("ledger-report-aud.pdf"), options: .atomic)

        let emptyBuilder = LedgerExportDataBuilder(
            transactions: [], accounts: fixture.accounts, categories: fixture.categories,
            tags: fixture.tags, counterparties: fixture.counterparties, calendar: fixture.calendar
        )
        let emptyXLSX = try emptyBuilder.xlsxData(options: makeFixtureOptions())
        try emptyXLSX.write(to: dirURL.appendingPathComponent("ledger-export-empty.xlsx"), options: .atomic)
        let emptyPDF = try emptyBuilder.pdfData(options: makeFixtureOptions(currencyCode: "CNY"))
        try emptyPDF.data.write(to: dirURL.appendingPathComponent("ledger-report-empty.pdf"), options: .atomic)

        print("[ExportArtifacts] wrote fixture xlsx/pdf/empty files to \(dirURL.path)")
    }
}
