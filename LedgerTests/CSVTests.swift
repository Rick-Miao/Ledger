import Foundation
import Testing
@testable import LedgerCore

// Foundation/ObjC 的 `Category` 与 Swift Testing 的 `Tag` 会与领域模型同名，显式限定。
private typealias Category = LedgerCore.Category
private typealias Tag = LedgerCore.Tag

// MARK: - 测试夹具

private enum CSVFixtures {
    static let cashID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    static let bankID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    static let usdAccountID = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
    static let jpyAccountID = UUID(uuidString: "33333333-3333-4333-8333-333333333334")!
    static let archivedAccountID = UUID(uuidString: "11111111-1111-4111-8111-111111111119")!

    static let foodID = UUID(uuidString: "44444444-4444-4444-8444-444444444441")!
    static let snackID = UUID(uuidString: "44444444-4444-4444-8444-444444444442")!
    static let transportID = UUID(uuidString: "44444444-4444-4444-8444-444444444443")!
    static let salaryID = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
    static let expenseDefaultID = UUID(uuidString: "44444444-4444-4444-8444-444444444445")!
    static let incomeDefaultID = UUID(uuidString: "44444444-4444-4444-8444-444444444446")!

    static let tagTravelID = UUID(uuidString: "55555555-5555-4555-8555-555555555551")!
    static let tagReimburseID = UUID(uuidString: "55555555-5555-4555-8555-555555555552")!
    static let merchantID = UUID(uuidString: "66666666-6666-4666-8666-666666666661")!
    static let personID = UUID(uuidString: "66666666-6666-4666-8666-666666666662")!

    static let expenseTxID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1")!
    static let incomeTxID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2")!
    static let transferTxID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3")!
    static let refundTxID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4")!
    static let sharedTxID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa5")!
    static let settlementTxID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa6")!
    static let adjustmentTxID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa7")!
    static let deletedTxID = UUID(uuidString: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa8")!

    static let batchID = UUID(uuidString: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1")!
    static let allocationFoodID = UUID(uuidString: "cccccccc-cccc-4ccc-8ccc-ccccccccccc1")!
    static let allocationSnackID = UUID(uuidString: "cccccccc-cccc-4ccc-8ccc-ccccccccccc2")!
    static let refundAllocationID = UUID(uuidString: "cccccccc-cccc-4ccc-8ccc-ccccccccccc3")!
    static let participantID = UUID(uuidString: "dddddddd-dddd-4ddd-8ddd-ddddddddddd1")!
    static let ruleID = UUID(uuidString: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeee1")!
    static let templateID = UUID(uuidString: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeee2")!
    static let receivableID = DeterministicID.systemAccountID(kind: .receivable, currencyCode: "CNY")

    static func accountTypeID() -> UUID { DeterministicID.uuid("accountType.cash") }

    static func date(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: iso) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: iso)!
    }

    static func accounts(includeArchived: Bool = false) -> [Account] {
        var result = [
            Account(id: cashID, name: "现金", typeID: accountTypeID(), currencyCode: "CNY", initialBalanceMinor: 100000, openingDate: date("2026-01-01T00:00:00+08:00")),
            Account(id: bankID, name: "招商银行", typeID: accountTypeID(), currencyCode: "CNY", initialBalanceMinor: 500000, openingDate: date("2026-01-01T00:00:00+08:00")),
            Account(id: usdAccountID, name: "美元信用卡", typeID: LedgerBootstrap.creditCardTypeID, currencyCode: "USD", openingDate: date("2026-01-01T00:00:00+08:00")),
            Account(id: jpyAccountID, name: "日元钱包", typeID: accountTypeID(), currencyCode: "JPY", openingDate: date("2026-01-01T00:00:00+08:00"))
        ]
        if includeArchived {
            result.append(Account(id: archivedAccountID, name: "旧账户", typeID: accountTypeID(), currencyCode: "CNY", openingDate: date("2026-01-01T00:00:00+08:00"), isArchived: true))
        }
        return result
    }

    static func categories() -> [Category] {
        [
            Category(id: foodID, name: "餐饮", direction: .expense),
            Category(id: snackID, name: "零食", direction: .expense),
            Category(id: transportID, name: "交通", direction: .expense),
            Category(id: salaryID, name: "工资", direction: .income),
            Category(id: expenseDefaultID, name: "未分类", direction: .expense, isSystem: true),
            Category(id: incomeDefaultID, name: "未分类", direction: .income, isSystem: true)
        ]
    }

    static func tags() -> [Tag] {
        [
            Tag(id: tagTravelID, name: "旅行"),
            Tag(id: tagReimburseID, name: "报销")
        ]
    }

    static func counterparties() -> [Counterparty] {
        [
            Counterparty(id: merchantID, name: "咖啡店", kind: .merchant),
            Counterparty(id: personID, name: "小明", kind: .person)
        ]
    }

    static func lookup() -> LedgerCSVLookup {
        LedgerCSVLookup(accounts: accounts(), categories: categories(), tags: tags(), counterparties: counterparties())
    }

    // MARK: 聚合夹具（覆盖所有交易类型与元数据）

    static func expense() -> TransactionAggregate {
        let occurred = date("2026-12-01T08:30:00.123+08:00")
        let created = date("2026-12-01T08:31:00.456+08:00")
        let foodAllocation = Allocation(
            id: allocationFoodID, categoryID: foodID, direction: .expense, currencyCode: "CNY",
            signedAmountMinor: 1000, note: "午餐"
        )
        let snackAllocation = Allocation(
            id: allocationSnackID, categoryID: snackID, direction: .expense, currencyCode: "CNY",
            signedAmountMinor: 234, note: "=零食"
        )
        return TransactionAggregate(
            logicalID: expenseTxID,
            kind: .expense,
            occurredAt: occurred,
            eventTimeZoneID: "Asia/Shanghai",
            note: "=SUM(A1), \"中文引号\"\n第二行 +末尾, ok",
            counterpartyID: merchantID,
            tagIDs: [tagTravelID, tagReimburseID],
            source: .manual,
            payloadVersion: 1,
            postings: [
                Posting(id: UUID(uuidString: "99999999-9999-4999-8999-999999999991")!, accountID: cashID, currencyCode: "CNY", signedAmountMinor: -1234, role: .account)
            ],
            allocations: [foodAllocation, snackAllocation],
            idempotencyKey: "idem-expense-1",
            templateID: templateID,
            createdAt: created,
            updatedAt: created
        )
    }

    static func income() -> TransactionAggregate {
        let occurred = date("2026-12-05T09:00:00.000+08:00")
        let created = date("2026-12-05T09:01:00.000+08:00")
        return TransactionAggregate(
            logicalID: incomeTxID,
            kind: .income,
            occurredAt: occurred,
            eventTimeZoneID: "Asia/Shanghai",
            note: "十二月工资",
            counterpartyID: nil,
            tagIDs: [tagTravelID],
            source: .recurring,
            payloadVersion: 1,
            postings: [
                Posting(id: UUID(uuidString: "99999999-9999-4999-8999-999999999992")!, accountID: bankID, currencyCode: "CNY", signedAmountMinor: 500000, role: .account)
            ],
            allocations: [
                Allocation(id: UUID(uuidString: "cccccccc-cccc-4ccc-8ccc-ccccccccccc4")!, categoryID: salaryID, direction: .income, currencyCode: "CNY", signedAmountMinor: 500000)
            ],
            occurrenceKey: "rule|1764896400000",
            importExternalID: "EXT-SALARY-202612",
            idempotencyKey: "idem-income-1",
            recurringRuleID: ruleID,
            createdAt: created,
            updatedAt: created
        )
    }

    static func transfer() -> TransactionAggregate {
        let occurred = date("2026-12-02T10:00:00.250+08:00")
        let created = date("2026-12-02T10:01:00.250+08:00")
        let fee = TransferFeeDetails(accountID: bankID, currencyCode: "CNY", amountMinor: 500, categoryID: transportID, note: "跨境手续费")
        let details = TransferDetails(
            sourceAccountID: bankID,
            targetAccountID: usdAccountID,
            sourceAmountMinor: 50000,
            targetAmountMinor: 7000,
            sourceCurrencyCode: "CNY",
            targetCurrencyCode: "USD",
            fee: fee
        )
        return TransactionAggregate(
            logicalID: transferTxID,
            kind: .transfer,
            occurredAt: occurred,
            eventTimeZoneID: "Asia/Shanghai",
            note: "跨境转账，含手续费",
            counterpartyID: nil,
            tagIDs: [tagTravelID],
            source: .template,
            payloadVersion: 1,
            postings: [
                Posting(id: UUID(uuidString: "99999999-9999-4999-8999-999999999993")!, accountID: bankID, currencyCode: "CNY", signedAmountMinor: -50000, role: .account),
                Posting(id: UUID(uuidString: "99999999-9999-4999-8999-999999999994")!, accountID: usdAccountID, currencyCode: "USD", signedAmountMinor: 7000, role: .account),
                Posting(id: UUID(uuidString: "99999999-9999-4999-8999-999999999995")!, accountID: bankID, currencyCode: "CNY", signedAmountMinor: -500, role: .fee)
            ],
            allocations: [
                Allocation(id: UUID(uuidString: "cccccccc-cccc-4ccc-8ccc-ccccccccccc5")!, categoryID: transportID, direction: .expense, currencyCode: "CNY", signedAmountMinor: 500, note: "手续费")
            ],
            importBatchID: batchID,
            transferDetails: details,
            createdAt: created,
            updatedAt: created
        )
    }

    static func refund() -> TransactionAggregate {
        let original = expense()
        let occurred = date("2026-12-03T12:00:00.000+08:00")
        let created = date("2026-12-03T12:01:00.000+08:00")
        let refundDetails = RefundDetails(
            originalTransactionID: original.logicalID,
            originalKind: .expense,
            lines: [RefundLine(originalAllocationID: allocationFoodID, categoryID: foodID, amountMinor: 500)]
        )
        return TransactionAggregate(
            logicalID: refundTxID,
            kind: .refund,
            occurredAt: occurred,
            eventTimeZoneID: "Asia/Shanghai",
            note: "退款到账",
            counterpartyID: merchantID,
            tagIDs: [tagTravelID],
            source: .manual,
            payloadVersion: 1,
            postings: [
                Posting(id: UUID(uuidString: "99999999-9999-4999-8999-999999999996")!, accountID: cashID, currencyCode: "CNY", signedAmountMinor: 500, role: .account)
            ],
            allocations: [
                Allocation(id: refundAllocationID, categoryID: foodID, direction: .expense, currencyCode: "CNY", signedAmountMinor: -500, note: "部分退款", originalAllocationID: allocationFoodID)
            ],
            originalTransactionID: original.logicalID,
            refundDetails: refundDetails,
            createdAt: created,
            updatedAt: created
        )
    }

    static func sharedExpense() -> TransactionAggregate {
        let occurred = date("2026-12-04T19:30:00.000+08:00")
        let created = date("2026-12-04T19:31:00.000+08:00")
        let participant = ShareParticipant(id: participantID, counterpartyID: personID, allocatedMinor: 20000)
        let details = SharedExpenseDetails(
            payerKind: .iPaid,
            payerAccountID: cashID,
            payerCounterpartyID: nil,
            totalMinor: 30000,
            ownMinor: 10000,
            participants: [participant],
            currencyCode: "CNY"
        )
        return TransactionAggregate(
            logicalID: sharedTxID,
            kind: .sharedExpense,
            occurredAt: occurred,
            eventTimeZoneID: "Asia/Shanghai",
            note: "聚餐我先付",
            counterpartyID: merchantID,
            tagIDs: [tagTravelID],
            source: .manual,
            payloadVersion: 1,
            postings: [
                Posting(id: UUID(uuidString: "99999999-9999-4999-8999-999999999997")!, accountID: cashID, currencyCode: "CNY", signedAmountMinor: -30000, role: .account),
                Posting(id: UUID(uuidString: "99999999-9999-4999-8999-999999999998")!, accountID: receivableID, currencyCode: "CNY", signedAmountMinor: 20000, role: .receivable)
            ],
            allocations: [
                Allocation(id: UUID(uuidString: "cccccccc-cccc-4ccc-8ccc-ccccccccccc6")!, categoryID: foodID, direction: .expense, currencyCode: "CNY", signedAmountMinor: 10000, note: "本人份额")
            ],
            sharedExpenseDetails: details,
            createdAt: created,
            updatedAt: created
        )
    }

    static func settlement() -> TransactionAggregate {
        let shared = sharedExpense()
        let occurred = date("2026-12-06T09:15:00.000+08:00")
        let created = date("2026-12-06T09:16:00.000+08:00")
        let details = SharedSettlementDetails(
            originalTransactionID: shared.logicalID,
            participantID: participantID,
            counterpartyID: personID,
            direction: .receive,
            amountMinor: 20000,
            currencyCode: "CNY"
        )
        return TransactionAggregate(
            logicalID: settlementTxID,
            kind: .sharedSettlement,
            occurredAt: occurred,
            eventTimeZoneID: "Asia/Shanghai",
            note: "小明还款",
            counterpartyID: personID,
            tagIDs: [],
            source: .manual,
            payloadVersion: 1,
            postings: [
                Posting(id: UUID(uuidString: "99999999-9999-4999-8999-999999999999")!, accountID: bankID, currencyCode: "CNY", signedAmountMinor: 20000, role: .account),
                Posting(id: UUID(uuidString: "99999999-9999-4999-8999-99999999999a")!, accountID: receivableID, currencyCode: "CNY", signedAmountMinor: -20000, role: .receivable)
            ],
            allocations: [],
            originalTransactionID: shared.logicalID,
            settlementDetails: details,
            createdAt: created,
            updatedAt: created
        )
    }

    static func adjustment() -> TransactionAggregate {
        let occurred = date("2026-12-07T21:00:00.000+08:00")
        let created = date("2026-12-07T21:01:00.000+08:00")
        let details = AdjustmentDetails(
            accountID: cashID,
            actualBalanceMinor: 95000,
            bookBalanceMinor: 100000,
            differenceMinor: -5000,
            reason: "盘点差异"
        )
        return TransactionAggregate(
            logicalID: adjustmentTxID,
            kind: .adjustment,
            occurredAt: occurred,
            eventTimeZoneID: "Asia/Shanghai",
            note: "现金盘点校准",
            counterpartyID: nil,
            tagIDs: [],
            source: .shortcut,
            payloadVersion: 1,
            postings: [
                Posting(id: UUID(uuidString: "99999999-9999-4999-8999-99999999999b")!, accountID: cashID, currencyCode: "CNY", signedAmountMinor: -5000, role: .account)
            ],
            allocations: [],
            adjustmentDetails: details,
            createdAt: created,
            updatedAt: created
        )
    }

    static func deleted() -> TransactionAggregate {
        var transaction = expense()
        transaction.logicalID = deletedTxID
        transaction.note = "已删除的交易"
        transaction.deletedAt = date("2026-12-08T10:00:00.000+08:00")
        return transaction
    }

    /// 全部有效交易（顺序固定）：支出、收入、转账、退款、分账、分账结算、调整。
    static func activeTransactions() -> [TransactionAggregate] {
        [expense(), income(), transfer(), refund(), sharedExpense(), settlement(), adjustment()]
    }

    static func allTransactions() -> [TransactionAggregate] {
        activeTransactions() + [deleted()]
    }
}

private struct CSVTestFailure: Error {
    let message: String
}

private func csvDate(_ iso: String) -> Date {
    CSVFixtures.date(iso)
}

/// 解析导出的 CSV，把数据行映射为“表头 → 单元格”。
private func csvRowsByHeader(_ data: Data) throws -> [[String: String]] {
    let document = try CSVParser.parse(data)
    let headers = document.rows[0].values
    return document.dataRows.map { row in
        var values: [String: String] = [:]
        for (index, header) in headers.enumerated() where index < row.values.count {
            values[header] = row.values[index]
        }
        return values
    }
}

private func csvExportRows(_ transactions: [TransactionAggregate], lookup: LedgerCSVLookup = CSVFixtures.lookup()) throws -> [[String]] {
    let data = try LedgerCSVExporter.export(transactions: transactions, lookup: lookup)
    return try CSVParser.parse(data).rows.map(\.values)
}

/// 篡改导出结果中某一行的某一列，然后以 Ledger 格式导入。
private func csvTamperedImport(
    transactions: [TransactionAggregate],
    lookup: LedgerCSVLookup = CSVFixtures.lookup(),
    rowIndex: Int = 0,
    column: String,
    value: String
) throws -> LedgerCSVImportResult {
    var rows = try csvExportRows(transactions, lookup: lookup)
    guard let index = rows[0].firstIndex(of: column) else {
        throw CSVTestFailure(message: "导出表头缺少列 \(column)")
    }
    rows[rowIndex + 1][index] = value
    return try LedgerCSVImporter.importCSV(data: CSVWriter.data(rows), options: LedgerCSVImportOptions(lookup: lookup))
}

// MARK: - 通用 CSV 测试辅助

private let csvGenericHeaders = ["日期", "账户", "币种", "金额", "类型", "分类", "标签", "备注", "商家", "流水号"]

private func csvGenericDefaultMapping(
    positive: GenericCSVDirection? = .income,
    negative: GenericCSVDirection? = .expense,
    dateFormat: String? = "yyyy-MM-dd",
    decimalSeparator: Character? = ".",
    tagSeparator: String = ";"
) -> GenericCSVMapping {
    GenericCSVMapping(
        dateColumn: "日期",
        accountColumn: "账户",
        currencyColumn: "币种",
        amountColumn: "金额",
        typeColumn: "类型",
        categoryColumn: "分类",
        tagsColumn: "标签",
        noteColumn: "备注",
        merchantColumn: "商家",
        externalIDColumn: "流水号",
        positiveDirection: positive,
        negativeDirection: negative,
        dateFormat: dateFormat,
        amountDecimalSeparator: decimalSeparator,
        tagSeparator: tagSeparator
    )
}

private func csvGenericLookup(includeArchived: Bool = false) -> GenericCSVLookup {
    GenericCSVLookup(
        accounts: CSVFixtures.accounts(includeArchived: includeArchived),
        categories: CSVFixtures.categories(),
        tags: CSVFixtures.tags(),
        counterparties: CSVFixtures.counterparties()
    )
}

private func csvGenericImport(
    bodyRows: [[String]],
    mapping: GenericCSVMapping = csvGenericDefaultMapping(),
    headers: [String] = csvGenericHeaders,
    lookup: GenericCSVLookup? = nil,
    defaultExpense: UUID? = CSVFixtures.expenseDefaultID,
    defaultIncome: UUID? = CSVFixtures.incomeDefaultID,
    existing: [TransactionAggregate] = [],
    eventTimeZoneID: String = "Asia/Shanghai"
) throws -> GenericCSVImportResult {
    let data = CSVWriter.data([headers] + bodyRows)
    let options = GenericCSVImportOptions(
        mapping: mapping,
        eventTimeZoneID: eventTimeZoneID,
        defaultExpenseCategoryID: defaultExpense,
        defaultIncomeCategoryID: defaultIncome,
        existingTransactions: existing
    )
    return try GenericCSVImporter.importCSV(data: data, options: options, lookup: lookup ?? csvGenericLookup())
}

private func csvGenericBaseRow() -> [String] {
    ["2026-12-01", "现金", "CNY", "-12.34", "支出", "餐饮", "旅行", "备注", "咖啡店", "EXT-1"]
}

// MARK: - RFC 4180 解析/序列化与公式防护

@Suite("CSV 支持层：RFC 4180、公式防护与错误清单")
struct CSVSupportTests {
    @Test("CSV RFC4180 解析：BOM、中文、引号转义、字段内换行、CRLF/LF/CR、空行与行列位置")
    func rfc4180Parsing() throws {
        let body = "名称,金额,备注\r\n"
            + "\"现金, 主账户\",12.34,\"第一行\r\n第二行\"\n"
            + "\"引号\"\"测试\"\"\",\"\",\"\"\"\"\r"
            + "中文,0,\"=SUM(A1)\"\r\n"
            + "\r\n"
            + "最后,1,尾"
        let data = Data([0xEF, 0xBB, 0xBF]) + Data(body.utf8)
        let document = try CSVParser.parse(data)
        #expect(document.hasUTF8BOM)
        #expect(document.rows.count == 5)
        #expect(document.rows[0].values == ["名称", "金额", "备注"])
        #expect(document.rows[1].values == ["现金, 主账户", "12.34", "第一行\r\n第二行"])
        #expect(document.rows[2].values == ["引号\"测试\"", "", "\""])
        #expect(document.rows[3].values == ["中文", "0", "=SUM(A1)"])
        #expect(document.rows[4].values == ["最后", "1", "尾"])

        // 记录序号含表头；物理行号计入字段内换行与空行。
        #expect(document.rows[1].recordNumber == 2)
        #expect(document.rows[1].lineNumber == 2)
        #expect(document.rows[2].recordNumber == 3)
        #expect(document.rows[2].lineNumber == 4)
        #expect(document.rows[3].lineNumber == 5)
        #expect(document.rows[4].lineNumber == 7)
        #expect(document.headers == ["名称", "金额", "备注"])
        #expect(document.dataRows.count == 4)

        // 无 BOM 的 LF / CR 行结束符。
        let lf = try CSVParser.parse("a,b\n1,2\n")
        #expect(!lf.hasUTF8BOM)
        #expect(lf.rows.map(\.values) == [["a", "b"], ["1", "2"]])
        let cr = try CSVParser.parse("a,b\r1,2\r")
        #expect(cr.rows.map(\.values) == [["a", "b"], ["1", "2"]])
        #expect(cr.rows[1].lineNumber == 2)

        // 单列空值 `""` 是一条记录；真正空行被跳过。
        let single = try CSVParser.parse("\"\"\n\n\"\"\n")
        #expect(single.rows.map(\.values) == [[""], [""]])
        #expect(single.rows[0].lineNumber == 1)
        #expect(single.rows[1].lineNumber == 3)

        // 字符串入口同样识别首字符 BOM。
        let fromString = try CSVParser.parse("\u{FEFF}x,y\n1,2")
        #expect(fromString.hasUTF8BOM)
        #expect(fromString.rows.map(\.values) == [["x", "y"], ["1", "2"]])
    }

    @Test("CSV RFC4180 错误：列数不一致、未闭合引号、非法引号、闭合引号后字符均带行列位置")
    func rfc4180Errors() {
        #expect(throws: CSVError.inconsistentColumnCount(record: 3, line: 3, expected: 2, actual: 3)) {
            try CSVParser.parse("a,b\r\n1,2\r\n3,4,5")
        }
        #expect(throws: CSVError.inconsistentColumnCount(record: 2, line: 2, expected: 3, actual: 2)) {
            try CSVParser.parse("a,b,c\n1,2\n")
        }
        // 字段内换行后，下一条记录的行号体现在错误里：记录 2 占物理行 2-3，记录 3 从第 4 行开始。
        #expect(throws: CSVError.inconsistentColumnCount(record: 3, line: 4, expected: 2, actual: 1)) {
            try CSVParser.parse("a,b\n\"x\ny\",2\n lone")
        }
        let unterminated = CSVError.unterminatedQuotedField(record: 2, field: 2, line: 2)
        #expect(throws: unterminated) {
            try CSVParser.parse("a,b\n1,\"open\n2,3")
        }
        let trailing = CSVError.unexpectedCharacterAfterClosingQuote(record: 2, field: 1, line: 2, character: "y")
        #expect(throws: trailing) {
            try CSVParser.parse("a,b\n\"x\"y,2")
        }
        let strayQuote = CSVError.unexpectedQuoteInUnquotedField(record: 2, field: 1, line: 2)
        #expect(throws: strayQuote) {
            try CSVParser.parse("a,b\nx\"y,2")
        }
        // 严格的闭合引号后空白也不接受。
        #expect(throws: CSVError.unexpectedCharacterAfterClosingQuote(record: 1, field: 1, line: 1, character: " ")) {
            try CSVParser.parse("\"x\" ,y")
        }
    }

    @Test("CSV 编码拒绝：非法 UTF-8 给位置与 GBK 提示，UTF-16/32 BOM 不猜测")
    func invalidEncoding() throws {
        // GBK 编码的“中文”（D6 D0 CE C4）不是合法 UTF-8。
        #expect(throws: CSVError.invalidUTF8(byteOffset: 0)) {
            try CSVParser.parse(Data([0xD6, 0xD0, 0xCE, 0xC4]))
        }
        do {
            _ = try CSVParser.parse(Data([0xD6, 0xD0, 0xCE, 0xC4]))
            Issue.record("GBK 字节应被拒绝")
        } catch let error as CSVError {
            let message = error.errorDescription ?? ""
            #expect(message.contains("UTF-8"))
            #expect(message.contains("GBK"))
        } catch {
            Issue.record("错误类型不符：\(error)")
        }
        // UTF-8 BOM 之后的非法字节：偏移按整个文件计算。
        #expect(throws: CSVError.invalidUTF8(byteOffset: 4)) {
            try CSVParser.parse(Data([0xEF, 0xBB, 0xBF, 0x61, 0xFF]))
        }
        #expect(throws: CSVError.unsupportedEncoding(detected: "UTF-16 LE (FF FE)")) {
            try CSVParser.parse(Data([0xFF, 0xFE, 0x61, 0x00, 0x2C, 0x00]))
        }
        #expect(throws: CSVError.unsupportedEncoding(detected: "UTF-16 BE (FE FF)")) {
            try CSVParser.parse(Data([0xFE, 0xFF, 0x00, 0x61]))
        }
        #expect(throws: CSVError.unsupportedEncoding(detected: "UTF-32 LE (FF FE 00 00)")) {
            try CSVParser.parse(Data([0xFF, 0xFE, 0x00, 0x00, 0x61, 0x00, 0x00, 0x00]))
        }
        // 空输入是合法空文档，不是编码错误。
        let empty = try CSVParser.parse(Data())
        #expect(empty.rows.isEmpty)
        #expect(!empty.hasUTF8BOM)
    }

    @Test("CSV 序列化：UTF-8 BOM、CRLF、规范引号，含特殊字符时往返完全一致")
    func serializationRoundtrip() throws {
        let rows: [[String]] = [
            ["名称", "备注", "空"],
            ["现金, 主", "含\"引号\"和\n换行", ""],
            ["", "", ""],
            [" leading", "trailing ", "CR\r\nLF"],
            ["tab\t", "=SUM(A1)", "中文"]
        ]
        let data = CSVWriter.data(rows)
        #expect(Array(data.prefix(3)) == [0xEF, 0xBB, 0xBF])
        let text = String(decoding: data.dropFirst(3), as: UTF8.self)
        #expect(text.hasSuffix("\r\n"))
        // 不含字段内换行的普通行之间必须用 CRLF 分隔。
        let plain = String(decoding: CSVWriter.data([["a", "b"], ["c", "d"]]).dropFirst(3), as: UTF8.self)
        #expect(plain == "a,b\r\nc,d\r\n")

        let document = try CSVParser.parse(data, options: CSVParser.Options(expectedColumnCount: 3))
        #expect(document.hasUTF8BOM)
        #expect(document.rows.map(\.values) == rows)

        // 单列空字段写成 ""，不会在解析时被当作空行丢掉。
        let single = try CSVParser.parse(CSVWriter.data([["x"], [""], ["y"]]))
        #expect(single.rows.map(\.values) == [["x"], [""], ["y"]])
        #expect(CSVWriter.serializeRow([""]) == "\"\"")

        // 规范引号细节。
        #expect(CSVWriter.serializeRow(["a,b", "say \"hi\"", "line\nbreak"]) == "\"a,b\",\"say \"\"hi\"\"\",\"line\nbreak\"")
        #expect(CSVWriter.serializeRow(["plain", "12.34"]) == "plain,12.34")
        #expect(CSVWriter.serializeRow(["", ""]) == ",")
        #expect(CSVWriter.serialize([["a"], ["b"]], options: CSVWriter.Options(includeUTF8BOM: false)) == "a\r\nb\r\n")
        #expect(CSVWriter.serialize([["a"]], options: CSVWriter.Options(includeUTF8BOM: false, lineEnding: "\n")) == "a\n")
    }

    @Test("CSV 公式注入防护：危险前缀加单引号且可逆，真实前导单引号不被误删")
    func formulaGuard() {
        let dangerous = [
            "=SUM(A1)", "+1+2", "-1", "@cmd", "\tTAB", "\r回车", "\n换行",
            "'=已有引号", "''=双引号", "'''@三引号", "'-x", "''+y", "'\tTAB", "''\r回车"
        ]
        for original in dangerous {
            let escaped = CSVFormulaGuard.escape(original)
            #expect(CSVFormulaGuard.hasDangerousLeadingCharacter(escaped) == false, "转义后不得以危险字符开头：\(original)")
            #expect(escaped.first == "'", "危险文本应加单引号前缀：\(original)")
            #expect(CSVFormulaGuard.needsEscaping(original))
            #expect(CSVFormulaGuard.unescape(escaped) == original, "公式防护必须可逆：\(original)")
        }
        let benign = ["普通文本", "'普通", "''", "'", "", "a=b", "x-y", "1+2", " '=不是开头", "中文，标点"]
        for original in benign {
            #expect(CSVFormulaGuard.escape(original) == original, "普通文本不应加引号：\(original)")
            #expect(CSVFormulaGuard.unescape(original) == original, "普通文本不应被改：\(original)")
        }
        // 未转义的危险文本本身不会被 unescape 删字符；只有自家导出的格式才调用 unescape。
        #expect(CSVFormulaGuard.unescape("=SUM(A1)") == "=SUM(A1)")
        #expect(CSVFormulaGuard.unescape("'普通") == "'普通")
        #expect(CSVFormulaGuard.hasDangerousLeadingCharacter("=x"))
        #expect(CSVFormulaGuard.hasDangerousLeadingCharacter("'=x") == false)
    }

    @Test("CSV 错误清单：含行号/字段/原因/原始行，导出 BOM+CRLF，原始行可再解析")
    func issueReport() throws {
        let rawRow = ["2026-12-01", "=现金", "CNY", "abc", "=cmd, \"x\""]
        let issue = CSVImportIssue(
            rowNumber: 3,
            lineNumber: 4,
            column: "amount",
            columnIndex: 5,
            severity: .error,
            code: "invalid_amount",
            message: "金额格式不正确",
            rawRow: rawRow
        )
        #expect(issue.rawRowCSV == CSVWriter.serializeRow(rawRow))

        let headers = ["日期", "账户", "币种", "金额", "备注"]
        let report = CSVImportIssueReport(issues: [issue], originalHeaders: headers)
        let data = report.csvData()
        #expect(Array(data.prefix(3)) == [0xEF, 0xBB, 0xBF])
        let parsed = try CSVParser.parse(data)
        #expect(parsed.rows.count == 2)
        #expect(parsed.rows[0].values == CSVImportIssueReport.reportColumns)
        let row = parsed.rows[1].values
        #expect(row[0] == "3")
        #expect(row[1] == "4")
        #expect(row[2] == "5")
        #expect(row[3] == "amount")
        #expect(row[4] == "error")
        #expect(row[5] == "invalid_amount")
        #expect(row[6] == "金额格式不正确")

        // raw_row_csv 在错误清单中同样被公式防护；逆转义后应还原为原始行并可按原表头解析。
        let exportedRawRow = row[7]
        #expect(CSVFormulaGuard.hasDangerousLeadingCharacter(exportedRawRow) == false)
        let rawCSV = CSVFormulaGuard.unescape(exportedRawRow)
        #expect(rawCSV == issue.rawRowCSV)
        let reparsed = try CSVParser.parse(rawCSV, options: CSVParser.Options(expectedColumnCount: 5))
        #expect(reparsed.rows.first?.values == rawRow)

        // 原始行以危险字符开头时，raw_row_csv 单元格也被前置单引号保护。
        let dangerousIssue = CSVImportIssue(rowNumber: 2, lineNumber: 2, column: nil, columnIndex: nil, severity: .error, code: "x", message: "y", rawRow: ["=cmd", "x"])
        let dangerousReport = CSVImportIssueReport(issues: [dangerousIssue])
        let dangerousRows = try CSVParser.parse(dangerousReport.csvData())
        #expect(CSVFormulaGuard.hasDangerousLeadingCharacter(dangerousRows.rows[1].values[7]) == false)

        // 仅失败/冲突行被重新导出为可修正的 CSV（原表头 + 原始行，去重）。
        let conflict = CSVImportIssue(rowNumber: 5, lineNumber: 5, column: nil, columnIndex: nil, severity: .conflict, code: "c", message: "m", rawRow: ["2026-12-02", "现金", "CNY", "1.00", ""])
        let multi = CSVImportIssueReport(issues: [issue, issue, conflict], originalHeaders: headers)
        let rejectedData = try #require(multi.rejectedRowsCSV())
        let rejected = try CSVParser.parse(rejectedData)
        #expect(rejected.rows.count == 3)
        #expect(rejected.rows[0].values == headers)
        #expect(rejected.rows[1].values == rawRow)
        #expect(rejected.rows[2].values == conflict.rawRow)
        #expect(multi.exportRows.count == 4)
        #expect(CSVImportIssueReport(issues: []).rejectedRowsCSV() == nil)
    }
}

// MARK: - Ledger 自家 CSV 导出

@Suite("CSV Ledger 自家格式：列常量、导出摘要与无损往返")
struct LedgerCSVExportImportTests {
    @Test("CSV Ledger 空导出：稳定 31 列、UTF-8 BOM、CRLF，可被识别并导入为空结果")
    func emptyExport() throws {
        #expect(LedgerCSVSchema.formatIdentifier == "ledger-csv")
        #expect(LedgerCSVSchema.payloadFormatIdentifier == "ledger-transaction")
        #expect(LedgerCSVSchema.currentSchemaVersion == 1)
        #expect(LedgerCSVSchema.currentPayloadVersion == 1)
        #expect(LedgerCSVSchema.columns.count == 31)
        #expect(LedgerCSVSchema.header == LedgerCSVSchema.columns)
        #expect(LedgerCSVSchema.columns.first == "format")
        #expect(LedgerCSVSchema.columns.last == "payload_json")
        for required in ["transaction_id", "occurred_at", "kind", "account_id", "account_name", "currency_code", "amount_minor", "amount", "target_account_id", "target_account_name", "target_currency_code", "target_amount_minor", "target_amount", "allocations_json", "tags_json", "merchant", "note", "original_transaction_id", "occurrence_key", "import_external_id", "source", "payload_json"] {
            #expect(LedgerCSVSchema.columns.contains(required), "缺少列 \(required)")
        }

        let data = try LedgerCSVExporter.export(transactions: [])
        #expect(Array(data.prefix(3)) == [0xEF, 0xBB, 0xBF])
        let text = String(decoding: data.dropFirst(3), as: UTF8.self)
        #expect(text == LedgerCSVSchema.columns.joined(separator: ",") + "\r\n")

        let document = try CSVParser.parse(data)
        #expect(document.hasUTF8BOM)
        #expect(document.rows.count == 1)
        #expect(document.rows[0].values == LedgerCSVSchema.columns)

        #expect(try LedgerCSVImporter.detectFormat(data: data) == .ledgerCSV(schemaVersion: 1))
        let result = try LedgerCSVImporter.importCSV(data: data)
        #expect(result.schemaVersion == 1)
        #expect(result.headers == LedgerCSVSchema.columns)
        #expect(result.totalRows == 0)
        #expect(result.rows.isEmpty)
        #expect(result.transactions.isEmpty)
        #expect(result.errors.isEmpty)
        #expect(result.issues.isEmpty)
        #expect(result.identities.isEmpty)
        #expect(result.counts().totalRows == 0)

        // 字符串入口同样以 BOM 字符开头。
        let string = try LedgerCSVExporter.exportString(transactions: [])
        #expect(string.hasPrefix("\u{FEFF}"))
        #expect(string == CSVWriter.serialize([LedgerCSVSchema.columns]))
    }

    @Test("CSV Ledger 导出→导入：支出/收入/转账/退款/分账/结算/调整与全部元数据无损往返")
    func ledgerRoundtripLossless() throws {
        let transactions = CSVFixtures.allTransactions()
        let active = CSVFixtures.activeTransactions()
        let lookup = CSVFixtures.lookup()

        let data = try LedgerCSVExporter.export(transactions: transactions, lookup: lookup)
        let rows = try csvRowsByHeader(data)
        // 逻辑一笔交易一行；墓碑交易被跳过。
        #expect(rows.count == active.count)
        #expect(rows.count == 7)
        #expect(!rows.contains { $0["transaction_id"] == CSVFixtures.deletedTxID.uuidString })

        let detection = try LedgerCSVImporter.detectFormat(data: data)
        #expect(detection == .ledgerCSV(schemaVersion: 1))

        let result = try LedgerCSVImporter.importCSV(
            data: data,
            options: LedgerCSVImportOptions(lookup: lookup)
        )
        #expect(result.totalRows == active.count)
        #expect(result.rows.map(\.status) == Array(repeating: .valid, count: active.count))
        #expect(result.errors.isEmpty)
        #expect(result.conflicts.isEmpty)
        #expect(result.transactions == active, "payload_json 往返后聚合必须逐字段相等（含日期、元数据、postings/allocations/详情）")
        #expect(result.rows.map(\.rowNumber) == [2, 3, 4, 5, 6, 7, 8])
        #expect(result.identities.count == active.count)
        #expect(result.identities.map(\.logicalID) == active.map(\.logicalID))
        #expect(result.counts().valid == active.count)
        #expect(result.counts().duplicates == 0)
        #expect(result.issues.isEmpty)

        // 每行 payload_json 都是可解码封套，且 transaction == 原始聚合。
        let envelope = try LedgerCSVPayloadCodec.decodePayload(try #require(rows[0]["payload_json"]))
        #expect(envelope.format == "ledger-transaction")
        #expect(envelope.payloadVersion == 1)
        #expect(envelope.transaction == active[0])
        #expect(envelope.transaction.note == "=SUM(A1), \"中文引号\"\n第二行 +末尾, ok")
        #expect(envelope.transaction.idempotencyKey == "idem-expense-1")
        #expect(envelope.transaction.templateID == CSVFixtures.templateID)
        #expect(envelope.transaction.allocations == active[0].allocations)
    }

    @Test("CSV Ledger 导出摘要列：金额/币种/目标端/分类/标签/商家/关联 ID 与 payload 一致")
    func exportSummaryColumns() throws {
        let active = CSVFixtures.activeTransactions()
        let lookup = CSVFixtures.lookup()
        let rows = try csvRowsByHeader(try LedgerCSVExporter.export(transactions: active, lookup: lookup))
        let byID = Dictionary(uniqueKeysWithValues: rows.compactMap { row in row["transaction_id"].map { ($0, row) } })

        // 支出：拆分 10.00 + 2.34 = 账户 12.34；分类/标签名称快照；备注公式转义。
        let expense = try #require(byID[CSVFixtures.expenseTxID.uuidString])
        #expect(expense["format"] == "ledger-csv")
        #expect(expense["schema_version"] == "1")
        #expect(expense["kind"] == "expense")
        #expect(expense["account_id"] == CSVFixtures.cashID.uuidString)
        #expect(expense["account_name"] == "现金")
        #expect(expense["currency_code"] == "CNY")
        #expect(expense["amount_minor"] == "1234")
        #expect(expense["amount"] == "12.34")
        #expect(expense["target_account_id"] == "")
        #expect(expense["target_account_name"] == "")
        #expect(expense["target_currency_code"] == "")
        #expect(expense["target_amount_minor"] == "")
        #expect(expense["target_amount"] == "")
        #expect(expense["category_ids"] == "\(CSVFixtures.foodID.uuidString);\(CSVFixtures.snackID.uuidString)")
        #expect(expense["category_names"] == "餐饮 | 零食")
        #expect(expense["tag_names"] == "旅行 | 报销")
        #expect(expense["merchant_id"] == CSVFixtures.merchantID.uuidString)
        #expect(expense["merchant"] == "咖啡店")
        #expect(expense["original_transaction_id"] == "")
        #expect(expense["occurrence_key"] == "")
        #expect(expense["import_batch_id"] == "")
        #expect(expense["import_external_id"] == "")
        #expect(expense["source"] == "manual")
        #expect(expense["payload_version"] == "1")
        #expect(expense["event_time_zone_id"] == "Asia/Shanghai")
        #expect(expense["occurred_at"] == "2026-12-01T08:30:00.123+08:00")
        // 备注以 "=" 开头：导出单元格以单引号开头；逆转义还原原文。
        let noteCell = try #require(expense["note"])
        #expect(noteCell.hasPrefix("'="))
        #expect(CSVFormulaGuard.hasDangerousLeadingCharacter(noteCell) == false)
        #expect(CSVFormulaGuard.unescape(noteCell) == active[0].note)
        // JSON 结构列保持原始数组。
        #expect(try LedgerCSVPayloadCodec.decode([Allocation].self, from: try #require(expense["allocations_json"])) == active[0].allocations)
        #expect(try LedgerCSVPayloadCodec.decode([UUID].self, from: try #require(expense["tags_json"])) == [CSVFixtures.tagTravelID, CSVFixtures.tagReimburseID])

        // 收入：银行账户 +5000.00；周期来源/occurrence/external ID 摘要。
        let income = try #require(byID[CSVFixtures.incomeTxID.uuidString])
        #expect(income["kind"] == "income")
        #expect(income["account_id"] == CSVFixtures.bankID.uuidString)
        #expect(income["account_name"] == "招商银行")
        #expect(income["amount_minor"] == "500000")
        #expect(income["amount"] == "5000.00")
        #expect(income["occurrence_key"] == "rule|1764896400000")
        #expect(income["import_external_id"] == "EXT-SALARY-202612")
        #expect(income["source"] == "recurring")
        #expect(income["category_ids"] == CSVFixtures.salaryID.uuidString)
        #expect(income["category_names"] == "工资")
        #expect(income["tag_names"] == "旅行")
        #expect(income["merchant_id"] == "")
        #expect(income["merchant"] == "")

        // 转账：源 500.00 CNY → 目标 70.00 USD；手续费与两端在 payload/allocations 中。
        let transfer = try #require(byID[CSVFixtures.transferTxID.uuidString])
        #expect(transfer["kind"] == "transfer")
        #expect(transfer["account_id"] == CSVFixtures.bankID.uuidString)
        #expect(transfer["currency_code"] == "CNY")
        #expect(transfer["amount_minor"] == "50000")
        #expect(transfer["amount"] == "500.00")
        #expect(transfer["target_account_id"] == CSVFixtures.usdAccountID.uuidString)
        #expect(transfer["target_account_name"] == "美元信用卡")
        #expect(transfer["target_currency_code"] == "USD")
        #expect(transfer["target_amount_minor"] == "7000")
        #expect(transfer["target_amount"] == "70.00")
        #expect(transfer["import_batch_id"] == CSVFixtures.batchID.uuidString)
        #expect(transfer["source"] == "template")
        #expect(transfer["category_names"] == "交通")
        let transferJSON = try LedgerCSVPayloadCodec.decodePayload(try #require(transfer["payload_json"]))
        #expect(transferJSON.transaction.transferDetails?.fee?.amountMinor == 500)
        #expect(transferJSON.transaction.postings.count == 3)

        // 退款：关联原交易 ID，金额为退款绝对值 5.00；allocations_json 保留负数冲回。
        let refund = try #require(byID[CSVFixtures.refundTxID.uuidString])
        #expect(refund["kind"] == "refund")
        #expect(refund["account_id"] == CSVFixtures.cashID.uuidString)
        #expect(refund["amount_minor"] == "500")
        #expect(refund["amount"] == "5.00")
        #expect(refund["original_transaction_id"] == CSVFixtures.expenseTxID.uuidString)
        let refundAllocations = try LedgerCSVPayloadCodec.decode([Allocation].self, from: try #require(refund["allocations_json"]))
        #expect(refundAllocations.count == 1)
        #expect(refundAllocations[0].signedAmountMinor == -500)
        #expect(refundAllocations[0].originalAllocationID == CSVFixtures.allocationFoodID)
        let refundEnvelope = try LedgerCSVPayloadCodec.decodePayload(try #require(refund["payload_json"]))
        #expect(refundEnvelope.transaction.refundDetails?.originalTransactionID == CSVFixtures.expenseTxID)
        #expect(refundEnvelope.transaction.originalTransactionID == CSVFixtures.expenseTxID)

        // 分账：我先付，业务金额 = totalMinor 300.00；主账户 = 付款账户；payload 保留参与人。
        let shared = try #require(byID[CSVFixtures.sharedTxID.uuidString])
        #expect(shared["kind"] == "sharedExpense")
        #expect(shared["account_id"] == CSVFixtures.cashID.uuidString)
        #expect(shared["amount_minor"] == "30000")
        #expect(shared["amount"] == "300.00")
        #expect(shared["merchant"] == "咖啡店")
        let sharedEnvelope = try LedgerCSVPayloadCodec.decodePayload(try #require(shared["payload_json"]))
        #expect(sharedEnvelope.transaction.sharedExpenseDetails?.participants.first?.allocatedMinor == 20000)
        #expect(sharedEnvelope.transaction.sharedExpenseDetails?.ownMinor == 10000)
        #expect(sharedEnvelope.transaction.postings.contains { $0.accountID == CSVFixtures.receivableID && $0.signedAmountMinor == 20000 })

        // 分账结算：主账户 = 现金收款账户，原交易 ID 来自 settlementDetails；无 allocation。
        let settlement = try #require(byID[CSVFixtures.settlementTxID.uuidString])
        #expect(settlement["kind"] == "sharedSettlement")
        #expect(settlement["account_id"] == CSVFixtures.bankID.uuidString)
        #expect(settlement["amount_minor"] == "20000")
        #expect(settlement["amount"] == "200.00")
        #expect(settlement["original_transaction_id"] == CSVFixtures.sharedTxID.uuidString)
        #expect(settlement["allocations_json"] == "[]")
        #expect(settlement["category_names"] == "")
        #expect(settlement["merchant"] == "小明")

        // 余额调整：金额 = 差额绝对值 50.00；adjustmentDetails 保留。
        let adjustment = try #require(byID[CSVFixtures.adjustmentTxID.uuidString])
        #expect(adjustment["kind"] == "adjustment")
        #expect(adjustment["account_id"] == CSVFixtures.cashID.uuidString)
        #expect(adjustment["amount_minor"] == "5000")
        #expect(adjustment["amount"] == "50.00")
        #expect(adjustment["source"] == "shortcut")
        let adjustmentEnvelope = try LedgerCSVPayloadCodec.decodePayload(try #require(adjustment["payload_json"]))
        #expect(adjustmentEnvelope.transaction.adjustmentDetails?.differenceMinor == -5000)
    }

    @Test("CSV Ledger 时间精度：occurred_at 毫秒列与 payload 精确时间解耦，亚毫秒 Date 仍无损往返")
    func subMillisecondDateRoundtrip() throws {
        var transaction = CSVFixtures.expense()
        let exact = CSVFixtures.date("2026-12-01T08:30:00.123+08:00").addingTimeInterval(0.000456)
        let createdAt = CSVFixtures.date("2026-12-01T08:31:00.456+08:00").addingTimeInterval(0.000321)
        transaction.occurredAt = exact
        transaction.createdAt = createdAt
        transaction.updatedAt = createdAt
        let lookup = CSVFixtures.lookup()
        let data = try LedgerCSVExporter.export(transactions: [transaction], lookup: lookup)
        let rows = try csvRowsByHeader(data)
        // 人读列按毫秒截断（.123）；payload 保留亚毫秒精度。
        #expect(rows[0]["occurred_at"] == "2026-12-01T08:30:00.123+08:00")
        let result = try LedgerCSVImporter.importCSV(data: data, options: LedgerCSVImportOptions(lookup: lookup))
        #expect(result.rows[0].status == .valid)
        #expect(result.rows[0].issues.isEmpty)
        #expect(result.transactions == [transaction])
        #expect(result.transactions.first?.occurredAt == exact)
        #expect(result.transactions.first?.createdAt == createdAt)
        #expect(result.transactions.first?.occurredAt.timeIntervalSince1970 != CSVFixtures.date("2026-12-01T08:30:00.123+08:00").timeIntervalSince1970)
    }

    @Test("CSV T22：中文/逗号/引号/换行/公式前缀文本经导出转义后安全且可精确还原；已存在 ID 不重复")
    func t22FormulaInjectionAndRoundtrip() throws {
        let maliciousNote = "=SUM(A1), \"中文引号\"\n第二行 @cmd +plus -minus\tTAB"
        var original = CSVFixtures.expense()
        original.note = maliciousNote
        original.occurrenceKey = "=occ|1"
        original.importExternalID = "@ext,1"
        let lookup = LedgerCSVLookup(
            accountName: { id in
                switch id {
                case CSVFixtures.cashID: return "=现金, \"主\"账户"
                case CSVFixtures.usdAccountID: return "@美元账户"
                default: return nil
                }
            },
            categoryName: { id in
                switch id {
                case CSVFixtures.foodID: return "餐饮, =1"
                case CSVFixtures.snackID: return "-零食"
                default: return nil
                }
            },
            tagName: { id in
                switch id {
                case CSVFixtures.tagTravelID: return "+旅行"
                case CSVFixtures.tagReimburseID: return "@报销"
                default: return nil
                }
            },
            counterpartyName: { id in
                id == CSVFixtures.merchantID ? "=咖啡店\"@1\"" : nil
            }
        )

        let data = try LedgerCSVExporter.export(transactions: [original], lookup: lookup)
        let text = String(decoding: data, as: UTF8.self)
        let document = try CSVParser.parse(data)
        #expect(document.rows.count == 2)
        let headers = document.rows[0].values
        let row = Dictionary(uniqueKeysWithValues: zip(headers, document.rows[1].values))

        // 文本列全部以单引号保护，不再以危险字符开头；原文在逆转义后可恢复。
        let guardedColumns: [(String, String)] = [
            ("note", maliciousNote),
            ("account_name", "=现金, \"主\"账户"),
            ("category_names", "餐饮, =1 | -零食"),
            ("tag_names", "+旅行 | @报销"),
            ("merchant", "=咖啡店\"@1\""),
            ("occurrence_key", "=occ|1"),
            ("import_external_id", "@ext,1")
        ]
        for (column, raw) in guardedColumns {
            let cell = try #require(row[column])
            if CSVFormulaGuard.needsEscaping(raw) {
                #expect(cell.hasPrefix("'"), "\(column) 应被公式防护：\(cell)")
            }
            #expect(CSVFormulaGuard.hasDangerousLeadingCharacter(cell) == false, "\(column) 不得以危险字符开头")
            #expect(CSVFormulaGuard.unescape(cell) == raw, "\(column) 逆转义应还原原文")
            #expect(CSVFormulaGuard.escape(raw) == cell, "\(column) 导出单元格应等于 guard(raw)")
        }
        // 数值列不加单引号；payload_json 保留原始文本（不做公式转义）。
        #expect(row["amount_minor"] == "1234")
        #expect(row["amount"] == "12.34")
        #expect(row["payload_json"]?.hasPrefix("{") == true)
        let envelope = try LedgerCSVPayloadCodec.decodePayload(try #require(row["payload_json"]))
        #expect(envelope.transaction.note == maliciousNote)
        #expect(envelope.transaction.importExternalID == "@ext,1")
        #expect(envelope.transaction.occurrenceKey == "=occ|1")
        // 原始 CSV 文本中危险内容前面有单引号保护（不出现未转义的公式起始）。
        #expect(text.contains("'=SUM(A1)"))
        #expect(!text.contains("\n=SUM(A1)"))
        #expect(!text.contains(",=SUM(A1)"))

        // 导入：使用同一 lookup 校验名称快照；所有字段精确恢复。
        let imported = try LedgerCSVImporter.importCSV(
            data: data,
            options: LedgerCSVImportOptions(lookup: lookup)
        )
        #expect(imported.transactions == [original], "公式转义后的文本必须精确还原")
        #expect(imported.rows[0].status == .valid)
        #expect(imported.errors.isEmpty)
        #expect(imported.transactions.first?.note == maliciousNote)
        #expect(imported.transactions.first?.occurrenceKey == "=occ|1")
        #expect(imported.transactions.first?.importExternalID == "@ext,1")

        // 已存在相同 ID → 默认跳过，不重复导入。
        let again = try LedgerCSVImporter.importCSV(
            data: data,
            options: LedgerCSVImportOptions(lookup: lookup, existingTransactions: [original])
        )
        #expect(again.rows[0].status == .duplicate)
        #expect(again.transactions.isEmpty)
        #expect(again.counts().duplicates == 1)
        #expect(again.counts().skipped == 1)
        #expect(again.counts().valid == 0)
        #expect(again.errors.isEmpty)
        #expect(again.conflicts.isEmpty)
    }
}

// MARK: - Ledger 导入校验 / 去重

@Suite("CSV Ledger 导入：payload 完整性、摘要一致性与去重")
struct LedgerCSVImportTests {
    @Test("CSV Ledger 导入：简化字段被篡改（金额/币种/账户/时间/类型/文本/关系/JSON）时整行报错，payload 不被覆盖")
    func tamperedSummaryRejected() throws {
        let expense = CSVFixtures.expense()
        let transfer = CSVFixtures.transfer()
        let refund = CSVFixtures.refund()
        let lookup = CSVFixtures.lookup()

        let cases: [(column: String, transactions: [TransactionAggregate], replacement: String)] = [
            ("amount", [expense], "99.99"),
            ("amount_minor", [expense], "1"),
            ("currency_code", [expense], "USD"),
            ("kind", [transfer], "expense"),
            ("transaction_id", [expense], UUID().uuidString),
            ("occurred_at", [expense], "2026-12-02T08:30:00.123+08:00"),
            ("account_id", [expense], CSVFixtures.bankID.uuidString),
            ("target_account_id", [transfer], CSVFixtures.cashID.uuidString),
            ("target_currency_code", [transfer], "CNY"),
            ("target_amount_minor", [transfer], "1"),
            ("target_amount", [transfer], "0.01"),
            ("original_transaction_id", [refund], ""),
            ("account_name", [expense], "假账户"),
            ("category_names", [expense], "假分类"),
            ("merchant", [expense], "假商家"),
            ("note", [expense], "被篡改的备注"),
            ("allocations_json", [expense], "[]"),
            ("tags_json", [expense], "[]"),
            ("occurrence_key", [expense], "tampered"),
            ("import_external_id", [expense], "tampered"),
            ("source", [transfer], "manual"),
            ("event_time_zone_id", [expense], "UTC"),
            ("payload_version", [expense], "2")
        ]

        for item in cases {
            let result = try csvTamperedImport(
                transactions: item.transactions,
                lookup: lookup,
                column: item.column,
                value: item.replacement
            )
            #expect(result.rows.count == 1, "\(item.column)")
            #expect(result.rows[0].status == .error, "篡改 \(item.column) 应报错")
            #expect(result.rows[0].transaction == nil, "篡改 \(item.column) 不得输出交易")
            #expect(result.transactions.isEmpty, "篡改 \(item.column) 不得导入")
            #expect(
                result.rows[0].issues.contains { $0.column == item.column && $0.severity == .error },
                "篡改 \(item.column) 应在错误清单中定位到该列；实际：\(result.rows[0].issues.map { "\($0.column ?? "-")/\($0.code)" })"
            )
            #expect(result.rows[0].issues.allSatisfy { $0.rowNumber == 2 && $0.lineNumber == 2 }, "错误清单须含行号")
            #expect(result.rows[0].rawRow.count == LedgerCSVSchema.columns.count, "错误清单须保留原始行")
        }

        // 未篡改的原始导出仍可通过（对照组）。
        let control = try LedgerCSVImporter.importCSV(
            data: LedgerCSVExporter.export(transactions: [expense, transfer, refund], lookup: lookup),
            options: LedgerCSVImportOptions(lookup: lookup)
        )
        #expect(control.rows.map(\.status) == [.valid, .valid, .valid])
        #expect(control.transactions.count == 3)
    }

    @Test("CSV Ledger 损坏 payload：缺失/截断 JSON/错误封套/前向版本/结构缺失均报错，绝不降级为支出")
    func corruptedPayloadRejected() throws {
        let expense = CSVFixtures.expense()
        let lookup = CSVFixtures.lookup()
        let exported = try csvExportRows([expense], lookup: lookup)
        let headers = exported[0]
        let payloadIndex = try #require(headers.firstIndex(of: "payload_json"))
        let payloadColumn = "payload_json"

        func importWithPayload(_ payload: String) throws -> LedgerCSVImportResult {
            var rows = exported
            rows[1][payloadIndex] = payload
            return try LedgerCSVImporter.importCSV(data: CSVWriter.data(rows), options: LedgerCSVImportOptions(lookup: lookup))
        }

        // 1) 空 payload：即使简化列全部齐全也只报错，不按简化列当支出导入。
        let empty = try importWithPayload("")
        #expect(empty.rows[0].status == .error)
        #expect(empty.rows[0].issues.contains { $0.column == payloadColumn && $0.code == "missing_payload_json" })
        #expect(empty.transactions.isEmpty)
        #expect(empty.rows[0].transaction == nil)

        // 2) 截断/非法 JSON。
        for broken in ["{\"format\":\"ledger-transaction\",\"payloadVersion\":1,\"transaction\":", "not json at all", "[]", "{}"] {
            let result = try importWithPayload(broken)
            #expect(result.rows[0].status == .error, "损坏 payload 应报错：\(broken)")
            #expect(result.rows[0].issues.contains { $0.column == payloadColumn && $0.code == "invalid_payload_json" }, "损坏 JSON 应定位 payload_json：\(broken)")
            #expect(result.transactions.isEmpty)
        }

        // 3) 合法 JSON、错误封套 format。
        var wrongFormat = LedgerCSVPayloadEnvelope(transaction: expense)
        wrongFormat.format = "other-format"
        let wrongFormatResult = try importWithPayload(try LedgerCSVPayloadCodec.encodePayload(wrongFormat))
        #expect(wrongFormatResult.rows[0].status == .error)
        #expect(wrongFormatResult.rows[0].issues.contains { $0.code == "unsupported_payload_format" })
        #expect(wrongFormatResult.transactions.isEmpty)

        // 4) 前向 payload 版本：拒绝而不是忽略字段降级。
        var newerPayload = LedgerCSVPayloadEnvelope(transaction: expense)
        newerPayload.payloadVersion = 2
        let newerResult = try importWithPayload(try LedgerCSVPayloadCodec.encodePayload(newerPayload))
        #expect(newerResult.rows[0].status == .error)
        #expect(newerResult.rows[0].issues.contains { $0.code == "unsupported_payload_version" })
        #expect(newerResult.transactions.isEmpty)

        // 5) 转账 payload 缺少 transferDetails：不能降级为普通支出。
        var brokenTransfer = CSVFixtures.transfer()
        brokenTransfer.transferDetails = nil
        let transferData = try LedgerCSVExporter.export(transactions: [CSVFixtures.transfer()], lookup: lookup)
        var transferRows = try CSVParser.parse(transferData).rows.map(\.values)
        let transferPayloadIndex = try #require(transferRows[0].firstIndex(of: "payload_json"))
        transferRows[1][transferPayloadIndex] = try LedgerCSVPayloadCodec.encodePayload(LedgerCSVPayloadEnvelope(transaction: brokenTransfer))
        let transferResult = try LedgerCSVImporter.importCSV(data: CSVWriter.data(transferRows), options: LedgerCSVImportOptions(lookup: lookup))
        #expect(transferResult.rows[0].status == .error)
        #expect(transferResult.rows[0].issues.contains { $0.column == payloadColumn && $0.code == "invalid_payload_structure" })
        #expect(transferResult.transactions.isEmpty, "缺少 transferDetails 的转账不得被当成支出导入")

        // 6) 退款 payload 缺少 refundDetails。
        var brokenRefund = CSVFixtures.refund()
        brokenRefund.refundDetails = nil
        let refundData = try LedgerCSVExporter.export(transactions: [CSVFixtures.refund()], lookup: lookup)
        var refundRows = try CSVParser.parse(refundData).rows.map(\.values)
        let refundPayloadIndex = try #require(refundRows[0].firstIndex(of: "payload_json"))
        refundRows[1][refundPayloadIndex] = try LedgerCSVPayloadCodec.encodePayload(LedgerCSVPayloadEnvelope(transaction: brokenRefund))
        let refundResult = try LedgerCSVImporter.importCSV(data: CSVWriter.data(refundRows), options: LedgerCSVImportOptions(lookup: lookup))
        #expect(refundResult.rows[0].status == .error)
        #expect(refundResult.rows[0].issues.contains { $0.column == payloadColumn && $0.code == "invalid_payload_structure" })
        #expect(refundResult.transactions.isEmpty)

        // 7) 空 postings 的 payload。
        var noPostings = expense
        noPostings.postings = []
        let noPostingsResult = try importWithPayload(try LedgerCSVPayloadCodec.encodePayload(LedgerCSVPayloadEnvelope(transaction: noPostings)))
        #expect(noPostingsResult.rows[0].status == .error)
        #expect(noPostingsResult.rows[0].issues.contains { $0.code == "invalid_payload_structure" })
        #expect(noPostingsResult.transactions.isEmpty)

        // 8) payload 中不受支持的币种。
        var badCurrency = expense
        badCurrency.postings = [Posting(accountID: CSVFixtures.cashID, currencyCode: "XYZ", signedAmountMinor: -1234, role: .account)]
        let badCurrencyResult = try importWithPayload(try LedgerCSVPayloadCodec.encodePayload(LedgerCSVPayloadEnvelope(transaction: badCurrency)))
        #expect(badCurrencyResult.rows[0].status == .error)
        #expect(badCurrencyResult.rows[0].issues.contains { $0.code == "invalid_payload_currency" })
        #expect(badCurrencyResult.transactions.isEmpty)

        // 9) 非法 transaction_id 列。
        var badIDRows = exported
        let txIndex = try #require(headers.firstIndex(of: "transaction_id"))
        badIDRows[1][txIndex] = "not-a-uuid"
        let badIDResult = try LedgerCSVImporter.importCSV(data: CSVWriter.data(badIDRows), options: LedgerCSVImportOptions(lookup: lookup))
        #expect(badIDResult.rows[0].status == .error)
        #expect(badIDResult.rows[0].issues.contains { $0.column == "transaction_id" && $0.code == "invalid_transaction_id" })
        #expect(badIDResult.transactions.isEmpty)
    }

    @Test("CSV Ledger 文件级校验：空文件、非 Ledger、缺列、未知前向 schema、非 Ledger 行与列数不一致")
    func fileLevelValidation() throws {
        let lookup = CSVFixtures.lookup()
        let expense = CSVFixtures.expense()

        // 空文件。
        #expect(throws: LedgerCSVImportError.emptyFile) {
            try LedgerCSVImporter.importCSV(data: Data())
        }
        #expect(try LedgerCSVImporter.detectFormat(data: Data()) == .empty)

        // 通用 CSV 不会被误认成 Ledger。
        let generic = CSVWriter.data([["日期", "账户", "金额"], ["2026-12-01", "现金", "12.34"]])
        #expect(try LedgerCSVImporter.detectFormat(data: generic) == .genericCSV)
        #expect(throws: LedgerCSVImportError.notLedgerCSV(foundFormat: nil)) {
            try LedgerCSVImporter.importCSV(data: generic)
        }

        // 缺必需列（表头缺 payload_json，但行内 format 声明 ledger-csv）。
        let exported = try csvExportRows([expense], lookup: lookup)
        let headers = exported[0]
        let payloadIndex = try #require(headers.firstIndex(of: "payload_json"))
        let missingRows = exported.map { row -> [String] in
            var values = row
            values.remove(at: payloadIndex)
            return values
        }
        #expect(throws: LedgerCSVImportError.missingRequiredColumns(["payload_json"])) {
            try LedgerCSVImporter.importCSV(data: CSVWriter.data(missingRows))
        }
        #expect(try LedgerCSVImporter.detectFormat(data: CSVWriter.data(missingRows)) == .ledgerCSV(schemaVersion: 1))
        // 带 Ledger 表头特征（schema_version + transaction_id）的文件即使缺列也识别为 Ledger，
        // 报缺失列而不是静默转为通用映射。
        // 缺少 format 列：删除第 0 列。
        let missingFormatRows = exported.map { row -> [String] in
            var values = row
            values.removeFirst()
            return values
        }
        #expect(try LedgerCSVImporter.detectFormat(data: CSVWriter.data(missingFormatRows)) == .ledgerCSV(schemaVersion: 1))
        #expect(throws: LedgerCSVImportError.missingRequiredColumns(["format"])) {
            try LedgerCSVImporter.importCSV(data: CSVWriter.data(missingFormatRows))
        }
        // 有 format 列但值为其他格式且不具备 Ledger 表头特征 → 不是 Ledger。
        let foreign = CSVWriter.data([["format", "a", "b"], ["generic", "1", "2"]])
        #expect(try LedgerCSVImporter.detectFormat(data: foreign) == .genericCSV)
        #expect(throws: LedgerCSVImportError.notLedgerCSV(foundFormat: "generic")) {
            try LedgerCSVImporter.importCSV(data: foreign)
        }

        // 重复表头（在完整 Ledger 表头上再加一列同名表头）。
        var duplicateHeaderRows = exported
        var duplicateHeaders = headers
        duplicateHeaders.append("note")
        duplicateHeaderRows[0] = duplicateHeaders
        for index in 1..<duplicateHeaderRows.count {
            duplicateHeaderRows[index].append("x")
        }
        #expect(throws: LedgerCSVImportError.duplicateHeaderColumns(["note"])) {
            try LedgerCSVImporter.importCSV(data: CSVWriter.data(duplicateHeaderRows))
        }

        // 未知前向 schema_version：识别但整文件拒绝。
        let versionIndex = try #require(headers.firstIndex(of: "schema_version"))
        var futureRows = exported
        for index in 1..<futureRows.count { futureRows[index][versionIndex] = "2" }
        let futureData = CSVWriter.data(futureRows)
        #expect(try LedgerCSVImporter.detectFormat(data: futureData) == .ledgerCSV(schemaVersion: 2))
        #expect(throws: LedgerCSVImportError.unsupportedSchemaVersion(found: 2, supported: 1)) {
            try LedgerCSVImporter.importCSV(data: futureData)
        }

        // 行级 format 错误：该行报错，其他合法行仍导入。
        let formatIndex = try #require(headers.firstIndex(of: "format"))
        let second = CSVFixtures.income()
        let exportedTwo = try csvExportRows([expense, second], lookup: lookup)
        var mixedRows = exportedTwo
        mixedRows[2][formatIndex] = "other"
        let mixed = try LedgerCSVImporter.importCSV(data: CSVWriter.data(mixedRows), options: LedgerCSVImportOptions(lookup: lookup))
        #expect(mixed.rows.map(\.status) == [.valid, .error])
        #expect(mixed.rows[1].issues.contains { $0.column == "format" && $0.code == "format_mismatch" })
        #expect(mixed.transactions == [expense])

        // 列数不一致：逐行报错并保留原始行，其他行照常导入。
        var raggedRows = exportedTwo
        raggedRows.append(["only", "two"])
        let ragged = try LedgerCSVImporter.importCSV(data: CSVWriter.data(raggedRows), options: LedgerCSVImportOptions(lookup: lookup))
        #expect(ragged.rows.map(\.status) == [.valid, .valid, .error])
        #expect(ragged.rows[2].rowNumber == 4)
        #expect(ragged.rows[2].issues.count == 1)
        #expect(ragged.rows[2].issues[0].code == "column_count_mismatch")
        #expect(ragged.rows[2].issues[0].column == nil)
        #expect(ragged.rows[2].rawRow == ["only", "two"])
        #expect(ragged.transactions == [expense, second])

        // 非法行不混入，错误清单导出含行号/字段/原因/原始行。
        let report = ragged.issueReport()
        let reportDoc = try CSVParser.parse(report.csvData())
        #expect(reportDoc.rows.count == 2)
        #expect(reportDoc.rows[1].values[0] == "4")
        #expect(reportDoc.rows[1].values[4] == "error")
        #expect(reportDoc.rows[1].values[5] == "column_count_mismatch")
        let rejected = try #require(report.rejectedRowsCSV())
        // 被拒绝的原始行可能本身列数不齐：重新解析时使用宽松模式，保留原样供用户修正。
        let rejectedDoc = try CSVParser.parse(rejected, options: .flexible)
        #expect(rejectedDoc.rows.count == 2)
        #expect(rejectedDoc.rows[0].values == headers)
        #expect(rejectedDoc.rows[1].values == ["only", "two"])

        // 无效 UTF-8 通过 importCSV 抛出带 CSVError 的文件级错误。
        #expect(throws: LedgerCSVImportError.csv(.invalidUTF8(byteOffset: 0))) {
            try LedgerCSVImporter.importCSV(data: Data([0xD6, 0xD0]))
        }
        #expect(throws: LedgerCSVImportError.csv(.unsupportedEncoding(detected: "UTF-16 LE (FF FE)"))) {
            try LedgerCSVImporter.importCSV(data: Data([0xFF, 0xFE, 0x61, 0x00]))
        }
    }

    @Test("CSV Ledger 名称快照可选：导出未提供 lookup 时名称列为空，仍可用带 lookup 的导入校验")
    func nameSnapshotsOptional() throws {
        let transactions = [CSVFixtures.expense(), CSVFixtures.transfer()]
        // 导出不传 lookup：名称列为空快照；其余列仍完整。
        let data = try LedgerCSVExporter.export(transactions: transactions)
        let rows = try csvRowsByHeader(data)
        #expect(rows[0]["account_name"] == "")
        #expect(rows[0]["category_names"] == "")
        #expect(rows[0]["tag_names"] == "")
        #expect(rows[0]["merchant"] == "")
        #expect(rows[1]["target_account_name"] == "")
        #expect(rows[0]["account_id"] == CSVFixtures.cashID.uuidString)
        // 导入时提供完整 lookup：空名称快照不视为篡改，交易正常还原。
        let result = try LedgerCSVImporter.importCSV(
            data: data,
            options: LedgerCSVImportOptions(lookup: CSVFixtures.lookup())
        )
        #expect(result.rows.map(\.status) == [.valid, .valid])
        #expect(result.transactions == transactions)
        #expect(result.errors.isEmpty)

        // 若名称快照非空但与当前账本不一致 → 默认报错；可显式关闭名称核对（如导入改名前的旧归档）。
        let baseLookup = CSVFixtures.lookup()
        let withNames = try LedgerCSVExporter.export(transactions: transactions, lookup: baseLookup)
        // 只有现金账户改名（“现金”→“新现金账户”）：支出行名称快照与当前账本不一致，转账行名称一致。
        let renamedLookup = LedgerCSVLookup(
            accountName: { id in id == CSVFixtures.cashID ? "新现金账户" : baseLookup.accountName(id) },
            categoryName: baseLookup.categoryName,
            tagName: baseLookup.tagName,
            counterpartyName: baseLookup.counterpartyName
        )
        let strict = try LedgerCSVImporter.importCSV(
            data: withNames,
            options: LedgerCSVImportOptions(lookup: renamedLookup)
        )
        #expect(strict.rows.map(\.status) == [.error, .valid])
        #expect(strict.rows[0].issues.contains { $0.column == "account_name" && $0.code == "payload_field_mismatch" })
        #expect(strict.transactions == [transactions[1]])
        let relaxed = try LedgerCSVImporter.importCSV(
            data: withNames,
            options: LedgerCSVImportOptions(lookup: renamedLookup, validatesDisplayNames: false)
        )
        #expect(relaxed.rows.map(\.status) == [.valid, .valid])
        #expect(relaxed.transactions == transactions)
    }

    @Test("CSV 去重：已存在相同 ID 内容一致跳过；内容不同冲突；文件内重复；外部交易 ID 匹配")
    func duplicateDetection() throws {
        let expense = CSVFixtures.expense()
        let income = CSVFixtures.income()
        let lookup = CSVFixtures.lookup()
        let data = try LedgerCSVExporter.export(transactions: [expense, income], lookup: lookup)

        // 1) 已存在相同 ID 且内容一致 → 默认全部跳过，不重复导入。
        let existingSame = try LedgerCSVImporter.importCSV(
            data: data,
            options: LedgerCSVImportOptions(lookup: lookup, existingTransactions: [expense, income])
        )
        #expect(existingSame.rows.map(\.status) == [.duplicate, .duplicate])
        #expect(existingSame.transactions.isEmpty)
        #expect(existingSame.errors.isEmpty)
        #expect(existingSame.conflicts.isEmpty)
        #expect(existingSame.counts().duplicates == 2)
        #expect(existingSame.counts().skipped == 2)
        #expect(existingSame.counts().valid == 0)
        #expect(existingSame.identities.map(\.logicalID) == [expense.logicalID, income.logicalID])

        // 2) 同 ID 但现有内容不同 → 冲突，需要用户决定，不静默覆盖。
        var edited = expense
        edited.note = "用户已修改"
        edited.updatedAt = csvDate("2026-12-09T01:02:03.000+08:00")
        let existingEdited = try LedgerCSVImporter.importCSV(
            data: data,
            options: LedgerCSVImportOptions(lookup: lookup, existingTransactions: [edited, income])
        )
        #expect(existingEdited.rows.map(\.status) == [.conflict, .duplicate])
        #expect(existingEdited.transactions.isEmpty)
        #expect(existingEdited.conflicts.count == 1)
        #expect(existingEdited.conflicts[0].column == "transaction_id")
        #expect(existingEdited.conflicts[0].code == "duplicate_id_content_mismatch")
        #expect(existingEdited.conflicts[0].severity == .conflict)
        #expect(existingEdited.conflicts[0].rowNumber == 2)
        #expect(existingEdited.rows[0].transaction == expense, "冲突行保留导入文件中的交易供对比")
        #expect(existingEdited.counts().conflicts == 1)

        // 3) 导入一次后再次导入同一文件：第二次全部按重复跳过。
        let first = try LedgerCSVImporter.importCSV(data: data, options: LedgerCSVImportOptions(lookup: lookup))
        #expect(first.rows.map(\.status) == [.valid, .valid])
        #expect(first.transactions == [expense, income])
        let second = try LedgerCSVImporter.importCSV(
            data: data,
            options: LedgerCSVImportOptions(lookup: lookup, existingTransactions: first.transactions)
        )
        #expect(second.rows.map(\.status) == [.duplicate, .duplicate])
        #expect(second.transactions.isEmpty)

        // 4) 外部交易 ID 匹配：逻辑 ID 不同但内容一致 → 重复（按外部 ID）；内容不同 → 冲突。
        var originalWithExternal = expense
        originalWithExternal.importExternalID = "EXT-DEDUP-1"
        originalWithExternal.occurrenceKey = "occ-dedup"
        var existingExternal = originalWithExternal
        existingExternal.logicalID = UUID(uuidString: "12121212-1212-4212-8212-121212121212")!
        existingExternal.importBatchID = CSVFixtures.batchID
        existingExternal.createdAt = csvDate("2026-01-01T00:00:00.000+08:00")
        existingExternal.updatedAt = csvDate("2026-01-02T00:00:00.000+08:00")
        let externalData = try LedgerCSVExporter.export(transactions: [originalWithExternal], lookup: lookup)
        let externalDuplicate = try LedgerCSVImporter.importCSV(
            data: externalData,
            options: LedgerCSVImportOptions(lookup: lookup, existingTransactions: [existingExternal])
        )
        #expect(externalDuplicate.rows[0].status == .duplicate)
        #expect(externalDuplicate.transactions.isEmpty)
        #expect(externalDuplicate.errors.isEmpty)

        var existingExternalDifferent = existingExternal
        existingExternalDifferent.note = "内容不同的旧交易"
        let externalConflict = try LedgerCSVImporter.importCSV(
            data: externalData,
            options: LedgerCSVImportOptions(lookup: lookup, existingTransactions: [existingExternalDifferent])
        )
        #expect(externalConflict.rows[0].status == .conflict)
        #expect(externalConflict.transactions.isEmpty)
        #expect(externalConflict.conflicts.count == 1)
        #expect(externalConflict.conflicts[0].column == "import_external_id")
        #expect(externalConflict.conflicts[0].code == "duplicate_external_id_content_mismatch")
        #expect(externalConflict.conflicts[0].message.contains("EXT-DEDUP-1"))

        // 5) 文件内重复：两行完全一致 → 第一行有效、第二行按重复跳过。
        let exported = try csvExportRows([expense, income], lookup: lookup)
        var identicalRows = exported
        identicalRows.append(exported[1])
        let identicalInFile = try LedgerCSVImporter.importCSV(data: CSVWriter.data(identicalRows), options: LedgerCSVImportOptions(lookup: lookup))
        #expect(identicalInFile.rows.map(\.status) == [.valid, .valid, .duplicate])
        #expect(identicalInFile.transactions.count == 2)
        #expect(identicalInFile.counts().duplicates == 1)

        // 6) 文件内相同 ID 不同内容 → 第一行有效、第二行冲突（不静默覆盖第一条）。
        var sameIDDifferentContent = expense
        sameIDDifferentContent.note = "同 ID 不同内容"
        let conflictingRows = try csvExportRows([expense, sameIDDifferentContent], lookup: lookup)
        let inFileConflict = try LedgerCSVImporter.importCSV(data: CSVWriter.data(conflictingRows), options: LedgerCSVImportOptions(lookup: lookup))
        #expect(inFileConflict.rows.map(\.status) == [.valid, .conflict])
        #expect(inFileConflict.transactions == [expense])
        #expect(inFileConflict.conflicts.count == 1)
        #expect(inFileConflict.conflicts[0].column == "transaction_id")
        #expect(inFileConflict.conflicts[0].code == "duplicate_id_content_mismatch")
        #expect(inFileConflict.conflicts[0].rowNumber == 3)
        #expect(inFileConflict.conflicts[0].message.contains("本文件内更早的行"))
    }

    @Test("CSV 去重辅助：内容比较忽略簿记字段、保留业务差异；tracker 判定分支完整")
    func duplicateTrackerUnit() {
        let base = CSVFixtures.expense()
        var bookkeepingChanged = base
        bookkeepingChanged.importBatchID = CSVFixtures.batchID
        bookkeepingChanged.createdAt = Date(timeIntervalSince1970: 1)
        bookkeepingChanged.updatedAt = Date(timeIntervalSince1970: 2)
        #expect(CSVImportDuplicateTracker.contentMatches(base, bookkeepingChanged))

        var noteChanged = base
        noteChanged.note = "changed"
        #expect(!CSVImportDuplicateTracker.contentMatches(base, noteChanged))

        var otherID = base
        otherID.logicalID = UUID()
        #expect(!CSVImportDuplicateTracker.contentMatches(base, otherID))
        #expect(CSVImportDuplicateTracker.contentMatches(base, otherID, ignoringLogicalID: true))

        var deleted = base
        deleted.deletedAt = csvDate("2026-12-09T00:00:00.000+08:00")
        #expect(!CSVImportDuplicateTracker.contentMatches(base, deleted), "墓碑与有效交易内容不同")

        var changedPostings = base
        changedPostings.postings = [Posting(accountID: CSVFixtures.cashID, currencyCode: "CNY", signedAmountMinor: -9999, role: .account)]
        #expect(!CSVImportDuplicateTracker.contentMatches(base, changedPostings))

        var tracker = CSVImportDuplicateTracker(existing: [base])
        #expect(tracker.classify(base) == .duplicateExisting(logicalID: base.logicalID, match: .logicalID))
        #expect(tracker.classify(noteChanged) == .conflictExisting(logicalID: base.logicalID, match: .logicalID))
        #expect(tracker.classify(base).isDuplicate)
        #expect(tracker.classify(noteChanged).isConflict)
        #expect(tracker.classify(noteChanged).existingLogicalID == base.logicalID)

        var fresh = base
        fresh.logicalID = UUID()
        fresh.importExternalID = "EXT-NEW-1"
        #expect(tracker.classify(fresh) == .new)
        #expect(tracker.classify(fresh) == .duplicateEarlierInFile(logicalID: fresh.logicalID, match: .logicalID))
        var freshChanged = fresh
        freshChanged.note = "changed"
        #expect(tracker.classify(freshChanged) == .conflictEarlierInFile(logicalID: fresh.logicalID, match: .logicalID))
    }
}

// MARK: - 通用 CSV 显式映射

@Suite("CSV 通用映射：显式列映射、不猜测、校验与候选匹配")
struct GenericCSVTests {
    @Test("CSV 通用显式映射：中文表头、正负方向、绝对值、分类/标签/商家/外部 ID 与草稿聚合")
    func explicitMappingProducesDrafts() throws {
        let rows = [
            ["2026-12-01", "现金", "CNY", "-12.34", "支出", "餐饮", "旅行;报销", "午餐, =很好吃", "咖啡店", "EXT-001"],
            ["2026-12-05", "招商银行", "CNY", "1000.00", "收入", "工资", "", "工资到账", "", "EXT-002"],
            ["2026-12-06", "现金", "CNY", "-12", "", "", "", "", "", ""]
        ]
        let result = try csvGenericImport(bodyRows: rows)
        #expect(result.configurationIssues.isEmpty)
        #expect(!result.requiresConfiguration)
        #expect(result.headers == csvGenericHeaders)
        #expect(result.totalRows == 3)
        #expect(result.rows.map(\.status) == [.valid, .valid, .valid])
        #expect(result.errors.isEmpty)
        #expect(result.conflicts.isEmpty)
        #expect(result.drafts.count == 3)
        #expect(result.rows.map(\.rowNumber) == [2, 3, 4])
        #expect(result.rows.map(\.lineNumber) == [2, 3, 4])
        #expect(result.identities.map(\.rowNumber) == [2, 3, 4])
        #expect(result.identities.map(\.externalID) == ["EXT-001", "EXT-002", nil])
        #expect(result.counts().valid == 3)
        #expect(result.counts().errors == 0)
        #expect(result.counts().duplicates == 0)
        #expect(result.issueReport().issues.isEmpty)

        let drafts = result.drafts
        let first = drafts[0]
        #expect(first.kind == .expense)
        #expect(first.logicalID == DeterministicID.uuid("ledger.csv.generic.externalID|EXT-001"))
        #expect(first.accountID == CSVFixtures.cashID)
        #expect(first.currencyCode == "CNY")
        #expect(first.amountMinor == 1234)
        #expect(first.categoryID == CSVFixtures.foodID)
        #expect(first.tagIDs == [CSVFixtures.tagTravelID, CSVFixtures.tagReimburseID])
        #expect(first.note == "午餐, =很好吃")
        #expect(first.merchantName == "咖啡店")
        #expect(first.counterpartyID == CSVFixtures.merchantID)
        #expect(first.importExternalID == "EXT-001")
        #expect(first.eventTimeZoneID == "Asia/Shanghai")
        // 日期按导入时区（Asia/Shanghai）解释为当地零点。
        #expect(first.occurredAt == csvDate("2026-11-30T16:00:00Z"))

        let second = drafts[1]
        #expect(second.kind == .income)
        #expect(second.logicalID == DeterministicID.uuid("ledger.csv.generic.externalID|EXT-002"))
        #expect(second.accountID == CSVFixtures.bankID)
        #expect(second.amountMinor == 100000)
        #expect(second.categoryID == CSVFixtures.salaryID)
        #expect(second.tagIDs.isEmpty)
        #expect(second.note == "工资到账")
        #expect(second.merchantName == nil)
        #expect(second.counterpartyID == nil)
        #expect(second.importExternalID == "EXT-002")
        #expect(second.occurredAt == csvDate("2026-12-04T16:00:00Z"))

        let third = drafts[2]
        #expect(third.kind == .expense)
        #expect(third.amountMinor == 1200)
        #expect(third.categoryID == CSVFixtures.expenseDefaultID)
        #expect(third.tagIDs.isEmpty)
        #expect(third.note == nil)
        #expect(third.merchantName == nil)
        #expect(third.importExternalID == nil)

        // 草稿 → 聚合：支出为负 posting + 正 expense allocation；收入为正 posting + income allocation。
        let created = csvDate("2026-12-01T01:00:00Z")
        let aggregate = first.makeAggregate(importBatchID: CSVFixtures.batchID, createdAt: created)
        #expect(aggregate.kind == .expense)
        #expect(aggregate.logicalID == first.logicalID)
        #expect(aggregate.source == .importFile)
        #expect(aggregate.payloadVersion == 1)
        #expect(aggregate.importBatchID == CSVFixtures.batchID)
        #expect(aggregate.importExternalID == "EXT-001")
        #expect(aggregate.postings.count == 1)
        #expect(aggregate.postings[0].accountID == CSVFixtures.cashID)
        #expect(aggregate.postings[0].signedAmountMinor == -1234)
        #expect(aggregate.postings[0].role == .account)
        #expect(aggregate.allocations.count == 1)
        #expect(aggregate.allocations[0].categoryID == CSVFixtures.foodID)
        #expect(aggregate.allocations[0].direction == .expense)
        #expect(aggregate.allocations[0].signedAmountMinor == 1234)
        #expect(aggregate.allocations[0].currencyCode == "CNY")
        #expect(aggregate.tagIDs == first.tagIDs)
        #expect(aggregate.counterpartyID == CSVFixtures.merchantID)
        #expect(aggregate.note == "午餐, =很好吃")
        #expect(aggregate.eventTimeZoneID == "Asia/Shanghai")
        #expect(aggregate.occurredAt == first.occurredAt)
        #expect(aggregate.createdAt == created)
        #expect(aggregate.updatedAt == created)

        let incomeAggregate = second.makeAggregate()
        #expect(incomeAggregate.kind == .income)
        #expect(incomeAggregate.postings[0].signedAmountMinor == 100000)
        #expect(incomeAggregate.allocations[0].direction == .income)
        #expect(incomeAggregate.allocations[0].signedAmountMinor == 100000)
        #expect(incomeAggregate.createdAt == incomeAggregate.updatedAt)

        let expenseAggregate = third.makeAggregate()
        #expect(expenseAggregate.postings[0].signedAmountMinor == -1200)
        #expect(expenseAggregate.allocations[0].categoryID == CSVFixtures.expenseDefaultID)
    }

    @Test("CSV 通用映射不猜测：缺方向规则/缺列/未知列/非法参数返回 configurationIssues，不产生草稿")
    func configurationRequired() throws {
        let headers = ["日期", "账户", "币种", "金额"]
        let row = ["2026-12-01", "现金", "CNY", "-12.34"]
        let baseMapping = GenericCSVMapping(
            dateColumn: "日期", accountColumn: "账户", currencyColumn: "币种", amountColumn: "金额"
        )

        let noDirection = try GenericCSVImporter.importCSV(
            data: CSVWriter.data([headers, row]),
            options: GenericCSVImportOptions(
                mapping: baseMapping,
                eventTimeZoneID: "Asia/Shanghai",
                defaultExpenseCategoryID: CSVFixtures.expenseDefaultID,
                defaultIncomeCategoryID: CSVFixtures.incomeDefaultID
            ),
            lookup: csvGenericLookup()
        )
        #expect(noDirection.requiresConfiguration)
        #expect(noDirection.drafts.isEmpty)
        #expect(noDirection.rows.isEmpty)
        #expect(noDirection.totalRows == 1)
        #expect(noDirection.configurationIssues == [.missingDirectionRule(positiveMissing: true, negativeMissing: true)])
        #expect(noDirection.errors.isEmpty)
        #expect(noDirection.issues.isEmpty)
        let noDirectionIssue = try #require(noDirection.configurationIssues.first)
        #expect(noDirectionIssue.code == "missing_direction_rule")
        #expect(noDirectionIssue.message.contains("不会"))
        #expect(noDirection.issueReport().issues.isEmpty)

        var onlyPositive = baseMapping
        onlyPositive.positiveDirection = .income
        let oneSide = try GenericCSVImporter.importCSV(
            data: CSVWriter.data([headers, row]),
            options: GenericCSVImportOptions(mapping: onlyPositive, eventTimeZoneID: "Asia/Shanghai"),
            lookup: csvGenericLookup()
        )
        #expect(oneSide.requiresConfiguration)
        #expect(oneSide.configurationIssues == [.missingDirectionRule(positiveMissing: false, negativeMissing: true)])
        #expect(oneSide.drafts.isEmpty)

        // 方向规则齐备但缺分类且未传默认分类 → 行级错误，不猜测默认分类。
        var both = baseMapping
        both.positiveDirection = .income
        both.negativeDirection = .expense
        let noDefault = try GenericCSVImporter.importCSV(
            data: CSVWriter.data([headers, row]),
            options: GenericCSVImportOptions(mapping: both, eventTimeZoneID: "Asia/Shanghai"),
            lookup: csvGenericLookup()
        )
        #expect(!noDefault.requiresConfiguration)
        #expect(noDefault.rows.count == 1)
        #expect(noDefault.rows[0].status == .error)
        #expect(noDefault.rows[0].issues.contains { $0.code == "missing_category" })
        #expect(noDefault.drafts.isEmpty)

        // 多种映射/参数问题一次回报。
        var invalid = both
        invalid.dateColumn = "不存在的日期"
        invalid.accountColumn = ""
        invalid.amountDecimalSeparator = ";"
        invalid.tagSeparator = ""
        invalid.dateFormat = "   "
        let issues = GenericCSVImporter.validateConfiguration(
            mapping: invalid,
            headers: headers,
            eventTimeZoneID: "Not/AZone"
        )
        #expect(issues.contains(.unknownColumn(field: "dateColumn", column: "不存在的日期")))
        #expect(issues.contains(.missingRequiredColumn(field: "accountColumn")))
        #expect(issues.contains(.invalidAmountDecimalSeparator(";")))
        #expect(issues.contains(.invalidTagSeparator))
        #expect(issues.contains(.invalidDateFormat("   ")))
        #expect(issues.contains(.invalidTimeZoneIdentifier("Not/AZone")))

        let invalidResult = try csvGenericImport(
            bodyRows: [row],
            mapping: invalid,
            headers: headers,
            eventTimeZoneID: "Not/AZone"
        )
        #expect(invalidResult.requiresConfiguration)
        #expect(invalidResult.drafts.isEmpty)
        #expect(invalidResult.rows.isEmpty)
        #expect(invalidResult.totalRows == 1)
        #expect(invalidResult.configurationIssues.count == 6)
    }

    @Test("CSV 通用行校验：非法日期/金额/账户/币种/分类/标签/类型均报错且不产生草稿")
    func invalidRowsReported() throws {
        let base = csvGenericBaseRow()

        func expectError(
            _ row: [String],
            code: String,
            column: String?,
            mapping: GenericCSVMapping = csvGenericDefaultMapping(),
            lookup: GenericCSVLookup? = nil,
            defaultExpense: UUID? = CSVFixtures.expenseDefaultID,
            defaultIncome: UUID? = CSVFixtures.incomeDefaultID
        ) throws {
            let result = try csvGenericImport(
                bodyRows: [row], mapping: mapping, lookup: lookup,
                defaultExpense: defaultExpense, defaultIncome: defaultIncome
            )
            #expect(result.rows.count == 1)
            #expect(result.rows[0].status == .error)
            #expect(result.drafts.isEmpty)
            #expect(result.rows[0].draft == nil)
            let matches = result.rows[0].issues.filter { $0.code == code }
            #expect(!matches.isEmpty, "期望错误码 \(code)，实际：\(result.rows[0].issues.map { "\($0.code)@\($0.column ?? "-")" })")
            if let column {
                #expect(matches.contains { $0.column == column }, "期望字段 \(column)，实际：\(matches.map { $0.column ?? "-" })")
            }
            #expect(result.rows[0].issues.allSatisfy { $0.rowNumber == 2 && $0.lineNumber == 2 && !$0.rawRow.isEmpty })
            #expect(result.rows[0].issues.contains { $0.severity == .error })
            #expect(result.rows[0].rawRow == row)
        }

        var row = base
        row[0] = "2026/12/01"
        try expectError(row, code: "invalid_date", column: "日期")
        row = base; row[0] = "2026-02-30"
        try expectError(row, code: "invalid_date", column: "日期")
        row = base; row[0] = ""
        try expectError(row, code: "missing_value", column: "日期")

        row = base; row[1] = "不存在账户"
        try expectError(row, code: "unknown_account", column: "账户")
        row = base; row[1] = ""
        try expectError(row, code: "missing_value", column: "账户")
        row = base; row[1] = "旧账户"
        try expectError(row, code: "archived_account", column: "账户", lookup: csvGenericLookup(includeArchived: true))

        row = base; row[2] = "XYZ"
        try expectError(row, code: "unsupported_currency", column: "币种")
        row = base; row[2] = "USD"
        try expectError(row, code: "currency_mismatch", column: "币种")
        row = base; row[2] = ""
        try expectError(row, code: "missing_value", column: "币种")

        row = base; row[3] = "-12.345"
        try expectError(row, code: "invalid_amount", column: "金额")
        row = base; row[3] = "0"
        try expectError(row, code: "invalid_amount", column: "金额")
        row = base; row[3] = "abc"
        try expectError(row, code: "invalid_amount", column: "金额")
        row = base; row[3] = "1,234.56"
        try expectError(row, code: "invalid_amount", column: "金额")
        row = base; row[3] = "¥12.34"
        try expectError(row, code: "invalid_amount", column: "金额")
        row = base; row[3] = ""
        try expectError(row, code: "missing_value", column: "金额")

        row = base; row[4] = "收入"
        try expectError(row, code: "type_direction_conflict", column: "类型")
        for complexType in ["转账", "transfer", "退款", "refund", "分账", "sharedExpense", "结算", "调整", "冲回"] {
            row = base; row[4] = complexType
            try expectError(row, code: "unsupported_transaction_type", column: "类型")
        }
        row = base; row[4] = "other"
        try expectError(row, code: "invalid_type", column: "类型")

        row = base; row[5] = "不存在的分类"
        try expectError(row, code: "unknown_category", column: "分类")
        row = base; row[5] = ""
        try expectError(row, code: "missing_category", column: "分类", defaultExpense: nil)
        row = base; row[5] = ""
        try expectError(row, code: "missing_category", column: "分类", defaultExpense: nil, defaultIncome: nil)

        row = base; row[6] = "旅行;未知标签"
        try expectError(row, code: "unknown_tag", column: "标签")

        // 分类方向不匹配：自定义 lookup 显式返回收入分类。
        let baseLookup = csvGenericLookup()
        let mismatchLookup = GenericCSVLookup(
            accountID: baseLookup.accountID,
            accountCurrencyCode: baseLookup.accountCurrencyCode,
            accountIsArchived: baseLookup.accountIsArchived,
            category: { _, _ in GenericCSVCategoryMatch(id: CSVFixtures.salaryID, direction: .income) },
            tagID: baseLookup.tagID,
            counterpartyID: baseLookup.counterpartyID,
            currencyIsSupported: baseLookup.currencyIsSupported
        )
        row = base
        try expectError(row, code: "category_direction_mismatch", column: "分类", lookup: mismatchLookup)

        // 币种存在性由传入闭包校验：闭包拒绝 CNY → 报错。
        let rejectingLookup = GenericCSVLookup(
            accountID: baseLookup.accountID,
            accountCurrencyCode: baseLookup.accountCurrencyCode,
            accountIsArchived: baseLookup.accountIsArchived,
            category: baseLookup.category,
            tagID: baseLookup.tagID,
            counterpartyID: baseLookup.counterpartyID,
            currencyIsSupported: { _ in false }
        )
        row = base
        try expectError(row, code: "unsupported_currency", column: "币种", lookup: rejectingLookup)

        // 账户币种无法确认 → 报错，不默认视为一致。
        let unknownCurrencyLookup = GenericCSVLookup(
            accountID: baseLookup.accountID,
            accountCurrencyCode: { _ in nil },
            accountIsArchived: baseLookup.accountIsArchived,
            category: baseLookup.category,
            tagID: baseLookup.tagID,
            counterpartyID: baseLookup.counterpartyID,
            currencyIsSupported: baseLookup.currencyIsSupported
        )
        row = base
        try expectError(row, code: "account_currency_unverified", column: "币种", lookup: unknownCurrencyLookup)

        // 分类为空但显式传入默认未分类 ID → 合法并使用默认值；标签/商家/流水号为空也是合法可选值。
        var defaultRow = base
        defaultRow[5] = ""
        defaultRow[6] = ""
        defaultRow[7] = ""
        defaultRow[8] = ""
        defaultRow[9] = ""
        let defaultCategory = try csvGenericImport(bodyRows: [defaultRow])
        #expect(defaultCategory.rows[0].status == .valid)
        #expect(defaultCategory.drafts[0].categoryID == CSVFixtures.expenseDefaultID)
        #expect(defaultCategory.drafts[0].tagIDs.isEmpty)
        #expect(defaultCategory.drafts[0].merchantName == nil)
        #expect(defaultCategory.drafts[0].importExternalID == nil)

        // 收入行分类为空 → 使用收入默认未分类分类。
        var incomeRow = defaultRow
        incomeRow[2] = "CNY"; incomeRow[3] = "12.34"; incomeRow[4] = "收入"; incomeRow[5] = ""
        let defaultIncome = try csvGenericImport(bodyRows: [incomeRow])
        #expect(defaultIncome.rows[0].status == .valid)
        #expect(defaultIncome.drafts[0].kind == .income)
        #expect(defaultIncome.drafts[0].categoryID == CSVFixtures.incomeDefaultID)

        // 类型列为空时按金额符号 + 方向规则，仍不猜测方向（规则已显式配置）。
        var emptyType = base; emptyType[4] = ""
        let emptyTypeResult = try csvGenericImport(bodyRows: [emptyType])
        #expect(emptyTypeResult.rows[0].status == .valid)
        #expect(emptyTypeResult.drafts[0].kind == .expense)

        // 类型列与方向一致（收入 + 正数）→ 合法。
        var incomeTyped = base
        incomeTyped[3] = "12.34"; incomeTyped[4] = "收入"; incomeTyped[5] = "工资"
        let incomeTypedResult = try csvGenericImport(bodyRows: [incomeTyped])
        #expect(incomeTypedResult.rows[0].status == .valid)
        #expect(incomeTypedResult.drafts[0].kind == .income)
    }

    @Test("CSV 通用金额：小数分隔符显式、拒绝千分位、按币种精度解析、正负号与绝对值")
    func amountSeparatorsAndPrecision() throws {
        // 显式逗号小数分隔符。
        let commaMapping = csvGenericDefaultMapping(decimalSeparator: ",")
        var row = ["2026-12-01", "现金", "CNY", "-12,34", "支出", "餐饮", "", "", "", ""]
        var result = try csvGenericImport(bodyRows: [row], mapping: commaMapping)
        #expect(result.rows[0].status == .valid)
        #expect(result.drafts[0].amountMinor == 1234)
        #expect(result.drafts[0].kind == .expense)

        row[3] = "-1,5"
        result = try csvGenericImport(bodyRows: [row], mapping: commaMapping)
        #expect(result.rows[0].status == .valid)
        #expect(result.drafts[0].amountMinor == 150)
        #expect(result.drafts[0].kind == .expense)

        row[3] = "+2,50"; row[4] = "收入"; row[5] = "工资"
        result = try csvGenericImport(bodyRows: [row], mapping: commaMapping)
        #expect(result.rows[0].status == .valid)
        #expect(result.drafts[0].amountMinor == 250)
        #expect(result.drafts[0].kind == .income)

        // 配置逗号小数时，点号/混合/多逗号都拒绝（不猜千分位）。
        for invalidAmount in ["1.234,56", "12.34", "1,2,3"] {
            row = ["2026-12-01", "现金", "CNY", invalidAmount, "支出", "餐饮", "", "", "", ""]
            result = try csvGenericImport(bodyRows: [row], mapping: commaMapping)
            #expect(result.rows[0].status == .error, "\(invalidAmount) 应被拒绝")
            #expect(result.rows[0].issues.contains { $0.code == "invalid_amount" && $0.column == "金额" })
        }

        // 默认 "."：含逗号（千分位/小数）不猜测，直接报错。
        row = ["2026-12-01", "现金", "CNY", "1,234.56", "支出", "餐饮", "", "", "", ""]
        result = try csvGenericImport(bodyRows: [row])
        #expect(result.rows[0].status == .error)
        #expect(result.rows[0].issues.contains { $0.code == "invalid_amount" })

        row[3] = "-12.5"
        result = try csvGenericImport(bodyRows: [row])
        #expect(result.rows[0].status == .valid)
        #expect(result.drafts[0].amountMinor == 1250)
        #expect(result.drafts[0].kind == .expense)

        row[3] = "+12.34"; row[4] = "收入"; row[5] = "工资"
        result = try csvGenericImport(bodyRows: [row])
        #expect(result.rows[0].status == .valid)
        #expect(result.drafts[0].kind == .income)
        #expect(result.drafts[0].amountMinor == 1234)

        // JPY 0 位小数：100 合法；100.5 / 100.00 拒绝；账户币种必须与行币种一致。
        row = ["2026-12-01", "日元钱包", "JPY", "-100", "支出", "餐饮", "", "", "", ""]
        result = try csvGenericImport(bodyRows: [row])
        #expect(result.rows[0].status == .valid)
        #expect(result.drafts[0].amountMinor == 100)
        #expect(result.drafts[0].currencyCode == "JPY")
        for invalidJPY in ["-100.5", "-100.00", "-1.0"] {
            row[3] = invalidJPY
            result = try csvGenericImport(bodyRows: [row])
            #expect(result.rows[0].status == .error, "JPY \(invalidJPY) 应被拒绝")
            #expect(result.rows[0].issues.contains { $0.code == "invalid_amount" })
        }

        // 三位小数币种 KWD：1200.125 → 1200125，不截断、不四舍五入。
        let kwdAccountID = UUID(uuidString: "33333333-3333-4333-8333-333333333335")!
        let kwdAccount = Account(
            id: kwdAccountID, name: "科威特钱包", typeID: CSVFixtures.accountTypeID(),
            currencyCode: "KWD", openingDate: csvDate("2026-01-01T00:00:00+08:00")
        )
        let kwdLookup = GenericCSVLookup(
            accounts: CSVFixtures.accounts() + [kwdAccount],
            categories: CSVFixtures.categories(),
            tags: CSVFixtures.tags(),
            counterparties: CSVFixtures.counterparties()
        )
        row = ["2026-12-01", "科威特钱包", "KWD", "-1200.125", "支出", "餐饮", "", "", "", ""]
        result = try csvGenericImport(bodyRows: [row], lookup: kwdLookup)
        #expect(result.rows[0].status == .valid)
        #expect(result.drafts[0].amountMinor == 1200125)
        #expect(result.drafts[0].currencyCode == "KWD")
        #expect(result.drafts[0].kind == .expense)
        row[3] = "-1200.1255"
        result = try csvGenericImport(bodyRows: [row], lookup: kwdLookup)
        #expect(result.rows[0].status == .error)
        #expect(result.rows[0].issues.contains { $0.code == "invalid_amount" })
    }

    @Test("CSV 通用日期：显式格式、严格 ISO 8601、导入时区与非法日期不猜测")
    func genericDateParsing() throws {
        func dateDraft(_ raw: String, format: String? = nil, timeZone: String = "Asia/Shanghai") throws -> Date? {
            var row = csvGenericBaseRow()
            row[0] = raw
            row[3] = "-1.00"
            row[5] = "餐饮"
            row[6] = ""
            row[7] = ""
            row[8] = ""
            row[9] = ""
            let result = try csvGenericImport(
                bodyRows: [row],
                mapping: csvGenericDefaultMapping(dateFormat: format),
                eventTimeZoneID: timeZone
            )
            #expect(result.rows.count == 1)
            if result.rows[0].status == .valid {
                #expect(result.drafts.count == 1)
                return result.drafts[0].occurredAt
            }
            #expect(result.rows[0].issues.contains { $0.code == "invalid_date" && $0.column == "日期" })
            #expect(result.drafts.isEmpty)
            return nil
        }

        #expect(try dateDraft("2026-12-01") == csvDate("2026-11-30T16:00:00Z"))
        #expect(try dateDraft("2026-12-01", timeZone: "UTC") == csvDate("2026-12-01T00:00:00Z"))
        #expect(try dateDraft("2026-12-01T10:30:00") == csvDate("2026-12-01T10:30:00+08:00"))
        #expect(try dateDraft("2026-12-01T10:30:00+08:00") == csvDate("2026-12-01T10:30:00+08:00"))
        #expect(try dateDraft("2026-12-01T02:30:00Z") == csvDate("2026-12-01T10:30:00+08:00"))
        #expect(try dateDraft("2026-12-01T02:30:00.250Z") == csvDate("2026-12-01T10:30:00.250+08:00"))
        // 显式格式含时区标记：同一时刻的不同合法写法（Z / +00:00）都接受。
        #expect(try dateDraft("2026-12-01T02:30:00+00:00", format: "yyyy-MM-dd'T'HH:mm:ssXXXXX") == csvDate("2026-12-01T10:30:00+08:00"))
        #expect(try dateDraft("2026-12-01T02:30:00Z", format: "yyyy-MM-dd'T'HH:mm:ssXXXXX") == csvDate("2026-12-01T10:30:00+08:00"))
        // 无显式 dateFormat 时，非 ISO 格式不猜测。
        #expect(try dateDraft("2026/12/01") == nil)
        #expect(try dateDraft("2026-12-01 10:30") == nil)
        #expect(try dateDraft("01/12/2026") == nil)
        // 显式格式生效（按导入时区解释）。
        #expect(try dateDraft("2026/12/01 10:30", format: "yyyy/MM/dd HH:mm") == csvDate("2026-12-01T10:30:00+08:00"))
        #expect(try dateDraft("01-12-2026", format: "dd-MM-yyyy") == csvDate("2026-12-01T00:00:00+08:00"))
        #expect(try dateDraft("2026/12/01 10:30", format: "yyyy-MM-dd") == nil)
        // 不存在的日历日期。
        #expect(try dateDraft("2026-02-30") == nil)

        // draft 的 eventTimeZoneID 来自显式参数，不是设备时区。
        var row = csvGenericBaseRow()
        row[9] = ""
        let utcResult = try csvGenericImport(bodyRows: [row], eventTimeZoneID: "UTC")
        #expect(utcResult.drafts[0].eventTimeZoneID == "UTC")
        #expect(utcResult.drafts[0].occurredAt == csvDate("2026-12-01T00:00:00Z"))
        let shanghaiResult = try csvGenericImport(bodyRows: [row], eventTimeZoneID: "Asia/Shanghai")
        #expect(shanghaiResult.drafts[0].eventTimeZoneID == "Asia/Shanghai")
        #expect(shanghaiResult.drafts[0].occurredAt == csvDate("2026-11-30T16:00:00Z"))
    }

    @Test("CSV 通用表解析：BOM、表头去空白、重复/空表头、空文件、宽松列数")
    func genericTableParsing() throws {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data(" 日期 ,账户,金额\r\n2026-12-01,现金,12.34\r\n\r\n".utf8)
        let table = try GenericCSVTableParser.parse(data: data)
        #expect(table.hasUTF8BOM)
        #expect(table.headers == ["日期", "账户", "金额"])
        #expect(table.rows.count == 1)
        #expect(table.rows[0].recordNumber == 2)
        #expect(table.rows[0].lineNumber == 2)
        #expect(table.rows[0].values == ["2026-12-01", "现金", "12.34"])
        #expect(table.headerIndex["日期"] == 0)
        #expect(table.headerIndex["不存在"] == nil)

        #expect(throws: GenericCSVImportError.emptyFile) {
            try GenericCSVTableParser.parse(data: Data())
        }
        #expect(throws: GenericCSVImportError.emptyHeader(columnIndex: 2)) {
            try GenericCSVTableParser.parse(text: "日期,,金额\n")
        }
        #expect(throws: GenericCSVImportError.duplicateHeader(name: "日期")) {
            try GenericCSVTableParser.parse(text: "日期, 日期,金额\n")
        }
        #expect(throws: GenericCSVImportError.csv(.invalidUTF8(byteOffset: 0))) {
            try GenericCSVTableParser.parse(data: Data([0xD6, 0xD0]))
        }
        // 通用表面向预览：列数不一致不在解析阶段抛出，而是保留原始行供导入器逐行报错。
        let raggedTable = try GenericCSVTableParser.parse(text: "a,b\n1\n")
        #expect(raggedTable.rows.count == 1)
        #expect(raggedTable.rows[0].values == ["1"])
    }

    @Test("CSV 通用导入：列数不一致逐行报错，合法行仍生成草稿，错误清单可导出")
    func genericRaggedRow() throws {
        let result = try csvGenericImport(bodyRows: [
            ["2026-12-01", "现金", "CNY", "-12.34", "支出", "餐饮", "", "", "", "EXT-R1"],
            ["2026-12-02", "现金", "CNY"]
        ])
        #expect(result.totalRows == 2)
        #expect(result.rows.map(\.status) == [.valid, .error])
        #expect(result.rows[1].rowNumber == 3)
        #expect(result.rows[1].issues.count == 1)
        #expect(result.rows[1].issues[0].code == "column_count_mismatch")
        #expect(result.rows[1].issues[0].column == nil)
        #expect(result.rows[1].issues[0].rawRow == ["2026-12-02", "现金", "CNY"])
        #expect(result.drafts.count == 1)
        #expect(result.errors.count == 1)

        let report = result.issueReport()
        let reportDocument = try CSVParser.parse(report.csvData())
        #expect(reportDocument.rows.count == 2)
        #expect(reportDocument.rows[1].values[0] == "3")
        #expect(reportDocument.rows[1].values[5] == "column_count_mismatch")
        let rejected = try #require(report.rejectedRowsCSV())
        // 被拒绝行本身列数不齐，作为“待修正原始行”重新解析时用宽松模式。
        let rejectedDocument = try CSVParser.parse(rejected, options: .flexible)
        #expect(rejectedDocument.rows.count == 2)
        #expect(rejectedDocument.rows[0].values == csvGenericHeaders)
        #expect(rejectedDocument.rows[1].values == ["2026-12-02", "现金", "CNY"])
    }

    @Test("CSV 通用去重：外部交易 ID 一致跳过/内容不同冲突；无外部 ID 不自动跳过而由候选匹配提示")
    func genericDuplicatesAndCandidates() throws {
        let row1 = ["2026-12-01", "现金", "CNY", "-12.34", "支出", "餐饮", "旅行", "午餐", "咖啡店", "EXT-001"]
        let row2 = ["2026-12-02", "现金", "CNY", "-45.00", "支出", "餐饮", "", "晚餐", "咖啡店", "EXT-002"]
        let first = try csvGenericImport(bodyRows: [row1, row2])
        #expect(first.rows.map(\.status) == [.valid, .valid])
        let existing = first.drafts.map { $0.makeAggregate() }
        #expect(existing.count == 2)

        // 已存在相同外部 ID 且内容一致 → 跳过，不重复写入。
        let second = try csvGenericImport(bodyRows: [row1, row2], existing: existing)
        #expect(second.rows.map(\.status) == [.duplicate, .duplicate])
        #expect(second.drafts.isEmpty)
        #expect(second.errors.isEmpty)
        #expect(second.conflicts.isEmpty)
        #expect(second.counts().duplicates == 2)
        #expect(second.counts().valid == 0)
        #expect(second.identities.map(\.externalID) == ["EXT-001", "EXT-002"])
        #expect(second.rows[0].draft?.logicalID == first.drafts[0].logicalID)

        // 同外部 ID、不同逻辑 ID 的现有交易：按外部 ID 判定重复/冲突。
        var existingOther = existing[0]
        existingOther.logicalID = UUID()
        existingOther.importBatchID = CSVFixtures.batchID
        existingOther.createdAt = csvDate("2026-01-01T00:00:00Z")
        existingOther.updatedAt = csvDate("2026-01-02T00:00:00Z")
        let byExternalDuplicate = try csvGenericImport(bodyRows: [row1], existing: [existingOther])
        #expect(byExternalDuplicate.rows[0].status == .duplicate)
        #expect(byExternalDuplicate.drafts.isEmpty)
        #expect(byExternalDuplicate.errors.isEmpty)

        var changedRow1 = row1
        changedRow1[3] = "-99.99"
        let byExternalConflict = try csvGenericImport(bodyRows: [changedRow1], existing: [existingOther])
        #expect(byExternalConflict.rows[0].status == .conflict)
        #expect(byExternalConflict.drafts.isEmpty)
        #expect(byExternalConflict.conflicts.count == 1)
        #expect(byExternalConflict.conflicts[0].code == "duplicate_external_id_content_mismatch")
        #expect(byExternalConflict.conflicts[0].column == "流水号")
        #expect(byExternalConflict.conflicts[0].rowNumber == 2)

        // 同一外部 ID 派生的同一逻辑 ID、内容不同 → 逻辑 ID 冲突。
        let logicalConflict = try csvGenericImport(bodyRows: [changedRow1], existing: [existing[0]])
        #expect(logicalConflict.rows[0].status == .conflict)
        #expect(logicalConflict.conflicts.count == 1)
        #expect(logicalConflict.conflicts[0].code == "duplicate_id_content_mismatch")
        #expect(logicalConflict.conflicts[0].column == "流水号")

        // 文件内重复：完全一致 → 1 valid + 1 duplicate；内容不同 → 1 valid + 1 conflict。
        let inFile = try csvGenericImport(bodyRows: [row1, row1])
        #expect(inFile.rows.map(\.status) == [.valid, .duplicate])
        #expect(inFile.drafts.count == 1)
        #expect(inFile.conflicts.isEmpty)
        let inFileConflict = try csvGenericImport(bodyRows: [row1, changedRow1])
        #expect(inFileConflict.rows.map(\.status) == [.valid, .conflict])
        #expect(inFileConflict.drafts.count == 1)
        #expect(inFileConflict.conflicts.count == 1)
        #expect(inFileConflict.conflicts[0].rowNumber == 3)

        // 无外部 ID：相同内容两行都保留为待导入草稿（不自动跳过/删除），由相似候选提示用户确认。
        var noExternal = row1
        noExternal[9] = ""
        let noExternalResult = try csvGenericImport(bodyRows: [noExternal, noExternal])
        #expect(noExternalResult.rows.map(\.status) == [.valid, .valid])
        #expect(noExternalResult.drafts.count == 2)
        #expect(noExternalResult.drafts[0].logicalID != noExternalResult.drafts[1].logicalID)
        #expect(noExternalResult.drafts[0].importExternalID == nil)
        #expect(noExternalResult.identities.allSatisfy { $0.externalID == nil && $0.logicalID != nil })

        let nameLookup: @Sendable (UUID) -> String? = { id in id == CSVFixtures.merchantID ? "咖啡店" : nil }
        let candidates = CSVSimilarTransactionMatcher.candidates(
            for: noExternalResult.drafts[0], existing: existing, counterpartyName: nameLookup
        )
        #expect(candidates == [existing[0].logicalID])
        let candidates2 = CSVSimilarTransactionMatcher.candidates(
            for: noExternalResult.drafts[1], existing: existing, counterpartyName: nameLookup
        )
        #expect(candidates2 == [existing[0].logicalID])
        // 候选匹配只读：既有交易未被删除/修改。
        #expect(existing.count == 2)
        #expect(existing[0].deletedAt == nil)
    }

    @Test("CSV 相似候选匹配：日期+账户+金额+类型+商家，仅返回候选 ID，不自动删除")
    func similarCandidates() throws {
        let base = CSVFixtures.expense()
        let draft = ImportedTransactionDraft(
            logicalID: UUID(),
            kind: .expense,
            occurredAt: csvDate("2026-12-01T10:00:00+08:00"),
            eventTimeZoneID: "Asia/Shanghai",
            accountID: CSVFixtures.cashID,
            currencyCode: "CNY",
            amountMinor: 1234,
            categoryID: CSVFixtures.foodID,
            merchantName: "咖啡店"
        )

        var wrongAmount = base
        wrongAmount.logicalID = UUID()
        wrongAmount.postings = [Posting(accountID: CSVFixtures.cashID, currencyCode: "CNY", signedAmountMinor: -999, role: .account)]
        wrongAmount.allocations = [Allocation(categoryID: CSVFixtures.foodID, direction: .expense, currencyCode: "CNY", signedAmountMinor: 999)]

        var wrongDay = base
        wrongDay.logicalID = UUID()
        wrongDay.occurredAt = csvDate("2026-12-02T08:30:00+08:00")

        var wrongAccount = base
        wrongAccount.logicalID = UUID()
        wrongAccount.postings = [Posting(accountID: CSVFixtures.bankID, currencyCode: "CNY", signedAmountMinor: -1234, role: .account)]

        var wrongKind = base
        wrongKind.logicalID = UUID()
        wrongKind.kind = .income
        wrongKind.postings = [Posting(accountID: CSVFixtures.cashID, currencyCode: "CNY", signedAmountMinor: 1234, role: .account)]
        wrongKind.allocations = [Allocation(categoryID: CSVFixtures.salaryID, direction: .income, currencyCode: "CNY", signedAmountMinor: 1234)]

        var wrongMerchant = base
        wrongMerchant.logicalID = UUID()
        wrongMerchant.counterpartyID = CSVFixtures.personID

        var deleted = base
        deleted.logicalID = UUID()
        deleted.deletedAt = csvDate("2026-12-09T00:00:00+08:00")

        let existing = [wrongAmount, wrongDay, wrongAccount, wrongKind, wrongMerchant, deleted, base]
        let nameLookup: @Sendable (UUID) -> String? = { id in
            switch id {
            case CSVFixtures.merchantID: return "咖啡店"
            case CSVFixtures.personID: return "小明"
            default: return nil
            }
        }

        // 只有 base 同时满足：同一天 + 同账户 + 同金额 + 同类型 + 同商家。
        let ids = CSVSimilarTransactionMatcher.candidates(
            for: draft, existing: existing, counterpartyName: nameLookup
        )
        #expect(ids == [base.logicalID])

        // 草稿带 counterpartyID 时按 ID 比较，无需名称 lookup。
        var byID = draft
        byID.counterpartyID = CSVFixtures.merchantID
        byID.merchantName = nil
        #expect(CSVSimilarTransactionMatcher.candidates(for: byID, existing: existing) == [base.logicalID])

        // 草稿没有商家信息时不按商家过滤：base 与 wrongMerchant 都命中。
        var noMerchant = draft
        noMerchant.merchantName = nil
        let idsNoMerchant = CSVSimilarTransactionMatcher.candidates(
            for: noMerchant, existing: existing, counterpartyName: nameLookup
        )
        #expect(Set(idsNoMerchant) == Set([base.logicalID, wrongMerchant.logicalID]))

        // 显式条件版本同样可用。
        let direct = CSVSimilarTransactionMatcher.candidates(
            occurredAt: draft.occurredAt,
            accountID: CSVFixtures.cashID,
            amountMinor: 1234,
            kind: .expense,
            merchantName: "咖啡店",
            existing: existing,
            timeZoneID: "Asia/Shanghai",
            counterpartyName: nameLookup
        )
        #expect(direct == [base.logicalID])

        // “同一天”按传入时区判断：23:30Z 在 UTC 属于 12-01，在 Asia/Shanghai 属于 12-02。
        var lateDraft = draft
        lateDraft.counterpartyID = CSVFixtures.merchantID
        lateDraft.merchantName = nil
        lateDraft.occurredAt = csvDate("2026-12-01T23:30:00Z")
        let utcMatches = CSVSimilarTransactionMatcher.candidates(
            for: lateDraft, existing: existing, timeZoneID: "UTC"
        )
        #expect(utcMatches == [base.logicalID])
        let shanghaiMatches = CSVSimilarTransactionMatcher.candidates(
            for: lateDraft, existing: existing, timeZoneID: "Asia/Shanghai"
        )
        // 在 Asia/Shanghai 已是 12-02 07:30 → 命中 12-02 的 wrongDay，而不是 12-01 的 base。
        #expect(shanghaiMatches == [wrongDay.logicalID])

        // 候选匹配不修改/不删除现有交易。
        #expect(existing.count == 7)
        #expect(existing.allSatisfy { $0.logicalID != draft.logicalID })
        #expect(existing.contains { $0.logicalID == base.logicalID && $0.deletedAt == nil })
    }
}
